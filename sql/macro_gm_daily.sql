-- Macro view, GM view (daily): per GM and GC, per IST day for the last 14 days, for the account list (1k-5k HITS, or Moved from Revenue; api/refresh.js swaps the list).
-- sp / arr: day-wise ARR table (sp = overall spend, arr = arr_overall). orders: orderitems with the Scaling Opportunity order filter.
-- budget: Meta campaign + ad set daily budgets, last hourly snapshot of each day per seller (same source as macro_daily.sql).
-- assigned = accounts mapped to that GM + GC. api/refresh.js applies the GM override on gc, then adds the GCs up per GM.
WITH base AS (
  SELECT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  GROUP BY 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gc
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager','growth_consultant')
  GROUP BY 1
),
own AS (
  SELECT b.seller_id, IFNULL(m.gm, 'No GM') gm, IFNULL(m.gc, 'No GL') gc
  FROM base b LEFT JOIN mgr m ON m.seller_id = b.seller_id
),
asg AS (SELECT gm, gc, COUNT(*) n FROM own GROUP BY 1, 2),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, date d, SUM(IFNULL(spend_overall, 0)) sp, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 13 DAY)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2
),
ord AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id, DATE(oi.createdat, 'Asia/Kolkata') d, COUNT(DISTINCT oi.order_id) orders
  FROM `nushop.orderitems` oi
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 15 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 13 DAY)
    AND CAST(oi.seller_id AS STRING) IN (SELECT seller_id FROM base)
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
    FROM `fb_marketings.fb_campaign_budgets`
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 15 DAY)
      AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
      AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
      AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
      AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM valid_ad_accounts)
    GROUP BY 1, 2, 3
  ) t1
  LEFT JOIN (
    SELECT CAST(seller_id AS STRING) seller_id,
      DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) AS hr,
      CAST(campaign_id AS STRING) AS campaign_id,
      SUM(daily_budget) / 100 AS budget
    FROM `fb_marketings.fb_campaign_adsets_budget`
    WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 15 DAY)
      AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
      AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
      AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
      AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM valid_ad_accounts)
    GROUP BY 1, 2, 3
  ) t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
bday AS (
  SELECT seller_id, DATE(hr) d, budget
  FROM (SELECT seller_id, hr, budget FROM bud QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id, DATE(hr) ORDER BY hr DESC) = 1)
),
sd AS (
  SELECT seller_id, d FROM arr
  UNION DISTINCT SELECT seller_id, d FROM ord
  UNION DISTINCT SELECT seller_id, d FROM bday
)
SELECT o.gm, o.gc, CAST(sd.d AS STRING) d,
  ROUND(SUM(IFNULL(arr.sp, 0))) sp, ROUND(SUM(IFNULL(arr.arr, 0))) arr,
  SUM(IFNULL(ord.orders, 0)) orders,
  IF(COUNT(bday.d) = 0, NULL, ROUND(SUM(IFNULL(bday.budget, 0)))) budget,
  ANY_VALUE(asg.n) assigned
FROM sd
JOIN own o ON o.seller_id = sd.seller_id
JOIN asg ON asg.gm = o.gm AND asg.gc = o.gc
LEFT JOIN arr ON arr.seller_id = sd.seller_id AND arr.d = sd.d
LEFT JOIN ord ON ord.seller_id = sd.seller_id AND ord.d = sd.d
LEFT JOIN bday ON bday.seller_id = sd.seller_id AND bday.d = sd.d
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3
