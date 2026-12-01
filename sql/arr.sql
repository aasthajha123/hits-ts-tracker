-- HITS sellers (team = HITS, good seller empty): average daily ARR per calendar month.
-- ARR per day = arr_overall (same source as Metabase question 7636). Days with no row count as zero,
-- so the monthly figure is SUM(arr_overall) / days in the range (days elapsed for the current month).
-- Handover month = the seller's first month in hit_master_data.
-- One row per seller; "months" is a JSON string of [[yyyymm, avg_daily_arr], ...].
WITH last_day AS (
  SELECT MAX(date) d FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
),
base AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    MIN(hit_year * 100 + hit_month) handover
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
daily AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    EXTRACT(YEAR FROM date) * 100 + EXTRACT(MONTH FROM date) ym,
    SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date >= '2026-01-01'
  GROUP BY 1, 2
),
mon AS (
  SELECT d.seller_id, d.ym,
    d.arr / IF(d.ym = EXTRACT(YEAR FROM l.d) * 100 + EXTRACT(MONTH FROM l.d),
               EXTRACT(DAY FROM l.d),
               EXTRACT(DAY FROM LAST_DAY(DATE(DIV(d.ym, 100), MOD(d.ym, 100), 1)))) avg_arr
  FROM daily d CROSS JOIN last_day l
)
SELECT b.seller_id,
  IFNULL(TRIM(s.display_name), b.seller_id) name,
  b.handover,
  IFNULL(m.gm, 'Unassigned') gm,
  IFNULL(m.gc, 'Unassigned') gc,
  CAST((SELECT d FROM last_day) AS STRING) asof,
  TO_JSON_STRING(ARRAY_AGG(STRUCT(mon.ym AS ym, ROUND(mon.avg_arr, 2) AS arr) ORDER BY mon.ym)) months
FROM base b
JOIN mon ON mon.seller_id = b.seller_id AND mon.ym >= b.handover
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
LEFT JOIN mgr m ON m.seller_id = b.seller_id
GROUP BY b.seller_id, name, b.handover, gm, gc
