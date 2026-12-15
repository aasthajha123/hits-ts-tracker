-- Macro view, weekly: totals per ISO week (last 13 weeks, the current one is partial) for the account list (1k-5k HITS, or Moved from Revenue; api/refresh.js swaps the list).
-- All weekly numbers come from gc_view_3. act = accounts spending 3,000+ in the week, bh = those at overall P&L >= 5%, be = those above 0%.
WITH base AS (
  SELECT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  GROUP BY 1
),
wk AS (
  SELECT CAST(seller_id AS STRING) seller_id, year_week, MIN(start_date) sd,
    SUM(marketing_spend) sp, SUM(true_gmv) tg, SUM(gmv) gmv, SUM(nmv) nmv, SUM(delivered) dl, SUM(rtos) rt,
    SUM(cancelled) cn, SUM(total_orders) o, SUM(logistics_spend) lg, SUM(profit_loss_abs2) pr
  FROM `nushop.gc_view_3`
  WHERE year_week >= FORMAT_DATE('%G%V', DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 12 WEEK))
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2
)
SELECT year_week w, CAST(MIN(sd) AS STRING) ws,
  COUNTIF(sp >= 3000) act,
  COUNTIF(sp >= 3000 AND SAFE_DIVIDE(pr, nmv) * 100 >= 5) bh,
  COUNTIF(sp >= 3000 AND SAFE_DIVIDE(pr, nmv) * 100 > 0) be,
  ROUND(SUM(sp)) sp, ROUND(SUM(tg)) tg, ROUND(SUM(gmv)) gmv, ROUND(SUM(nmv)) nmv,
  SUM(dl) dl, SUM(rt) rt, SUM(cn) cn, SUM(o) o, ROUND(SUM(lg)) lg, ROUND(SUM(pr)) pr,
  (SELECT COUNT(*) FROM base) assigned
FROM wk
GROUP BY year_week
ORDER BY year_week
