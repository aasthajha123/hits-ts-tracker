-- ARR cohort page, week vs week: orders per seller per Monday to Sunday week (IST), from the week of 14 Dec 2026 to the week of 28 Dec 2026, days up to yesterday only (database 23).
-- Same order rule as Macro view (card 19861): distinct seller_group_id, without invalid, initiated and enqueued. Cancelled orders are counted.
-- wk = "yyyyww:orders,...". __IDS__ is replaced with the quoted seller ids by api/refresh.js.
WITH o AS (
  SELECT CAST(oi.seller_id AS STRING) AS seller_id, FORMAT_DATE('%G%V', DATE(oi.createdat, 'Asia/Kolkata')) AS w, COUNT(DISTINCT oi.seller_group_id) AS n
  FROM `nushop.orderitems` oi
  JOIN (SELECT s FROM UNNEST([__IDS__]) s) ids ON ids.s = CAST(oi.seller_id AS STRING)
  WHERE oi.createdat >= TIMESTAMP('2026-12-13') AND oi.createdat < TIMESTAMP('2027-01-05')
    AND DATE(oi.createdat, 'Asia/Kolkata') BETWEEN '2026-12-14' AND LEAST(DATE '2027-01-03', DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY))
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
  GROUP BY 1, 2
)
SELECT seller_id, STRING_AGG(CONCAT(w, ':', CAST(n AS STRING)), ',' ORDER BY w) AS wk FROM o GROUP BY 1
