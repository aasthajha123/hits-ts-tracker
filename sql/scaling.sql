-- Scaling opportunity: HITS accounts (team = HITS, no good-seller tag) with last-week (ISO W-1) profit >= 5% on any pre-tax spend (small accounts included).
-- Runs on Metabase database 23. Spend and GMV are pre-tax Meta spend and order GMV, as on the Potential Management 5k tab.
-- s3 / s1 = S/GMV % over the last 3 / last 1 complete days. be = breakeven S/GMV %: the S/GMV at which last week's P&L would have been exactly 0,
--   worked out from last week's profit (spend + profit rupees converted to pre-tax) divided by last week's GMV.
-- Budgets follow Metabase question 17671 (campaign + ad set daily budgets, hourly snapshots, IST):
--   b_now = latest hourly snapshot today, b_yday = last snapshot yesterday, b_wk = snapshot at the last Saturday 7 pm (start of the working week).
WITH nowt AS (
  SELECT CURRENT_DATETIME('Asia/Kolkata') n, CURRENT_DATE('Asia/Kolkata') d
),
wk AS (
  SELECT n, d,
    DATETIME_SUB(ws, INTERVAL IF(ws > n, 7, 0) DAY) AS wk_start
  FROM (
    SELECT n, d, DATETIME(DATE_SUB(DATE(n), INTERVAL MOD(EXTRACT(DAYOFWEEK FROM n), 7) DAY), TIME(19, 0, 0)) AS ws
    FROM nowt
  )
),
iso AS (
  SELECT FORMAT_DATE('%G%V', DATE_SUB(d, INTERVAL 1 WEEK)) w1 FROM nowt
),
base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
gc3 AS (
  SELECT CAST(g.seller_id AS STRING) seller_id, MAX(g.company) company,
    MAX(g.marketing_spend) w1_spend, MAX(g.marketing_spend_tax_) w1_spend_tax,
    MAX(g.gmv) gmv, MAX(g.nmv) nmv, MAX(g.profit_loss_perc2) w1_pnl
  FROM `nushop.gc_view_3` g CROSS JOIN iso
  WHERE g.year_week = iso.w1 AND CAST(g.seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1
  HAVING w1_pnl >= 5 AND w1_spend > 0
),
sel AS (SELECT seller_id FROM gc3),
fb AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATE(spend_date) dt, SUM(spend) spend
  FROM `fb_marketings.fb_marketing_insights`, nowt
  WHERE breakdown_key IS NULL
    AND spend_date >= TIMESTAMP(DATE_SUB(nowt.d, INTERVAL 5 DAY))
    AND DATE(spend_date) BETWEEN DATE_SUB(nowt.d, INTERVAL 3 DAY) AND nowt.d
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
  GROUP BY 1, 2
),
ord AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id, DATE(oi.createdat, 'Asia/Kolkata') dt,
    SUM(oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount) gmv
  FROM `nushop.orderitems` oi, nowt
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(nowt.d, INTERVAL 5 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') BETWEEN DATE_SUB(nowt.d, INTERVAL 3 DAY) AND DATE_SUB(nowt.d, INTERVAL 1 DAY)
    AND CAST(oi.seller_id AS STRING) IN (SELECT seller_id FROM sel)
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
    AND oi.awb_no != 'None'
    AND oi.in_house_status != 'awb_expired'
  GROUP BY 1, 2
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
    FROM `fb_marketings.fb_campaign_budgets`, wk
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 DAY)
      AND DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) >= DATETIME_SUB(wk.wk_start, INTERVAL 6 HOUR)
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
    FROM `fb_marketings.fb_campaign_adsets_budget`, wk
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 10 DAY)
      AND DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) >= DATETIME_SUB(wk.wk_start, INTERVAL 6 HOUR)
      AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
      AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
      AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM sel)
      AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM valid_ad_accounts)
    GROUP BY 1, 2, 3
  ) t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
b_wk AS (
  SELECT seller_id, budget FROM bud, wk
  WHERE hr <= wk.wk_start AND hr >= DATETIME_SUB(wk.wk_start, INTERVAL 6 HOUR)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
b_yday AS (
  SELECT seller_id, budget FROM bud, nowt
  WHERE hr >= DATETIME(DATE_SUB(nowt.d, INTERVAL 1 DAY), TIME(0, 0, 0)) AND hr < DATETIME(nowt.d, TIME(0, 0, 0))
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
b_now AS (
  SELECT seller_id, budget FROM bud, nowt
  WHERE hr <= nowt.n AND hr >= DATETIME_SUB(nowt.n, INTERVAL 3 HOUR)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl
  FROM `nushop.seller_managers` sm JOIN `nushop.users` u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
fba AS (
  SELECT seller_id,
    SUM(IF(dt BETWEEN DATE_SUB(nowt.d, INTERVAL 3 DAY) AND DATE_SUB(nowt.d, INTERVAL 1 DAY), spend, 0)) sp3,
    SUM(IF(dt = DATE_SUB(nowt.d, INTERVAL 1 DAY), spend, 0)) sp1,
    SUM(IF(dt = nowt.d, spend, 0)) sp0
  FROM fb CROSS JOIN nowt GROUP BY seller_id
),
orda AS (
  SELECT seller_id,
    SUM(gmv) gmv3,
    SUM(IF(dt = DATE_SUB(nowt.d, INTERVAL 1 DAY), gmv, 0)) gmv1
  FROM ord CROSS JOIN nowt GROUP BY seller_id
)
SELECT c.seller_id,
  IFNULL(NULLIF(TRIM(c.company), ''), IFNULL(TRIM(s.display_name), c.seller_id)) name,
  IFNULL(m.gl, 'Unassigned') gl,
  IFNULL(m.gm, 'Unassigned') gm,
  ROUND(c.w1_pnl, 2) w1,
  CAST(ROUND(c.w1_spend) AS INT64) w1_spend,
  ROUND(100 * SAFE_DIVIDE(c.w1_spend + (c.w1_pnl / 100 * c.nmv) * SAFE_DIVIDE(c.w1_spend, c.w1_spend_tax), c.gmv), 2) be,
  ROUND(100 * SAFE_DIVIDE(fa.sp3, oa.gmv3), 2) s3,
  ROUND(100 * SAFE_DIVIDE(fa.sp1, oa.gmv1), 2) s1,
  CAST(ROUND(bn.budget) AS INT64) b_now,
  CAST(ROUND(bd.budget) AS INT64) b_yday,
  CAST(ROUND(bw.budget) AS INT64) b_wk,
  CAST(ROUND(IFNULL(fa.sp0, 0)) AS INT64) sp_now,
  CAST(ROUND(IFNULL(fa.sp1, 0)) AS INT64) sp_yday
FROM gc3 c
LEFT JOIN fba fa ON fa.seller_id = c.seller_id
LEFT JOIN orda oa ON oa.seller_id = c.seller_id
LEFT JOIN b_now bn ON bn.seller_id = c.seller_id
LEFT JOIN b_yday bd ON bd.seller_id = c.seller_id
LEFT JOIN b_wk bw ON bw.seller_id = c.seller_id
LEFT JOIN mgr m ON m.seller_id = c.seller_id
LEFT JOIN `nushop.sellers` s ON s._id = c.seller_id
ORDER BY c.w1_spend DESC
