-- Google standup: HIT2 accounts (hit2 = 1 in hit_master_data), GOOGLE spend only. Same shape as standup.sql (one row per account; refresh job rolls up per GL).
-- GL = google_growth_lead (else growth_consultant / growth_lead); GM = google_growth_manager (else growth_manager).
-- live = Google spend > 10 that IST day; mg7 = Google 7-day pre-tax spend (3.5k+ rule); paused = spent > 10 on some day D-6..D-3 but <= 10 on yesterday and D-2.
WITH base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE (hit2 = 1 OR hit2_year_week IS NOT NULL)
),
total_spend AS (
  SELECT seller_id, DATE(date) spend_date, marketing_channel, spend/1.18 spend
  FROM `nushop.marketing_spends`
  WHERE DATE(date) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY)
    AND DATE(date) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY)
    AND marketing_channel = 'google'
    AND (remarks IS NULL OR (remarks NOT IN ('December Cashback Calculation & Payout Summary','Spends not captured','Google Ads Promo Credit','Spend not Captured')
      AND remarks NOT LIKE 'Manual amount received%' AND remarks NOT LIKE 'Manual Amt received%' AND remarks NOT LIKE 'Manual amt received%'
      AND remarks NOT LIKE '%Bank receipt-UTR:%' AND LOWER(remarks) NOT LIKE 'excl%pnl_%' AND LOWER(remarks) NOT LIKE 'spend%not%captured'))
  UNION ALL
  SELECT seller_id, spend_date, 'google', spend FROM `nushop.google_marketing_insights_master`
  WHERE breakdown_key IS NULL AND spend_date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
),
dd AS (
  SELECT CAST(seller_id AS STRING) seller_id, spend_date d, SUM(spend) sp FROM total_spend GROUP BY 1, 2
),
agg AS (
  SELECT seller_id,
    SUM(IF(d >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY), sp, 0)) mg7,
    SUM(IF(d = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), sp, 0)) y_sp,
    SUM(IF(d = CURRENT_DATE('Asia/Kolkata'), sp, 0)) t_sp,
    SUM(IF(d = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY), sp, 0)) d2_sp,
    MAX(IF(d <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY) AND sp > 10, 1, 0)) was_live
  FROM dd GROUP BY 1
),
mgr0 AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='google_growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) ggm,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm0,
    ANY_VALUE(IF(sm.manager_type='google_growth_lead', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) ggl,
    ANY_VALUE(IF(sm.manager_type='google_growth_lead', sm.manager_id, NULL)) ggl_id,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gc,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', sm.manager_id, NULL)) gc_id,
    ANY_VALUE(IF(sm.manager_type='growth_lead', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl0,
    ANY_VALUE(IF(sm.manager_type='growth_lead', sm.manager_id, NULL)) gl0_id
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('google_growth_manager','growth_manager','google_growth_lead','growth_consultant','growth_lead')
  GROUP BY 1
),
-- Google team first (google_growth_lead / google_growth_manager); falls back to growth consultant / growth lead and growth manager.
mgr AS (
  SELECT seller_id, COALESCE(ggm, gm0) gm, COALESCE(ggl, gc, gl0) gl, COALESCE(ggl_id, gc_id, gl0_id) gl_id FROM mgr0
),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(IFNULL(arr_overall, 0)) arr_y
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25`
  WHERE date = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  GROUP BY 1
),
calls AS (
  SELECT c.seller_id, c.user_id, COUNT(*) n
  FROM nushop.exotel_call_details c
  WHERE DATE(c.created_at, 'Asia/Kolkata') = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
    AND DATE(c.created_at) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY)
    AND c.call_type = 'outbound'
  GROUP BY 1, 2
)
SELECT b.seller_id, TRIM(s.display_name) name, IFNULL(m.gl, 'Unassigned') gl, IFNULL(m.gm, 'Unassigned') gm,
  IFNULL(a.mg7, 0) mg7, IFNULL(a.y_sp, 0) y_sp, IFNULL(a.t_sp, 0) t_sp, IFNULL(a.d2_sp, 0) d2_sp, IFNULL(a.was_live, 0) was_live,
  IFNULL(r.arr_y, 0) arr_y, IFNULL(cl.n, 0) calls
FROM base b
LEFT JOIN agg a ON a.seller_id = b.seller_id
LEFT JOIN mgr m ON m.seller_id = b.seller_id
LEFT JOIN arr r ON r.seller_id = b.seller_id
LEFT JOIN calls cl ON cl.seller_id = b.seller_id AND cl.user_id = m.gl_id
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
ORDER BY gm, gl, mg7 DESC
