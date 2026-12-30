-- ARR cohort tab: monthly ARR per seller for the last 12 months, split Total / Meta / Google, from the same source as Metabase card 7636 (run on database 23).
-- A month is the average of its days; the running month counts days up to yesterday. h2 = 1 when the seller is a HIT2 in the HIT master data.
-- One row per seller. mm = "yyyymm:total:meta:google,..." in US dollars. __IDS__ is replaced with the quoted seller ids by api/refresh.js.
WITH ids AS (
  SELECT id AS seller_id FROM UNNEST([__IDS__]) id
),
cal AS (
  SELECT DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY) AS upto
),
d AS (
  SELECT CAST(a.seller_id AS STRING) AS seller_id, FORMAT_DATE('%Y%m', a.date) AS ym,
    SUM(IFNULL(a.arr_overall, 0)) AS t, SUM(IFNULL(a.arr_meta, 0)) AS m, SUM(IFNULL(a.arr_google, 0)) AS g
  FROM analytics.seller_wise_day_wise_arr_frm_jan25 a CROSS JOIN cal
  WHERE a.date BETWEEN DATE_TRUNC(DATE_SUB(cal.upto, INTERVAL 11 MONTH), MONTH) AND cal.upto
    AND CAST(a.seller_id AS STRING) IN (SELECT seller_id FROM ids)
  GROUP BY 1, 2
),
x AS (
  SELECT d.*, IF(d.ym = FORMAT_DATE('%Y%m', cal.upto), EXTRACT(DAY FROM cal.upto), EXTRACT(DAY FROM LAST_DAY(PARSE_DATE('%Y%m', d.ym)))) AS days
  FROM d CROSS JOIN cal
),
h2 AS (
  SELECT DISTINCT CAST(seller_id AS STRING) AS seller_id
  FROM csv_upload.hit_master_data
  WHERE CAST(hit2 AS STRING) = '1' OR hit2_year_week IS NOT NULL
)
SELECT ids.seller_id,
  IF(MAX(h2.seller_id) IS NULL, 0, 1) AS h2,
  CAST(ANY_VALUE(cal.upto) AS STRING) AS upto,
  STRING_AGG(CONCAT(x.ym, ':', CAST(CAST(ROUND(SAFE_DIVIDE(x.t, x.days)) AS INT64) AS STRING), ':', CAST(CAST(ROUND(SAFE_DIVIDE(x.m, x.days)) AS INT64) AS STRING), ':', CAST(CAST(ROUND(SAFE_DIVIDE(x.g, x.days)) AS INT64) AS STRING)), ',' ORDER BY x.ym) AS mm
FROM ids CROSS JOIN cal
LEFT JOIN x ON x.seller_id = ids.seller_id
LEFT JOIN h2 ON h2.seller_id = ids.seller_id
GROUP BY ids.seller_id
