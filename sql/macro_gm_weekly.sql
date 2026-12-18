-- Macro view, GM view (weekly): per GM and GC, per ISO week for the last 6 weeks (the current one is partial), for the account list (1k-5k HITS, or Moved from Revenue; api/refresh.js swaps the list).
-- act = accounts spending 3,000+ in the week, bh = those at overall P&L >= 5%, be = those above 0% (gc_view_3, same as macro_weekly.sql).
WITH base AS (
  SELECT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  GROUP BY 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gc
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager','growth_consultant')
  GROUP BY 1
),
own AS (
  SELECT b.seller_id, IFNULL(m.gm, 'No GM') gm, IFNULL(m.gc, 'No GL') gc
  FROM base b LEFT JOIN mgr m ON m.seller_id = b.seller_id
),
wk AS (
  SELECT CAST(seller_id AS STRING) seller_id, year_week, MIN(start_date) sd,
    SUM(marketing_spend) sp, SUM(nmv) nmv, SUM(profit_loss_abs2) pr
  FROM `nushop.gc_view_3`
  WHERE year_week >= FORMAT_DATE('%G%V', DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 5 WEEK))
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1, 2
)
SELECT o.gm, o.gc, wk.year_week w, CAST(MIN(wk.sd) AS STRING) ws,
  COUNTIF(wk.sp >= 3000) act,
  COUNTIF(wk.sp >= 3000 AND SAFE_DIVIDE(wk.pr, wk.nmv) * 100 >= 5) bh,
  COUNTIF(wk.sp >= 3000 AND SAFE_DIVIDE(wk.pr, wk.nmv) * 100 > 0) be,
  ROUND(SUM(wk.sp)) sp
FROM wk JOIN own o ON o.seller_id = wk.seller_id
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3
