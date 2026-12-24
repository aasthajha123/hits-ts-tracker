-- NPS tracker: sellers with a signal on the latest day, packed one row per GL as a JSON array.
-- Keys: n = seller name, g = GM, b = bucket (promoter/watch/detractor), r = predicted rating, l = last-month rating,
-- s = summary (watch and detractor only).
WITH base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
roster0 AS (
  SELECT seller_id, poc_id,
    REGEXP_REPLACE(TRIM(poc_name), r'\s+', ' ') gl,
    (IF(TRIM(gm_name) IN ('-', ''), 'Unassigned', REGEXP_REPLACE(TRIM(gm_name), r'\s+', ' '))) gm
  FROM `poc_nps.roster`
  WHERE poc_role = 'gc' AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY uploaded_at DESC) = 1
),
tm AS (
  SELECT t.seller_id, REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' ') gm
  FROM `blitzscale-prod-project.analytics.current_seller_manager_mapping` t JOIN nushop.users u ON u._id = t.growth_manager_id
),
roster AS (
  SELECT r.* REPLACE (IFNULL(tm.gm, r.gm) AS gm)
  FROM roster0 r LEFT JOIN tm ON tm.seller_id = CAST(r.seller_id AS STRING)
),
good_days AS (
  SELECT day FROM `poc_nps.seller_days` WHERE poc_role = 'gc' GROUP BY day HAVING COUNT(*) >= 1000
)
SELECT r.gl,
  TO_JSON_STRING(ARRAY_AGG(
    STRUCT(TRIM(s.seller_name) AS n, IFNULL(r.gm, 'Unassigned') AS g, s.bucket AS b,
      ROUND(s.predicted_rating, 2) AS r, s.last_month_rating AS l,
      IF(s.bucket IN ('watch', 'detractor'), SUBSTR(s.seller_summary, 1, 220), NULL) AS s)
    ORDER BY s.predicted_rating)) sellers
FROM `poc_nps.seller_days` s
JOIN roster r ON r.seller_id = s.seller_id AND r.poc_id = s.poc_id
WHERE s.poc_role = 'gc'
  AND s.day = (SELECT MAX(day) FROM good_days)
  AND s.bucket != 'no_recent_signal'
GROUP BY r.gl
