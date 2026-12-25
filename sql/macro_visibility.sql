-- Macro view, Visibility: orders and ARR for 1k-5k HITS vs Moved from Revenue (the seller list inside Metabase card 19838), last 14 completed days and by hit cohort.
-- api/refresh.js fills the list from the card. A seller in both lists is counted under Moved from Revenue only. Orders as card 19861. ARR = arr_overall.
WITH rev AS (
  SELECT seller_id FROM UNNEST([__IDS__]) seller_id
),
hm AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    LOGICAL_OR((UPPER(team) = 'HITS' AND good_seller IS NULL) OR CAST(seller_id AS STRING) IN (__EXTRA__)) is_hits,
    MIN(CONCAT(CAST(hit_year AS STRING), '-', LPAD(CAST(hit_month AS STRING), 2, '0'))) cm
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  GROUP BY 1
),
base AS (
  SELECT r.seller_id, 'REV' b, IFNULL(hm.cm, 'No hit record') cm FROM rev r LEFT JOIN hm ON hm.seller_id = r.seller_id
  UNION ALL
  SELECT hm.seller_id, 'HITS' b, IFNULL(hm.cm, 'No hit record') FROM hm LEFT JOIN rev ON rev.seller_id = hm.seller_id WHERE hm.is_hits AND rev.seller_id IS NULL
),
days AS (
  SELECT d FROM UNNEST(GENERATE_DATE_ARRAY(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 14 DAY), DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY))) d
),
arr AS (
  SELECT bb.seller_id seller_id, date d, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25` t
  JOIN base bb ON bb.seller_id = CAST(t.seller_id AS STRING)
  WHERE date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 14 DAY) AND date < CURRENT_DATE('Asia/Kolkata')
  GROUP BY 1, 2
),
ord AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id, DATE(oi.createdat, 'Asia/Kolkata') d, COUNT(DISTINCT oi.seller_group_id) orders
  FROM `nushop.orderitems` oi
  JOIN base bo ON bo.seller_id = CAST(oi.seller_id AS STRING)
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 16 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 14 DAY)
    AND DATE(oi.createdat, 'Asia/Kolkata') < CURRENT_DATE('Asia/Kolkata')
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
  GROUP BY 1, 2
),
sd AS (
  SELECT b.seller_id, b.b, b.cm, days.d, IFNULL(o.orders, 0) orders, IFNULL(a.arr, 0) arr
  FROM base b CROSS JOIN days
  LEFT JOIN ord o ON o.seller_id = b.seller_id AND o.d = days.d
  LEFT JOIN arr a ON a.seller_id = b.seller_id AND a.d = days.d
)
SELECT 'day' kind, b, CAST(d AS STRING) k, COUNT(*) sellers, SUM(orders) orders, ROUND(SUM(arr)) arr FROM sd GROUP BY 2, 3
UNION ALL
SELECT 'cohort', b, cm, COUNT(DISTINCT seller_id), SUM(orders), ROUND(SUM(arr) / 7) FROM sd
WHERE d >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY) GROUP BY 2, 3
ORDER BY 1, 2, 3
