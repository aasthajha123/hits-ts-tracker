-- Google standup, built on the dashboard 837 "Google 2" definitions (cards 14647 go-live %, 16679 yesterday S/L, 15329 S/L metrics).
-- Universe: one row per seller in hit_master_data with team = HITS or hit2 = 1, good_seller IS NULL (1k-5k sellers incl. HIT2).
-- golive = first day with Google spend >= 1 inside the seller's 1k-5k window (hit week .. hit2 week).
-- live on a day = gone live and that day's ISO week is between the hit week and the earlier of hit2 week / first google_hit_data week.
-- spender = live and Google spend > 0 that day. S/live = spenders / live. GL = google_growth_lead (else growth_consultant / growth_lead); GM = google_growth_manager (else growth_manager).
WITH hs AS (
  SELECT CAST(seller_id AS STRING) seller_id, CAST(hit_year_week AS INT64) hit_wk, CAST(hit2_year_week AS INT64) hit2_wk
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE (team = 'HITS' OR hit2 = 1) AND good_seller IS NULL AND hit_year_week IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY CAST(hit_year_week AS INT64)) = 1
),
gh AS (
  SELECT CAST(seller_id AS STRING) seller_id, CAST(hit_week AS INT64) ghw
  FROM `blitzscale-prod-project.csv_upload.google_hit_data`
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hit_week) = 1
),
total_spend AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATE(date) d, spend/1.18 spend
  FROM `nushop.marketing_spends`
  WHERE DATE(date) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY)
    AND DATE(date) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 400 DAY)
    AND marketing_channel = 'google'
    AND (remarks IS NULL OR (remarks NOT IN ('December Cashback Calculation & Payout Summary','Spends not captured','Google Ads Promo Credit','Spend not Captured')
      AND remarks NOT LIKE 'Manual amount received%' AND remarks NOT LIKE 'Manual Amt received%' AND remarks NOT LIKE 'Manual amt received%'
      AND remarks NOT LIKE '%Bank receipt-UTR:%' AND LOWER(remarks) NOT LIKE 'excl%pnl_%' AND LOWER(remarks) NOT LIKE 'spend%not%captured'))
  UNION ALL
  SELECT CAST(seller_id AS STRING), spend_date, spend FROM `nushop.google_marketing_insights_master`
  WHERE breakdown_key IS NULL AND spend_date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
),
dd AS (SELECT seller_id, d, SUM(spend) sp FROM total_spend GROUP BY 1, 2),
golive AS (
  SELECT h.seller_id, MIN(x.d) golive_date
  FROM hs h JOIN dd x ON x.seller_id = h.seller_id AND x.sp >= 1
    AND CAST(FORMAT_DATE('%G%V', x.d) AS INT64) >= h.hit_wk
    AND (h.hit2_wk IS NULL OR CAST(FORMAT_DATE('%G%V', x.d) AS INT64) <= h.hit2_wk)
  GROUP BY 1
),
sp AS (
  SELECT seller_id,
    SUM(IF(d = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), sp, 0)) y_sp,
    SUM(IF(d = CURRENT_DATE('Asia/Kolkata'), sp, 0)) t_sp
  FROM dd GROUP BY 1
),
mgr0 AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='google_growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) ggm,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm0,
    ANY_VALUE(IF(sm.manager_type='google_growth_lead', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) ggl,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gc,
    ANY_VALUE(IF(sm.manager_type='growth_lead', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl0
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('google_growth_manager','growth_manager','google_growth_lead','growth_consultant','growth_lead')
  GROUP BY 1
),
mgr AS (SELECT seller_id, COALESCE(ggm, gm0) gm, COALESCE(ggl, gc, gl0) gl FROM mgr0),
f AS (
  SELECT h.seller_id, h.hit_wk, h.hit2_wk, g.golive_date, gh.ghw,
    DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY) yd, CURRENT_DATE('Asia/Kolkata') td,
    IFNULL(s.y_sp, 0) y_sp, IFNULL(s.t_sp, 0) t_sp
  FROM hs h LEFT JOIN golive g ON g.seller_id = h.seller_id LEFT JOIN gh ON gh.seller_id = h.seller_id LEFT JOIN sp s ON s.seller_id = h.seller_id
),
fl AS (
  SELECT *,
    IF(golive_date IS NOT NULL AND yd >= golive_date AND CAST(FORMAT_DATE('%G%V', yd) AS INT64) >= hit_wk
       AND CAST(FORMAT_DATE('%G%V', yd) AS INT64) <= LEAST(IFNULL(hit2_wk, 999999), IFNULL(ghw, 999999)), 1, 0) y_live,
    IF(golive_date IS NOT NULL AND td >= golive_date AND CAST(FORMAT_DATE('%G%V', td) AS INT64) >= hit_wk
       AND CAST(FORMAT_DATE('%G%V', td) AS INT64) <= LEAST(IFNULL(hit2_wk, 999999), IFNULL(ghw, 999999)), 1, 0) t_live
  FROM f
)
SELECT l.seller_id, TRIM(s.display_name) name, IFNULL(m.gl, 'Unassigned') gl, IFNULL(m.gm, 'Unassigned') gm,
  IF(l.golive_date IS NOT NULL, 1, 0) golive, l.y_live, IF(l.y_live = 1 AND l.y_sp > 0, 1, 0) y_spend,
  l.t_live, IF(l.t_live = 1 AND l.t_sp > 0, 1, 0) t_spend
FROM fl l
LEFT JOIN mgr m ON m.seller_id = l.seller_id
LEFT JOIN nushop.sellers s ON s._id = l.seller_id
ORDER BY gm, gl, name
