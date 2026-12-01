-- Day-wise ARR (arr_overall) per HITS seller for the current and previous two calendar months.
-- One row per seller; "a" is a JSON array with one value per day from start_date to asof (days before the seller's handover month count as 0).
WITH last_day AS (
  SELECT MAX(date) d FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
),
rng AS (
  SELECT DATE_TRUNC(DATE_SUB(d, INTERVAL 2 MONTH), MONTH) s, d e FROM last_day
),
cal AS (
  SELECT dt, EXTRACT(YEAR FROM dt) * 100 + EXTRACT(MONTH FROM dt) ym
  FROM rng, UNNEST(GENERATE_DATE_ARRAY(rng.s, rng.e)) dt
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
  SELECT CAST(seller_id AS STRING) seller_id, date, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date >= (SELECT s FROM rng)
  GROUP BY 1, 2
)
SELECT b.seller_id,
  IFNULL(TRIM(s.display_name), b.seller_id) name,
  IFNULL(m.gm, 'Unassigned') gm,
  IFNULL(m.gc, 'Unassigned') gc,
  CAST((SELECT s FROM rng) AS STRING) start_date,
  CAST((SELECT e FROM rng) AS STRING) asof,
  TO_JSON_STRING(ARRAY_AGG(IF(c.ym >= b.handover, CAST(ROUND(IFNULL(d.arr, 0)) AS INT64), 0) ORDER BY c.dt)) a
FROM base b
CROSS JOIN cal c
LEFT JOIN daily d ON d.seller_id = b.seller_id AND d.date = c.dt
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
LEFT JOIN mgr m ON m.seller_id = b.seller_id
WHERE b.handover <= (SELECT EXTRACT(YEAR FROM e) * 100 + EXTRACT(MONTH FROM e) FROM rng)
GROUP BY b.seller_id, name, gm, gc
