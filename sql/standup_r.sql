-- Standup for accounts moved from Revenue: the same numbers as standup.sql, but the account list and each account's GL / GM come from sql/revenue_sellers.tsv (the account rows are filled in by api/refresh.js). Generated from standup.sql.
-- Standup: one row per account (the refresh job rolls these up per GL and keeps the account list for the drop-down). HITS accounts (team = HITS, no good-seller tag).
-- assigned = all such accounts of the GL; spend3500 = accounts with 7-day pre-tax spend >= 3,500 (same rule as the TS tab).
-- y_live / t_live = accounts with spend > 10 yesterday / today (IST). paused = accounts that spent > 10 on some day D-6..D-3 but <= 10 on both yesterday and the day before (paused 2+ days).
-- arr_y = yesterday's ARR (arr_overall). calls = outbound calls attempted yesterday by the GL to their assigned accounts; called = distinct accounts called.
WITH mp AS (
  SELECT DISTINCT COALESCE(sl.sid, r.seller_id) seller_id, r.gl, r.gm
  FROM UNNEST(ARRAY<STRUCT<seller_id STRING, gl STRING, gm STRING>>[__ROWS__]) r
  LEFT JOIN (SELECT CAST(_id AS STRING) sid FROM nushop.sellers) sl ON STARTS_WITH(sl.sid, r.seller_id)
),
base AS (SELECT DISTINCT seller_id FROM mp),
total_spend AS (
  SELECT seller_id, DATE(date) spend_date, marketing_channel, spend/1.18 spend
  FROM `nushop.marketing_spends`
  WHERE DATE(date) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY)
    AND DATE(date) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY)
    AND marketing_channel IN ('facebook','google')
    AND (remarks IS NULL OR (remarks NOT IN ('December Cashback Calculation & Payout Summary','Spends not captured','Google Ads Promo Credit','Spend not Captured')
      AND remarks NOT LIKE 'Manual amount received%' AND remarks NOT LIKE 'Manual Amt received%' AND remarks NOT LIKE 'Manual amt received%'
      AND remarks NOT LIKE '%Bank receipt-UTR:%' AND LOWER(remarks) NOT LIKE 'excl%pnl_%' AND LOWER(remarks) NOT LIKE 'spend%not%captured'))
  UNION ALL
  SELECT seller_id, spend_date, 'google', spend FROM `nushop.google_marketing_insights_master`
  WHERE breakdown_key IS NULL AND spend_date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  UNION ALL
  SELECT seller_id, DATE(spend_date,'Asia/Kolkata'), 'facebook', spend FROM `fb_marketings.fb_marketing_insights`
  WHERE breakdown_key IS NULL AND DATE(spend_date,'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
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
glu AS (
  SELECT REGEXP_REPLACE(TRIM(CONCAT(first_name, ' ', IFNULL(last_name, ''))), r'\s+', ' ') nm, ANY_VALUE(_id) uid FROM nushop.users GROUP BY 1
),
mgr AS (
  SELECT mp.seller_id, mp.gm, mp.gl, glu.uid gl_id FROM mp LEFT JOIN glu ON glu.nm = mp.gl
),
w1 AS (
  -- previous ISO week (Monday-Sunday): spend and overall P&L % from gc_view_3, used for BH (P&L >= 5%) and breakeven BH (P&L > 0%) on accounts with W-1 spend >= 3,000.
  SELECT CAST(seller_id AS STRING) seller_id,
    SUM(marketing_spend) w1_spend,
    SAFE_DIVIDE(SUM(profit_loss_abs2), SUM(nmv)) * 100 w1_pnl
  FROM `nushop.gc_view_3`
  WHERE year_week = FORMAT_DATE('%G%V', DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 7 DAY))
  GROUP BY 1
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
  IFNULL(r.arr_y, 0) arr_y, IFNULL(cl.n, 0) calls, IFNULL(w.w1_spend, 0) w1_spend, w.w1_pnl
FROM base b
LEFT JOIN agg a ON a.seller_id = b.seller_id
LEFT JOIN mgr m ON m.seller_id = b.seller_id
LEFT JOIN arr r ON r.seller_id = b.seller_id
LEFT JOIN w1 w ON w.seller_id = b.seller_id
LEFT JOIN calls cl ON cl.seller_id = b.seller_id AND cl.user_id = m.gl_id
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
ORDER BY gm, gl, mg7 DESC
