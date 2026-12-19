-- Nov HITS cohort (Scaleup tab, "Nov HITS" section): sellers whose first HIT month is Nov 2026, team HITS, good seller empty (same cohort as Metabase question 11020).
-- One row per seller: Meta P&L of the last two completed ISO weeks (analytics.seller_fb_pnl_weekly, question 7240), current budget (latest hourly snapshot), average daily Meta spend and ARR over the last 15 complete days (sp15, arr15),
-- S/GMV (Meta spend pre-tax / order GMV, same definition as scaleup.sql) over the last 7 complete days (s7), the last 3 complete days (s3) and so far today in IST (s0), and the seller's breakeven S/GMV (analytics.fb_seller_breakeven).
WITH nowt AS (SELECT CURRENT_DATE('Asia/Kolkata') d),
wk AS (SELECT DATE_TRUNC(DATE_SUB(d, INTERVAL 7 DAY), ISOWEEK) m1, DATE_TRUNC(DATE_SUB(d, INTERVAL 14 DAY), ISOWEEK) m2 FROM nowt),
base AS (
  SELECT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE (UPPER(team) = 'HITS' OR hit2 = 1) AND good_seller IS NULL
  GROUP BY 1
  HAVING LOGICAL_OR(UPPER(team) = 'HITS') AND MIN(CONCAT(CAST(hit_year AS STRING), LPAD(CAST(hit_month AS STRING), 2, '0'))) = '202611'
),
ids AS (SELECT seller_id sid FROM base),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type = 'growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type = 'growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
pnl AS (
  SELECT CAST(g.seller_id AS STRING) seller_id,
    MAX(IF(DATE(g.week_start_date) = wk.m1 AND IFNULL(g.total_marketing_spend, 0) != 0, g.net_profit_percentage, NULL)) p1,
    MAX(IF(DATE(g.week_start_date) = wk.m2 AND IFNULL(g.total_marketing_spend, 0) != 0, g.net_profit_percentage, NULL)) p2
  FROM `blitzscale-prod-project.analytics.seller_fb_pnl_weekly` g CROSS JOIN wk JOIN ids ON ids.sid = CAST(g.seller_id AS STRING)
  WHERE DATE(g.week_start_date) IN (wk.m1, wk.m2)
  GROUP BY 1
),
t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 2 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 2 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
bnow AS (SELECT seller_id, budget FROM bud QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1),
sp AS (
  SELECT CAST(f.seller_id AS STRING) seller_id,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 15 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp15,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp7,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp3,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') = CURRENT_DATE('Asia/Kolkata'), f.spend, 0)) sp0
  FROM `fb_marketings.fb_marketing_insights` f JOIN ids ON ids.sid = CAST(f.seller_id AS STRING)
  WHERE f.breakdown_key IS NULL AND f.spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 16 DAY))
  GROUP BY 1
),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(IFNULL(arr_overall, 0)) arr15
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE date BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 15 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  GROUP BY 1
),
gmvd AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') = CURRENT_DATE('Asia/Kolkata'), oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) g0,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) g3,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) g7
  FROM `nushop.orderitems` oi JOIN ids ON ids.sid = CAST(oi.seller_id AS STRING)
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 9 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY)
    AND DATE(oi.createdat, 'Asia/Kolkata') <= CURRENT_DATE('Asia/Kolkata')
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid') AND oi.awb_no != 'None' AND oi.in_house_status != 'awb_expired'
  GROUP BY 1
),
bev AS (SELECT CAST(seller_id AS STRING) seller_id, IF(breakeven_0_perc > 0 AND breakeven_0_perc < 84, breakeven_0_perc, NULL) b0 FROM `analytics.fb_seller_breakeven`)
SELECT b.seller_id, TRIM(s.display_name) name, IFNULL(m.gl, 'Unassigned') gl, IFNULL(m.gm, 'Unassigned') gm,
  ROUND(p.p1, 1) p1, ROUND(p.p2, 1) p2, CAST(ROUND(bn.budget) AS INT64) budget,
  CAST(ROUND(IFNULL(y.sp15, 0) / 15) AS INT64) sp15, CAST(ROUND(IFNULL(a.arr15, 0) / 15) AS INT64) arr15,
  ROUND(100 * SAFE_DIVIDE(y.sp7, g.g7), 1) s7, ROUND(100 * SAFE_DIVIDE(y.sp3, g.g3), 1) s3, ROUND(100 * SAFE_DIVIDE(y.sp0, g.g0), 1) s0,
  CAST(ROUND(IFNULL(y.sp0, 0)) AS INT64) tsp, ROUND(bv.b0, 1) be, EXTRACT(ISOWEEK FROM wk.m1) w1, EXTRACT(ISOWEEK FROM wk.m2) w2
FROM base b CROSS JOIN wk
LEFT JOIN nushop.sellers s ON s._id = b.seller_id LEFT JOIN mgr m ON m.seller_id = b.seller_id LEFT JOIN pnl p ON p.seller_id = b.seller_id
LEFT JOIN bnow bn ON bn.seller_id = b.seller_id LEFT JOIN sp y ON y.seller_id = b.seller_id LEFT JOIN arr a ON a.seller_id = b.seller_id
LEFT JOIN gmvd g ON g.seller_id = b.seller_id LEFT JOIN bev bv ON bv.seller_id = b.seller_id
