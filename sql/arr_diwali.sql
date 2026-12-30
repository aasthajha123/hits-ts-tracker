-- ARR cohort page, Diwali comparison: total daily ARR of each bucket, counted in days from Diwali (20 Oct 2025 and 8 Nov 2026), same ARR source as Metabase card 7636 (database 23).
-- "Before Diwali" = days -35 to -15 (it stops two weeks before Diwali, ahead of the festive pauses).
-- rev / hc: today's sellers of that bucket that had already hit before that year's window. hits: sellers averaging $1k-10k in that window; for 2025 from the whole company (today's Hits team had almost no sellers then), for 2026 from the Hits team, already hit before the window.
-- __ROWS__ is replaced with STRUCT(seller id AS sid, bucket AS g, hit month AS k) items. "a" = day:arr,... in US dollars.
WITH g AS (
  SELECT * FROM UNNEST([__ROWS__])
),
yr AS (
  SELECT '2025' AS y, DATE '2025-10-20' AS d, '202509' AS cut
  UNION ALL SELECT '2026', DATE '2026-11-08', '202609'
),
r AS (
  SELECT yr.y, CAST(t.seller_id AS STRING) AS sid, DATE_DIFF(t.date, yr.d, DAY) AS rel, SUM(IFNULL(t.arr_overall, 0)) AS a
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25` t
  JOIN yr ON t.date BETWEEN DATE_SUB(yr.d, INTERVAL 35 DAY) AND DATE_ADD(yr.d, INTERVAL 146 DAY)
  WHERE t.date BETWEEN '2025-09-15' AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  GROUP BY 1, 2, 3
),
base AS (
  SELECT y, sid, SUM(a) / 21 AS b FROM r WHERE rel BETWEEN -35 AND -15 GROUP BY 1, 2
),
pool AS (
  SELECT 'hits' AS g, y, sid FROM base WHERE y = '2025' AND b >= 1000 AND b < 10000
  UNION ALL
  SELECT 'hits', base.y, base.sid FROM base JOIN g ON g.sid = base.sid AND g.g = 'hits' WHERE base.y = '2026' AND base.b >= 1000 AND base.b < 10000 AND g.k != '' AND g.k <= '202609'
  UNION ALL
  SELECT g.g, yr.y, g.sid FROM g CROSS JOIN yr WHERE g.g IN ('rev', 'hc') AND g.k != '' AND g.k <= yr.cut
),
n AS (
  SELECT g, y, COUNT(DISTINCT sid) AS sellers FROM pool GROUP BY 1, 2
),
daily AS (
  SELECT pool.g, pool.y, r.rel, SUM(r.a) AS a FROM pool JOIN r ON r.y = pool.y AND r.sid = pool.sid GROUP BY 1, 2, 3
)
SELECT daily.g, daily.y, ANY_VALUE(n.sellers) AS sellers,
  STRING_AGG(CONCAT(CAST(rel AS STRING), ':', CAST(CAST(ROUND(a) AS INT64) AS STRING)), ',' ORDER BY rel) AS a
FROM daily JOIN n ON n.g = daily.g AND n.y = daily.y
GROUP BY 1, 2
ORDER BY 1, 2
