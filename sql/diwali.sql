-- Diwali Pause recovery: yesterday's Meta budget and spend for the sellers paused over Diwali.
-- Budget follows the Scaling Opportunity tab (campaign + ad set daily budgets, hourly snapshots, IST): b_yday = last snapshot yesterday.
-- sp_yday = Meta spend yesterday (IST day). __IDS__ is replaced with the seller id list by api/refresh.js.
WITH nowt AS (SELECT CURRENT_DATE('Asia/Kolkata') d),
t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets`
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 3 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget`
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 3 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
byd AS (
  SELECT seller_id, budget FROM bud, nowt
  WHERE hr >= DATETIME(DATE_SUB(nowt.d, INTERVAL 1 DAY), TIME(0, 0, 0)) AND hr < DATETIME(nowt.d, TIME(0, 0, 0))
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
sp AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(spend) spend
  FROM `fb_marketings.fb_marketing_insights`, nowt
  WHERE breakdown_key IS NULL
    AND spend_date >= TIMESTAMP(DATE_SUB(nowt.d, INTERVAL 3 DAY))
    AND DATE(spend_date) = DATE_SUB(nowt.d, INTERVAL 1 DAY)
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1
)
SELECT s AS seller_id,
  CAST(ROUND(byd.budget) AS INT64) b_yday,
  CAST(ROUND(IFNULL(sp.spend, 0)) AS INT64) sp_yday
FROM UNNEST([__IDS__]) s
LEFT JOIN byd ON byd.seller_id = s
LEFT JOIN sp ON sp.seller_id = s
