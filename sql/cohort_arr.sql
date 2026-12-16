-- Hit cohorts: one row per seller that hit (hit_master_data, hit weeks from 2026-W11), with the early metrics of the two weeks that earned the hit
-- (the hit week and the week before, from gc_view_3) and the average daily ARR that came later (weeks 3-10 after the hit = a8, weeks 3-14 = a12, zero on days without ARR).
-- t5k = 1 for the 1k-5k HITS program. age = days from the hit week start to two days ago; the dashboard only uses a8 when age >= 76 and a12 when age >= 104.
WITH h AS (
  SELECT CAST(seller_id AS STRING) seller_id, MIN(hit_year_week) hw, ANY_VALUE(team) team
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE hit_year_week IS NOT NULL AND hit_year_week >= 202611
  GROUP BY 1
),
hh AS (
  SELECT *, DATE_ADD(DATE_TRUNC(DATE(DIV(hw, 100), 1, 4), ISOWEEK), INTERVAL (MOD(hw, 100) - 1) * 7 DAY) m0 FROM h
),
e AS (
  SELECT hh.seller_id, SUM(g.marketing_spend) sp, SUM(g.true_gmv) tg, SUM(g.gmv) gmv, SUM(g.delivered) dl, SUM(g.rtos) rt, SUM(g.cancelled) cn, SUM(g.total_orders) o, SUM(g.nmv) nmv, SUM(g.profit_loss_abs2) pr
  FROM hh JOIN `nushop.gc_view_3` g ON CAST(g.seller_id AS STRING) = hh.seller_id AND g.start_date BETWEEN DATE_SUB(hh.m0, INTERVAL 7 DAY) AND hh.m0
  GROUP BY 1
),
a AS (
  SELECT hh.seller_id,
    SUM(IF(d.date <= DATE_ADD(hh.m0, INTERVAL 76 DAY), IFNULL(d.arr_overall, 0), 0)) / 56 a8,
    SUM(IFNULL(d.arr_overall, 0)) / 84 a12
  FROM hh JOIN `analytics.seller_wise_day_wise_arr_frm_jan25` d ON CAST(d.seller_id AS STRING) = hh.seller_id
    AND d.date BETWEEN DATE_ADD(hh.m0, INTERVAL 21 DAY) AND DATE_ADD(hh.m0, INTERVAL 104 DAY)
  GROUP BY 1
)
SELECT hh.hw, IF(hh.team = 'HITS', 1, 0) t5k,
  DATE_DIFF(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY), hh.m0, DAY) age,
  ROUND(e.sp) sp, ROUND(e.tg) tg, ROUND(e.gmv) gmv, e.dl, e.rt, e.cn, e.o, ROUND(e.nmv) nmv, ROUND(e.pr) pr,
  ROUND(IFNULL(a.a8, 0)) a8, ROUND(IFNULL(a.a12, 0)) a12
FROM hh JOIN e ON e.seller_id = hh.seller_id LEFT JOIN a ON a.seller_id = hh.seller_id
ORDER BY hh.hw
