-- ARR cohort page, 18 vs 30 December: daily total ARR per seller from 1 Dec 2026 to 3 Jan 2027 (the end of the last week shown), days up to yesterday only (same source as Metabase card 7636, database 23).
-- a = ARR per day from 1 Dec, comma separated. __IDS__ is replaced with the quoted seller ids by api/refresh.js.
WITH cal AS (
  SELECT dt FROM UNNEST(GENERATE_DATE_ARRAY(DATE '2026-12-01', LEAST(DATE '2027-01-03', DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)))) dt
),
d AS (
  SELECT CAST(seller_id AS STRING) AS seller_id, date, SUM(IFNULL(arr_overall, 0)) AS arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date BETWEEN '2026-12-01' AND '2027-01-03'
  GROUP BY 1, 2
)
SELECT s AS seller_id, STRING_AGG(CAST(CAST(ROUND(IFNULL(d.arr, 0)) AS INT64) AS STRING), ',' ORDER BY cal.dt) AS a
FROM UNNEST([__IDS__]) s CROSS JOIN cal
LEFT JOIN d ON d.seller_id = s AND d.date = cal.dt
GROUP BY 1
