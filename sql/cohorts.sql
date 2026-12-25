-- HIT1 seller ARR cohorts (Metabase card 11020 logic, run on Metabase database 6).
-- Cohort = sellers with team = 'HITS' or hit2 = 1 in the HIT master data (excluding good sellers), grouped by first HIT month.
-- ARR = profit x 365 / (80 x days in the month); the current month counts only through the last full ISO week.
-- One row per cohort: cohort average ARR per seller at m0..m12 plus all its sellers packed as a JSON string
-- (Metabase returns at most 2,000 rows, so sellers are packed per cohort). a0..a12 = seller ARR at month since HIT.
-- Seller keys: i = seller id, n = name, t = team (HITS or null = Revenue), o = non-cancelled orders since HIT, g = GMV since HIT, c = ARR in the latest month.
WITH sellers_cohort AS (
  SELECT seller_id,
    MIN(CONCAT(CAST(hit_year AS STRING), LPAD(CAST(hit_month AS STRING), 2, '0'))) AS hit_year_month,
    IF(LOGICAL_OR(team = 'HITS'), 'HITS', NULL) AS team
  FROM csv_upload.hit_master_data
  WHERE CAST(seller_id AS STRING) IN (
    SELECT CAST(seller_id AS STRING) FROM `blitzscale-prod-project.csv_upload.hit_master_data`
    WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  )
    AND (good_seller IS NULL OR CAST(good_seller AS STRING) != '1')
  GROUP BY seller_id
),
monthly_data AS (
  SELECT seller_id,
    CAST(FORMAT_DATE('%Y%m', DATE(created_at)) AS INT64) AS year_month,
    SUM(COALESCE(non_cancelled_orders, 0)) AS non_cancelled_orders,
    SUM(COALESCE(gmv, 0)) AS gmv,
    SUM(COALESCE(total_profit, 0)) AS total_profit
  FROM nushop.sellerwise_daywise_arr
  WHERE CAST(created_at AS DATE) <= CURRENT_DATE('Asia/Kolkata') - 1
    AND seller_id IN (SELECT seller_id FROM sellers_cohort)
    AND (
      CAST(FORMAT_DATE('%Y%m', DATE(created_at)) AS INT64)
        < CAST(FORMAT_DATE('%Y%m', DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), MONTH)) AS INT64)
      OR FORMAT_DATE('%G%V', DATE(created_at)) != FORMAT_DATE('%G%V', CURRENT_DATE('Asia/Kolkata'))
    )
  GROUP BY seller_id, year_month
),
monthly_arr AS (
  SELECT *,
    ROUND(total_profit * 365 / (80.0 *
      CASE
        WHEN year_month < CAST(FORMAT_DATE('%Y%m', DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), MONTH)) AS INT64)
          THEN EXTRACT(DAY FROM LAST_DAY(PARSE_DATE('%Y%m', CAST(year_month AS STRING))))
        ELSE DATE_DIFF(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), MONTH), DAY)
      END), 2) AS arr
  FROM monthly_data
),
final AS (
  SELECT ar.*, s.hit_year_month, s.team, u.billing_address_company_name AS company_name,
    DATE_DIFF(DATE_TRUNC(PARSE_DATE('%Y%m', CAST(ar.year_month AS STRING)), MONTH),
              DATE_TRUNC(PARSE_DATE('%Y%m', s.hit_year_month), MONTH), MONTH) AS cohort_month_num
  FROM monthly_arr ar
  LEFT JOIN nushop.users u ON u._id = ar.seller_id
  LEFT JOIN sellers_cohort s ON s.seller_id = ar.seller_id
  WHERE ar.year_month >= CAST(s.hit_year_month AS INT64)
),
lat AS (SELECT MAX(year_month) ym FROM final),
per AS (
  SELECT seller_id, ANY_VALUE(hit_year_month) hit_year_month, ANY_VALUE(company_name) name, ANY_VALUE(team) team,
    MAX(IF(cohort_month_num = 0, arr, NULL)) a0,
    MAX(IF(cohort_month_num = 1, arr, NULL)) a1,
    MAX(IF(cohort_month_num = 2, arr, NULL)) a2,
    MAX(IF(cohort_month_num = 3, arr, NULL)) a3,
    MAX(IF(cohort_month_num = 4, arr, NULL)) a4,
    MAX(IF(cohort_month_num = 5, arr, NULL)) a5,
    MAX(IF(cohort_month_num = 6, arr, NULL)) a6,
    MAX(IF(cohort_month_num = 7, arr, NULL)) a7,
    MAX(IF(cohort_month_num = 8, arr, NULL)) a8,
    MAX(IF(cohort_month_num = 9, arr, NULL)) a9,
    MAX(IF(cohort_month_num = 10, arr, NULL)) a10,
    MAX(IF(cohort_month_num = 11, arr, NULL)) a11,
    MAX(IF(cohort_month_num = 12, arr, NULL)) a12,
    SUM(non_cancelled_orders) o, SUM(gmv) g,
    SUM(IF(year_month = (SELECT ym FROM lat), arr, 0)) c
  FROM final
  GROUP BY seller_id
)
SELECT hit_year_month,
  COUNT(*) AS seller_count,
  SAFE_DIVIDE(ROUND(SUM(a0), 0), COUNT(*)) m0,
  SAFE_DIVIDE(ROUND(SUM(a1), 0), COUNT(*)) m1,
  SAFE_DIVIDE(ROUND(SUM(a2), 0), COUNT(*)) m2,
  SAFE_DIVIDE(ROUND(SUM(a3), 0), COUNT(*)) m3,
  SAFE_DIVIDE(ROUND(SUM(a4), 0), COUNT(*)) m4,
  SAFE_DIVIDE(ROUND(SUM(a5), 0), COUNT(*)) m5,
  SAFE_DIVIDE(ROUND(SUM(a6), 0), COUNT(*)) m6,
  SAFE_DIVIDE(ROUND(SUM(a7), 0), COUNT(*)) m7,
  SAFE_DIVIDE(ROUND(SUM(a8), 0), COUNT(*)) m8,
  SAFE_DIVIDE(ROUND(SUM(a9), 0), COUNT(*)) m9,
  SAFE_DIVIDE(ROUND(SUM(a10), 0), COUNT(*)) m10,
  SAFE_DIVIDE(ROUND(SUM(a11), 0), COUNT(*)) m11,
  SAFE_DIVIDE(ROUND(SUM(a12), 0), COUNT(*)) m12,
  CAST((SELECT ym FROM lat) AS STRING) AS latest,
  TO_JSON_STRING(ARRAY_AGG(STRUCT(seller_id AS i, name AS n, team AS t, a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, o, g, c) ORDER BY o DESC)) AS sellers
FROM per
GROUP BY hit_year_month
ORDER BY hit_year_month
