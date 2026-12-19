-- Moved-from-Revenue seller ARR cohorts (same logic as card 11020 / cohorts.sql, but for the accounts in sql/revenue_sellers.tsv; run on Metabase database 6).
-- Cohort month = the seller's first HIT month in the HIT master data (any team); sellers without a HIT row use the first month with profit.
-- ARR = profit x 365 / (80 x days in the month); the current month counts only through the last full ISO week.
-- One row per cohort month: cohort average ARR per seller at m0..m12 plus all its sellers packed as a JSON string (a0..a12 = seller ARR at month since HIT).
-- __IDS__ is replaced with the quoted seller ids by api/refresh.js.
WITH ids AS (
  SELECT id AS seller_id FROM UNNEST([__IDS__]) id
),
hitm AS (
  SELECT CAST(seller_id AS STRING) seller_id, MIN(CONCAT(CAST(hit_year AS STRING), LPAD(CAST(hit_month AS STRING), 2, '0'))) AS hm
  FROM csv_upload.hit_master_data
  WHERE CAST(seller_id AS STRING) IN (SELECT seller_id FROM ids)
  GROUP BY 1
),
monthly_data AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    CAST(FORMAT_DATE('%Y%m', DATE(created_at)) AS INT64) AS year_month,
    SUM(COALESCE(non_cancelled_orders, 0)) AS non_cancelled_orders,
    SUM(COALESCE(gmv, 0)) AS gmv,
    SUM(COALESCE(total_profit, 0)) AS total_profit
  FROM nushop.sellerwise_daywise_arr
  WHERE CAST(created_at AS DATE) <= CURRENT_DATE('Asia/Kolkata') - 1
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM ids)
    AND (
      CAST(FORMAT_DATE('%Y%m', DATE(created_at)) AS INT64)
        < CAST(FORMAT_DATE('%Y%m', DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), MONTH)) AS INT64)
      OR FORMAT_DATE('%G%V', DATE(created_at)) != FORMAT_DATE('%G%V', CURRENT_DATE('Asia/Kolkata'))
    )
  GROUP BY seller_id, year_month
),
firstm AS (
  SELECT seller_id, MIN(IF(total_profit != 0, year_month, NULL)) fm FROM monthly_data GROUP BY 1
),
sellers_cohort AS (
  SELECT i.seller_id, COALESCE(h.hm, CAST(f.fm AS STRING)) AS hit_year_month, h.hm IS NULL AS no_hit_row
  FROM ids i LEFT JOIN hitm h ON h.seller_id = i.seller_id LEFT JOIN firstm f ON f.seller_id = i.seller_id
  WHERE COALESCE(h.hm, CAST(f.fm AS STRING)) IS NOT NULL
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
  SELECT ar.*, s.hit_year_month, s.no_hit_row, u.billing_address_company_name AS company_name,
    DATE_DIFF(DATE_TRUNC(PARSE_DATE('%Y%m', CAST(ar.year_month AS STRING)), MONTH),
              DATE_TRUNC(PARSE_DATE('%Y%m', s.hit_year_month), MONTH), MONTH) AS cohort_month_num
  FROM monthly_arr ar
  JOIN sellers_cohort s ON s.seller_id = ar.seller_id
  LEFT JOIN nushop.users u ON u._id = ar.seller_id
  WHERE ar.year_month >= CAST(s.hit_year_month AS INT64)
),
lat AS (SELECT MAX(year_month) ym FROM final),
per AS (
  SELECT seller_id, ANY_VALUE(hit_year_month) hit_year_month, ANY_VALUE(company_name) name, ANY_VALUE(no_hit_row) no_hit_row,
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
    SUM(IF(year_month = lat.ym, arr, 0)) c, ANY_VALUE(lat.ym) lat_ym
  FROM final CROSS JOIN lat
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
  CAST(MAX(lat_ym) AS STRING) AS latest,
  COUNTIF(no_hit_row) AS no_hit_rows,
  TO_JSON_STRING(ARRAY_AGG(STRUCT(seller_id AS i, name AS n, a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, o, g, c) ORDER BY o DESC)) AS sellers
FROM per
GROUP BY hit_year_month
ORDER BY hit_year_month
