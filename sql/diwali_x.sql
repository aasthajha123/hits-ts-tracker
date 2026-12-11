-- Diwali Pause recovery, ARR section: spend (Meta + Google) and ARR for one IST day, plus each seller's GL and GM. __DAY__ is replaced with a date expression and __IDS__ with the seller id list by api/refresh.js.
WITH d AS (SELECT __DAY__ AS day),
fb AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(spend) sp
  FROM `fb_marketings.fb_marketing_insights`, d
  WHERE breakdown_key IS NULL
    AND spend_date >= TIMESTAMP(DATE_SUB(d.day, INTERVAL 2 DAY))
    AND DATE(spend_date, 'Asia/Kolkata') = d.day
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1
),
gg AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(spend) sp
  FROM `nushop.google_marketing_insights_master`, d
  WHERE breakdown_key IS NULL AND spend_date = d.day
    AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1
),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`, d
  WHERE date = d.day AND CAST(seller_id AS STRING) IN (__IDS__)
  GROUP BY 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type = 'growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type = 'growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant') AND CAST(sm.seller_id AS STRING) IN (__IDS__)
  GROUP BY 1
)
SELECT s AS seller_id,
  ROUND(IFNULL(fb.sp, 0) + IFNULL(gg.sp, 0)) sp,
  ROUND(IFNULL(arr.arr, 0)) arr,
  m.gl, m.gm
FROM UNNEST([__IDS__]) s
LEFT JOIN fb ON fb.seller_id = s
LEFT JOIN gg ON gg.seller_id = s
LEFT JOIN arr ON arr.seller_id = s
LEFT JOIN mgr m ON m.seller_id = s
