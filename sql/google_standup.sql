-- Google standup, built on the dashboard 837 "Google 2" definitions (cards 14647 go-live %, 16679 yesterday S/L, 15329 S/L metrics).
-- Universe: one row per seller in hit_master_data with team = HITS or hit2 = 1, good_seller IS NULL (1k-5k sellers incl. HIT2).
-- golive = lifetime Google spend above Rs 10 (all history, pre-tax). Dashboard S/live = accounts spending over Rs 1 that day / golive accounts.
-- live on a day = gone live and that day's ISO week is between the hit week and the earlier of hit2 week / first google_hit_data week.
-- spender = live and Google spend > 0 that day. S/live = spenders / live. GL id = google_growth_lead (else growth_consultant / growth_lead); GM id = google_growth_manager (else growth_manager).
WITH hs0 AS (
  SELECT CAST(seller_id AS STRING) seller_id, CAST(hit_year_week AS INT64) hit_wk, CAST(hit2_year_week AS INT64) hit2_wk, seller_name
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE (team = 'HITS' OR hit2 = 1) AND good_seller IS NULL AND hit_year_week IS NOT NULL
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY CAST(hit_year_week AS INT64)) = 1
),
-- The Moved from Revenue accounts listed in sql/google_revenue.tsv are added to the universe (hit week 0, so no hit-week window applies to them).
xr AS (SELECT sid, sname FROM UNNEST([__XROWS__])),
hs AS (
  SELECT seller_id, hit_wk, hit2_wk, seller_name FROM hs0
  UNION ALL
  SELECT x.sid, 0, CAST(NULL AS INT64), x.sname FROM xr x LEFT JOIN hs0 h0 ON h0.seller_id = x.sid WHERE h0.seller_id IS NULL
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
    AND (CAST(seller_id AS STRING) IN (SELECT seller_id FROM hs0) OR CAST(seller_id AS STRING) IN (SELECT sid FROM xr))
    AND marketing_channel = 'google'
    AND (remarks IS NULL OR (remarks NOT IN ('December Cashback Calculation & Payout Summary','Spends not captured','Google Ads Promo Credit','Spend not Captured')
      AND remarks NOT LIKE 'Manual amount received%' AND remarks NOT LIKE 'Manual Amt received%' AND remarks NOT LIKE 'Manual amt received%'
      AND remarks NOT LIKE '%Bank receipt-UTR:%' AND LOWER(remarks) NOT LIKE 'excl%pnl_%' AND LOWER(remarks) NOT LIKE 'spend%not%captured'))
  UNION ALL
  SELECT CAST(seller_id AS STRING), spend_date, spend FROM `nushop.google_marketing_insights_master`
  WHERE breakdown_key IS NULL AND spend_date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
),
dd AS (SELECT seller_id, d, SUM(spend) sp FROM total_spend GROUP BY 1, 2),
-- Lifetime Google spend per seller (all history, pre-tax). Golive = lifetime spend above Rs 10.
life AS (SELECT seller_id, SUM(sp) life_sp FROM dd GROUP BY 1),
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
    SUM(IF(d = CURRENT_DATE('Asia/Kolkata'), sp, 0)) t_sp,
    SUM(IF(d = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY), sp, 0)) d2_sp,
    SUM(IF(d >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY), sp, 0)) mg7,
    MAX(IF(d >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY) AND d <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY) AND sp > 10, 1, 0)) was_live
  FROM dd GROUP BY 1
),
-- Manager ids only (names are looked up and cached by the refresh job, because the users table is expensive to scan).
mgr0 AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    ANY_VALUE(IF(manager_type='google_growth_manager', CAST(manager_id AS STRING), NULL)) ggm,
    ANY_VALUE(IF(manager_type='growth_manager', CAST(manager_id AS STRING), NULL)) gm0,
    ANY_VALUE(IF(manager_type='google_growth_lead', CAST(manager_id AS STRING), NULL)) ggl,
    ANY_VALUE(IF(manager_type='growth_consultant', CAST(manager_id AS STRING), NULL)) gc,
    ANY_VALUE(IF(manager_type='growth_lead', CAST(manager_id AS STRING), NULL)) gl0
  FROM nushop.seller_managers
  WHERE manager_type IN ('google_growth_manager','growth_manager','google_growth_lead','growth_consultant','growth_lead')
  GROUP BY 1
),
mgr AS (SELECT seller_id, COALESCE(ggm, gm0) gm_id, COALESCE(ggl, gc, gl0) gl_id, gc mgl_id, gm0 mgm_id FROM mgr0),
f AS (
  SELECT h.seller_id, h.seller_name, h.hit_wk, h.hit2_wk, g.golive_date, gh.ghw,
    DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY) yd, CURRENT_DATE('Asia/Kolkata') td,
    IFNULL(s.y_sp, 0) y_sp, IFNULL(s.t_sp, 0) t_sp, IFNULL(s.d2_sp, 0) d2_sp, IFNULL(s.mg7, 0) mg7, IFNULL(s.was_live, 0) was_live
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
SELECT l.seller_id, TRIM(l.seller_name) name, m.gl_id, m.gm_id, m.mgl_id, m.mgm_id,
  ROUND(l.y_sp, 2) y_amt, ROUND(l.t_sp, 2) t_amt, ROUND(l.mg7, 2) mg7, IF(l.was_live = 1 AND l.y_sp <= 10 AND l.d2_sp <= 10, 1, 0) paused,
  IF(IFNULL(lf.life_sp, 0) > 10, 1, 0) golive, ROUND(IFNULL(lf.life_sp, 0), 2) life_amt, l.y_live, IF(l.y_live = 1 AND l.y_sp > 0, 1, 0) y_spend,
  l.t_live, IF(l.t_live = 1 AND l.t_sp > 0, 1, 0) t_spend
FROM fl l
LEFT JOIN mgr m ON m.seller_id = l.seller_id
LEFT JOIN life lf ON lf.seller_id = l.seller_id
ORDER BY name
