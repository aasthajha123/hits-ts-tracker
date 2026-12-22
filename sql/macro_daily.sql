-- Macro view, daily: totals per IST day (last 60 days) for the account list (1k-5k HITS, or Moved from Revenue; api/refresh.js swaps the list).
-- sp / spm / arr: day-wise ARR table (sp = overall spend, spm = Meta spend, arr = arr_overall). orders / cancelled / val: orderitems, orders as defined by card 19861 (distinct seller_group_id, excluding invalid, initiated and enqueued).
-- budget: Meta campaign + ad set daily budgets, last hourly snapshot of each day per seller (same source as Scaling Opportunity), last 14 days only.
WITH base AS (
  SELECT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  GROUP BY 1
),
days AS (
  SELECT d FROM UNNEST(GENERATE_DATE_ARRAY(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 59 DAY), CURRENT_DATE('Asia/Kolkata'))) d
),
arr AS (
  SELECT date d, SUM(IFNULL(spend_overall, 0)) sp, SUM(IFNULL(spend_meta, 0)) spm, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 59 DAY)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1
),
ord AS (
  SELECT DATE(oi.createdat, 'Asia/Kolkata') d,
    COUNT(DISTINCT oi.seller_group_id) orders,
    COUNT(DISTINCT IF(oi.seller_last_status = 'cancel_initiated', oi.seller_group_id, NULL)) cancelled,
    ROUND(SUM(oi.selling_price * oi.quantity)) val
  FROM `nushop.orderitems` oi
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 61 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 59 DAY)
    AND CAST(oi.seller_id AS STRING) IN (SELECT seller_id FROM base)
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
  GROUP BY 1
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
  SELECT DATE(hr) d, SUM(budget) budget, COUNT(*) sellers
  FROM (SELECT seller_id, hr, budget FROM bud QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id, DATE(hr) ORDER BY hr DESC) = 1)
  GROUP BY 1
)
SELECT CAST(days.d AS STRING) d,
  ROUND(IFNULL(arr.sp, 0)) sp, ROUND(IFNULL(arr.spm, 0)) spm, ROUND(IFNULL(arr.arr, 0)) arr,
  IFNULL(ord.orders, 0) orders, IFNULL(ord.cancelled, 0) cancelled, IFNULL(ord.val, 0) val,
  IF(bday.d IS NULL, NULL, ROUND(bday.budget)) budget,
  (SELECT COUNT(*) FROM base) assigned
FROM days
LEFT JOIN arr ON arr.d = days.d
LEFT JOIN ord ON ord.d = days.d
LEFT JOIN bday ON bday.d = days.d
ORDER BY days.d
