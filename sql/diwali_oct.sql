-- Diwali Pause recovery: each seller's Meta budget on 26 Oct 2026 (IST), the last hourly snapshot of that day.
-- Same budget logic as diwali.sql. Run once by api/refresh.js, then cached in Blob. __IDS__ is replaced with the seller id list.
WITH t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets`
  WHERE scheduled_hour >= TIMESTAMP('2026-10-25 18:30:00') AND scheduled_hour < TIMESTAMP('2026-10-26 18:30:00')
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget`
  WHERE scheduled_hour >= TIMESTAMP('2026-10-25 18:30:00') AND scheduled_hour < TIMESTAMP('2026-10-26 18:30:00')
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
)
SELECT seller_id, CAST(ROUND(budget) AS INT64) b_oct26
FROM bud
QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
