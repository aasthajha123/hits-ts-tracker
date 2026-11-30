-- Week bounds (Monday to Sunday, IST) and the total HITs seller count.
SELECT
  CAST(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK) AS STRING) AS week_start,
  CAST(DATE_ADD(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 6 DAY) AS STRING) AS week_end,
  (SELECT COUNT(DISTINCT CAST(seller_id AS STRING))
   FROM `blitzscale-prod-project.csv_upload.hit_master_data`
   WHERE UPPER(team) = 'HITS' AND good_seller IS NULL) AS total_sellers
