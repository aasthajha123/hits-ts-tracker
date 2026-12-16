-- Hit cohorts: one row per seller that hit since 2025 (csv_upload.hit_master_data), with
--   early metrics = the two weeks that earned the hit (the hit week and the week before, from gc_view_3), and
--   m6  = average daily ARR in month 6 after the hit month (hit month = month holding the Thursday of the hit week; days without ARR count as zero),
--   cur = average daily ARR over the last 28 complete days.
-- Only hits whose month 6 is complete are returned. The refresh runs this twice (2025 hits, 2026 hits) to stay under the 2,000-row result limit.
-- t5k = 1 for the 1k-5k HITS program; m6m = the month-6 month as YYYYMM; c1 / c2 = the seller's main category and sub-category (the one holding most of their products).
WITH h AS (
  SELECT CAST(seller_id AS STRING) seller_id, MIN(hit_year_week) hw, ANY_VALUE(team) team, ANY_VALUE(seller_name) nm
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE hit_year_week IS NOT NULL AND hit_year_week >= 202501 /*PART*/
    AND CAST(seller_id AS STRING) NOT IN ('6891985a317e68f10ecaffca','697c7e42120fd577706e7c23','68356cde72a04e21d267e053','69de323a317e68f10e91876b','Shopdeck')
  GROUP BY 1
),
hh AS (
  SELECT *, DATE_ADD(DATE_TRUNC(DATE(DIV(hw, 100), 1, 4), ISOWEEK), INTERVAL (MOD(hw, 100) - 1) * 7 DAY) m0 FROM h
),
hm AS (
  SELECT *, DATE_ADD(DATE_TRUNC(DATE_ADD(m0, INTERVAL 3 DAY), MONTH), INTERVAL 6 MONTH) m6s FROM hh
),
hd AS (
  SELECT *, DATE_ADD(m6s, INTERVAL 1 MONTH) m6e FROM hm
  WHERE DATE_ADD(m6s, INTERVAL 1 MONTH) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY)
),
e AS (
  SELECT hd.seller_id, SUM(g.marketing_spend) sp, SUM(g.true_gmv) tg, SUM(g.gmv) gmv, SUM(g.delivered) dl, SUM(g.rtos) rt, SUM(g.cancelled) cn, SUM(g.total_orders) o, SUM(g.nmv) nmv, SUM(g.profit_loss_abs2) pr
  FROM hd JOIN `nushop.gc_view_3` g ON CAST(g.seller_id AS STRING) = hd.seller_id AND g.start_date BETWEEN DATE_SUB(hd.m0, INTERVAL 7 DAY) AND hd.m0
  GROUP BY 1
),
a AS (
  SELECT hd.seller_id,
    SUM(IF(d.date >= hd.m6s AND d.date < hd.m6e, IFNULL(d.arr_overall, 0), 0)) / DATE_DIFF(ANY_VALUE(hd.m6e), ANY_VALUE(hd.m6s), DAY) m6,
    SUM(IF(d.date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 29 DAY) AND d.date <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY), IFNULL(d.arr_overall, 0), 0)) / 28 cur
  FROM hd JOIN `analytics.seller_wise_day_wise_arr_frm_jan25` d ON CAST(d.seller_id AS STRING) = hd.seller_id
    AND ((d.date >= hd.m6s AND d.date < hd.m6e) OR d.date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 29 DAY))
  GROUP BY 1
),
cp AS (
  SELECT CAST(p.seller_id AS STRING) seller_id, t.l1, t.l2, COUNT(*) n
  FROM `nushop.customer_products` p JOIN `nushop.category_tagged` t ON t.product_id = p.customer_product_short_id
  WHERE p.created_at >= TIMESTAMP('2020-01-01') AND CAST(p.seller_id AS STRING) IN (SELECT seller_id FROM hd)
  GROUP BY 1, 2, 3
),
c1 AS (
  SELECT seller_id, l1 FROM (SELECT seller_id, l1, SUM(n) s FROM cp WHERE l1 IS NOT NULL GROUP BY 1, 2)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY s DESC) = 1
),
c2 AS (
  SELECT seller_id, l2 FROM (SELECT seller_id, l2, SUM(n) s FROM cp WHERE l2 IS NOT NULL GROUP BY 1, 2)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY s DESC) = 1
)
SELECT hd.seller_id id, hd.nm, hd.hw, IF(hd.team = 'HITS', 1, 0) t5k, CAST(FORMAT_DATE('%Y%m', hd.m6s) AS INT64) m6m,
  ROUND(e.sp) sp, ROUND(e.tg) tg, ROUND(e.gmv) gmv, e.dl, e.rt, e.cn, e.o, ROUND(e.nmv) nmv, ROUND(e.pr) pr,
  ROUND(IFNULL(a.m6, 0)) m6, ROUND(IFNULL(a.cur, 0)) cur, IFNULL(c1.l1, '') c1, IFNULL(c2.l2, '') c2
FROM hd JOIN e ON e.seller_id = hd.seller_id LEFT JOIN a ON a.seller_id = hd.seller_id LEFT JOIN c1 ON c1.seller_id = hd.seller_id LEFT JOIN c2 ON c2.seller_id = hd.seller_id
ORDER BY hd.hw
