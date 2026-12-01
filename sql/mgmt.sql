-- HITS Management Board: HITS accounts (team = HITS, no good-seller tag) with Meta spend >= 26,000 pre-tax in the last 7 complete days.
-- Runs on Metabase database 6 because it reads the saved questions 7643 (Facebook P&L) and 7644 (Google P&L).
WITH iso AS (
  SELECT FORMAT_DATE('%G%V', DATE_SUB(CURRENT_DATE(), INTERVAL 1 WEEK)) w1,
    EXTRACT(ISOYEAR FROM DATE_SUB(CURRENT_DATE(), INTERVAL 1 WEEK)) w1y,
    EXTRACT(ISOWEEK FROM DATE_SUB(CURRENT_DATE(), INTERVAL 1 WEEK)) w1w
),
base AS (
  SELECT CAST(seller_id AS STRING) seller_id, MAX(IF(hit2 = 1, 1, 0)) hit2
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  GROUP BY 1
),
fb AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATE(spend_date) d, SUM(spend) spend
  FROM `fb_marketings.fb_marketing_insights`
  WHERE breakdown_key IS NULL
    AND spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE(), INTERVAL 16 DAY))
    AND DATE(spend_date) >= DATE_SUB(CURRENT_DATE(), INTERVAL 14 DAY)
    AND DATE(spend_date) <= DATE_SUB(CURRENT_DATE(), INTERVAL 1 DAY)
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2
),
sp AS (
  SELECT seller_id,
    SUM(IF(d >= DATE_SUB(CURRENT_DATE(), INTERVAL 7 DAY), spend, 0)) spend7,
    SUM(IF(d < DATE_SUB(CURRENT_DATE(), INTERVAL 7 DAY), spend, 0)) spend_prior
  FROM fb GROUP BY 1
  HAVING spend7 >= 26000
),
orders AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE(), INTERVAL 7 DAY),
      oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) gmv7,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') < DATE_SUB(CURRENT_DATE(), INTERVAL 7 DAY),
      oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) gmv_prior
  FROM `nushop.orderitems` oi
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE(), INTERVAL 16 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE(), INTERVAL 14 DAY)
    AND DATE(oi.createdat, 'Asia/Kolkata') <= DATE_SUB(CURRENT_DATE(), INTERVAL 1 DAY)
    AND CAST(oi.seller_id AS STRING) IN (SELECT seller_id FROM sp)
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
    AND oi.awb_no != 'None'
    AND oi.in_house_status != 'awb_expired'
  GROUP BY 1
),
gc3 AS (
  SELECT CAST(g.seller_id AS STRING) seller_id, MAX(g.company) company,
    MAX(g.marketing_spend) w1_spend, MAX(g.profit_loss_perc2) w1_pnl
  FROM `nushop.gc_view_3` g CROSS JOIN iso
  WHERE g.year_week = iso.w1
  GROUP BY 1
),
fbp AS (
  SELECT CAST(f.seller_id AS STRING) seller_id,
    MAX(IF(f.week_year = iso.w1y AND f.week_number = iso.w1w, ABS(f.total_marketing_spend), NULL)) sp,
    MAX(IF(f.week_year = iso.w1y AND f.week_number = iso.w1w, f.net_profit_percentage, NULL)) pnl
  FROM {{#7643}} f CROSS JOIN iso
  GROUP BY 1
),
ggp AS (
  SELECT CAST(g.seller_id AS STRING) seller_id,
    MAX(IF(g.week_year = iso.w1y AND g.week_number = iso.w1w, ABS(g.total_marketing_spend), NULL)) sp,
    MAX(IF(g.week_year = iso.w1y AND g.week_number = iso.w1w, g.net_profit_percentage, NULL)) pnl
  FROM {{#7644}} g CROSS JOIN iso
  GROUP BY 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl
  FROM `nushop.seller_managers` sm JOIN `nushop.users` u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager','growth_consultant')
  GROUP BY 1
),
j AS (
  SELECT sp.seller_id, sp.spend7, b.hit2, c.company, c.w1_spend, c.w1_pnl,
    GREATEST(
      IFNULL(IF(c.w1_spend >= 1500, c.w1_pnl, NULL), -9999),
      IFNULL(IF(f.sp >= 1500, f.pnl, NULL), -9999),
      IFNULL(IF(g.sp >= 1500, g.pnl, NULL), -9999)) best_raw,
    100 * SAFE_DIVIDE(sp.spend7, o.gmv7) s7,
    100 * SAFE_DIVIDE(sp.spend_prior, o.gmv_prior) s_prior
  FROM sp
  JOIN base b ON b.seller_id = sp.seller_id
  LEFT JOIN orders o ON o.seller_id = sp.seller_id
  LEFT JOIN gc3 c ON c.seller_id = sp.seller_id
  LEFT JOIN fbp f ON f.seller_id = sp.seller_id
  LEFT JOIN ggp g ON g.seller_id = sp.seller_id
)
SELECT j.seller_id,
  IFNULL(NULLIF(TRIM(j.company), ''), IFNULL(TRIM(s.display_name), j.seller_id)) name,
  IFNULL(m.gl, 'Unassigned') gl,
  IFNULL(m.gm, 'Unassigned') gm,
  ROUND(IF(j.best_raw = -9999, j.w1_pnl, j.best_raw), 2) best,
  ROUND(j.w1_pnl, 2) w1,
  CAST(ROUND(j.w1_spend) AS INT64) w1_spend,
  CAST(ROUND(j.spend7) AS INT64) spend7,
  ROUND(j.s7, 2) s7,
  ROUND(j.s_prior, 2) prior,
  j.hit2
FROM j
LEFT JOIN `nushop.sellers` s ON s._id = j.seller_id
LEFT JOIN mgr m ON m.seller_id = j.seller_id
ORDER BY j.spend7 DESC
