-- Flagging: HITS accounts (team = HITS, no good-seller tag) that spent on engagement campaigns in the last 3 days (today included)
-- and had no sales campaign spend in the same window. Runs on Metabase database 23. Spend is pre-tax Meta spend from fb_marketing_insights.
-- spend3 = total spend over the last 3 days (today included). b_now = current total daily budget (campaigns + ad sets, latest hourly snapshot, same source as the Scaling Opportunity tab).
-- payment_mode = who pays for the ads, from the seller's latest spend row in nushop.marketing_spends (logic of Metabase question 19154): Seller paid (seller_paid) or Nushop paid (nushop_postpaid).
WITH nowt AS (
  SELECT CURRENT_DATE('Asia/Kolkata') d
),
base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
f AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATE(spend_date) dt, objective, SUM(spend) spend, SUM(reach) reach
  FROM `fb_marketings.fb_marketing_insights`, nowt
  WHERE breakdown_key IS NULL
    AND spend_date >= TIMESTAMP(DATE_SUB(nowt.d, INTERVAL 32 DAY))
    AND DATE(spend_date) BETWEEN DATE_SUB(nowt.d, INTERVAL 30 DAY) AND nowt.d
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2, 3
),
agg AS (
  SELECT seller_id,
    SUM(IF(objective = 'OUTCOME_ENGAGEMENT' AND dt >= DATE_SUB(nowt.d, INTERVAL 3 DAY), spend, 0)) eng3,
    SUM(IF(dt >= DATE_SUB(nowt.d, INTERVAL 3 DAY), spend, 0)) spend3,
    SUM(IF(objective = 'OUTCOME_SALES' AND dt >= DATE_SUB(nowt.d, INTERVAL 3 DAY), spend, 0)) sales3,
    COUNT(*) AS n_rows
  FROM f CROSS JOIN nowt
  GROUP BY 1
),
sel AS (
  SELECT seller_id FROM agg WHERE eng3 > 0 AND sales3 = 0
),
valid_ad_accounts AS (
  SELECT facebook_ad_account_id
  FROM `fb_marketings.fb_marketing_insights`
  WHERE DATE(spend_date) BETWEEN CURRENT_DATE('Asia/Kolkata') - 30 AND CURRENT_DATE('Asia/Kolkata')
    AND breakdown_key IS NULL
  GROUP BY 1
  HAVING SUM(spend) >= 100
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) AS budget
  FROM (
    SELECT CAST(seller_id AS STRING) seller_id,
      DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) AS hr,
      CAST(campaign_id AS STRING) AS campaign_id,
      SUM(daily_budget) / 100 AS budget
    FROM `fb_marketings.fb_campaign_budgets`
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
      AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
      AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
      AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
      AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM valid_ad_accounts)
    GROUP BY 1, 2, 3
  ) t1
  LEFT JOIN (
    SELECT CAST(seller_id AS STRING) seller_id,
      DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) AS hr,
      CAST(campaign_id AS STRING) AS campaign_id,
      SUM(daily_budget) / 100 AS budget
    FROM `fb_marketings.fb_campaign_adsets_budget`
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
      AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
      AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
      AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
      AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM valid_ad_accounts)
    GROUP BY 1, 2, 3
  ) t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
b_now AS (
  SELECT seller_id, budget FROM bud
  WHERE hr <= CURRENT_DATETIME('Asia/Kolkata') AND hr >= DATETIME_SUB(CURRENT_DATETIME('Asia/Kolkata'), INTERVAL 3 HOUR)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
pm AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    CASE spend_type WHEN 'seller_paid' THEN 'Seller paid' WHEN 'nushop_postpaid' THEN 'Nushop paid' END AS payment_mode
  FROM `blitzscale-prod-project.nushop.marketing_spends`
  WHERE date IS NOT NULL
    AND date < TIMESTAMP(DATE_ADD(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), 'Asia/Kolkata')
    AND spend > 0
    AND spend_type IN ('seller_paid', 'nushop_postpaid')
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY date DESC, _id DESC) = 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl
  FROM `nushop.seller_managers` sm JOIN `nushop.users` u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
gc AS (
  SELECT CAST(seller_id AS STRING) seller_id, MAX(company) company
  FROM `nushop.gc_view_3`
  WHERE CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
  GROUP BY 1
)
SELECT a.seller_id,
  IFNULL(NULLIF(TRIM(gc.company), ''), IFNULL(TRIM(s.display_name), a.seller_id)) name,
  IFNULL(m.gl, 'Unassigned') gl,
  IFNULL(m.gm, 'Unassigned') gm,
  CAST(ROUND(bn.budget) AS INT64) b_now,
  CAST(ROUND(a.spend3) AS INT64) spend3,
  IFNULL(pm.payment_mode, 'No recorded spend') payment_mode
FROM agg a
LEFT JOIN gc ON gc.seller_id = a.seller_id
LEFT JOIN b_now bn ON bn.seller_id = a.seller_id
LEFT JOIN pm ON pm.seller_id = a.seller_id
LEFT JOIN mgr m ON m.seller_id = a.seller_id
LEFT JOIN `nushop.sellers` s ON s._id = a.seller_id
WHERE a.eng3 > 0 AND a.sales3 = 0
ORDER BY a.spend3 DESC
