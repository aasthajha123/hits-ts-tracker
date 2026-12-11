-- Scaleup: one row per account. Accounts = sellers moved from Revenue (list and new GL / GM in sql/revenue_sellers.tsv) plus the HITS standup sellers (team = HITS, no good-seller tag).
-- Hypercare (GM Anshika Satpathy) is removed afterwards by api/refresh.js. p1 / p2 = profit_loss_perc2 (P&L %) from gc_view_3 for the last two completed ISO weeks (week starts are Mondays).
-- budget = current total daily Meta budget (campaigns + ad sets, latest hourly snapshot). arr = yesterday's ARR (arr_overall). The account rows are filled in by api/refresh.js.
WITH nowt AS (
  SELECT CURRENT_DATE('Asia/Kolkata') d
),
wk AS (
  SELECT DATE_TRUNC(DATE_SUB(d, INTERVAL 7 DAY), ISOWEEK) m1, DATE_TRUNC(DATE_SUB(d, INTERVAL 14 DAY), ISOWEEK) m2 FROM nowt
),
mp AS (
  SELECT DISTINCT COALESCE(sl.sid, r.seller_id) seller_id, r.gl, r.gm
  FROM UNNEST(ARRAY<STRUCT<seller_id STRING, gl STRING, gm STRING>>[__ROWS__]) r
  LEFT JOIN (SELECT CAST(_id AS STRING) sid FROM nushop.sellers) sl ON STARTS_WITH(sl.sid, r.seller_id)
),
hits AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type = 'growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type = 'growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
base AS (
  SELECT seller_id, gl, gm, 'revenue' src FROM mp
  UNION ALL
  SELECT h.seller_id, IFNULL(m.gl, 'Unassigned') gl, IFNULL(m.gm, 'Unassigned') gm, 'standup' src
  FROM hits h LEFT JOIN mgr m ON m.seller_id = h.seller_id
  WHERE h.seller_id NOT IN (SELECT seller_id FROM mp)
),
pnl AS (
  SELECT CAST(g.seller_id AS STRING) seller_id,
    MAX(IF(DATE(g.start_date) = wk.m1, g.profit_loss_perc2, NULL)) p1,
    MAX(IF(DATE(g.start_date) = wk.m2, g.profit_loss_perc2, NULL)) p2
  FROM `nushop.gc_view_3` g, wk
  WHERE DATE(g.start_date) IN (wk.m1, wk.m2)
    AND CAST(g.seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1
),
t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets`
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget`
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
bnow AS (
  SELECT seller_id, budget FROM bud
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1
)
SELECT b.seller_id, TRIM(s.display_name) name, b.gl, b.gm, b.src,
  ROUND(p.p1, 1) p1, ROUND(p.p2, 1) p2,
  CAST(ROUND(bn.budget) AS INT64) budget,
  CAST(ROUND(IFNULL(a.arr, 0)) AS INT64) arr,
  EXTRACT(ISOWEEK FROM (SELECT m1 FROM wk)) w1, EXTRACT(ISOWEEK FROM (SELECT m2 FROM wk)) w2
FROM base b
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
LEFT JOIN pnl p ON p.seller_id = b.seller_id
LEFT JOIN bnow bn ON bn.seller_id = b.seller_id
LEFT JOIN arr a ON a.seller_id = b.seller_id
