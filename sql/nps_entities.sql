-- NPS tracker (Metabase question 18504 = poc_nps.seller_days + roster). One row per GL (growth consultant POC) and per GM.
-- NPS = (promoters - detractors) / sellers with a signal, as a percentage. Same formula as poc_nps.poc_days.predicted_nps.
-- Last-month NPS = (last_month_rating >= 9 minus last_month_rating <= 4) / sellers with a last-month rating; this reproduces poc_days.last_month_nps.
-- Only sellers in HITS master data with team = HITS and no good-seller tag. Runs on Metabase database 3. Days with fewer than 1,000 sellers (the early pilot) are left out.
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
),
j AS (
  SELECT s.day, s.bucket, s.last_month_rating, r.gl, IFNULL(r.gm, 'Unassigned') gm
  FROM `poc_nps.seller_days` s
  JOIN good_days g ON g.day = s.day
  JOIN roster r ON r.seller_id = s.seller_id AND r.poc_id = s.poc_id
  WHERE s.poc_role = 'gc'
),
u AS (
  SELECT 'GL' level, gl name, day, bucket, last_month_rating FROM j
  UNION ALL
  SELECT 'GM' level, gm name, day, bucket, last_month_rating FROM j
),
agg AS (
  SELECT level, name, day,
    COUNTIF(bucket = 'promoter') p, COUNTIF(bucket = 'watch') w, COUNTIF(bucket = 'detractor') x, COUNTIF(bucket = 'no_recent_signal') n,
    COUNTIF(last_month_rating >= 9) lmp, COUNTIF(last_month_rating <= 4) lmd, COUNTIF(last_month_rating IS NOT NULL) lmn
  FROM u GROUP BY 1, 2, 3
),
last_day AS (SELECT MAX(day) d FROM good_days),
gl_gm AS (
  SELECT gl name, gm FROM j WHERE day = (SELECT d FROM last_day)
  GROUP BY gl, gm
  QUALIFY ROW_NUMBER() OVER (PARTITION BY gl ORDER BY COUNT(*) DESC) = 1
)
SELECT a.level, a.name, ANY_VALUE(IF(a.level = 'GL', gg.gm, NULL)) gm,
  CAST((SELECT d FROM last_day) AS STRING) asof,
  TO_JSON_STRING(ARRAY_AGG(STRUCT(CAST(a.day AS STRING) AS d, a.p, a.w, a.x, a.n) ORDER BY a.day)) days,
  SUM(IF(a.day = (SELECT d FROM last_day), a.lmp, 0)) lmp,
  SUM(IF(a.day = (SELECT d FROM last_day), a.lmd, 0)) lmd,
  SUM(IF(a.day = (SELECT d FROM last_day), a.lmn, 0)) lmn
FROM agg a
LEFT JOIN gl_gm gg ON a.level = 'GL' AND gg.name = a.name
GROUP BY a.level, a.name
