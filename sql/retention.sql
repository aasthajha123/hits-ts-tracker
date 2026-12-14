-- Retention recovery: HITS accounts (team = HITS, no good-seller tag) and accounts moved from Revenue (list in sql/revenue_sellers.tsv, injected by the refresh) that were once high spend and high ARR but have had no Meta spend for the last 15 days.
-- High = peak weekly Meta spend >= 20,000 and peak monthly ARR >= 5,000 since Jan 2025. Paused = no Meta spend in fb_marketing_insights for the last 4 days (today and the 3 days before). Hypercare (GM Anshika Satpathy) is kept and tagged on the page.
WITH mp AS (
  SELECT DISTINCT r.seller_id, r.gl, r.gm FROM UNNEST(ARRAY<STRUCT<seller_id STRING, gl STRING, gm STRING>>[__ROWS__]) r
),
hits AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id FROM `blitzscale-prod-project.csv_upload.hit_master_data` WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type = 'growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type = 'growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant') GROUP BY 1
),
base AS (
  SELECT seller_id, gl, gm, 'revenue' src FROM mp
  UNION ALL
  SELECT h.seller_id, IFNULL(m.gl, 'Unassigned'), IFNULL(m.gm, 'Unassigned'), 'hits' FROM hits h LEFT JOIN mgr m ON m.seller_id = h.seller_id WHERE h.seller_id NOT IN (SELECT seller_id FROM mp)
),
ids AS (SELECT DISTINCT seller_id sid FROM base),
wkly AS (
  SELECT CAST(g.seller_id AS STRING) seller_id, DATE(g.week_start_date) w, ABS(SUM(IFNULL(g.total_marketing_spend, 0))) sp
  FROM `blitzscale-prod-project.analytics.seller_fb_pnl_weekly` g JOIN ids ON ids.sid = CAST(g.seller_id AS STRING)
  WHERE DATE(g.week_start_date) >= '2025-01-01' GROUP BY 1, 2
),
pk AS (
  SELECT seller_id, ARRAY_AGG(STRUCT(w, sp) ORDER BY sp DESC LIMIT 1)[OFFSET(0)] t, ARRAY_AGG(IF(sp > 0, w, NULL) IGNORE NULLS ORDER BY w DESC LIMIT 1)[SAFE_OFFSET(0)] last_wk FROM wkly GROUP BY 1
),
rec AS (
  SELECT CAST(f.seller_id AS STRING) seller_id,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY), f.spend, 0)) sp4,
    MAX(IF(f.spend > 0, DATE(f.spend_date, 'Asia/Kolkata'), NULL)) last_d
  FROM `fb_marketings.fb_marketing_insights` f JOIN ids ON ids.sid = CAST(f.seller_id AS STRING)
  WHERE f.breakdown_key IS NULL AND f.spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 180 DAY)) GROUP BY 1
),
ld AS (SELECT MAX(date) d FROM `analytics.seller_wise_day_wise_arr_frm_jan25`),
dm AS (
  SELECT CAST(a.seller_id AS STRING) seller_id, EXTRACT(YEAR FROM a.date) * 100 + EXTRACT(MONTH FROM a.date) ym, SUM(IFNULL(a.arr_overall, 0)) s
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25` a JOIN ids ON ids.sid = CAST(a.seller_id AS STRING) GROUP BY 1, 2
),
mon AS (
  SELECT d.seller_id, d.ym, d.s / IF(d.ym = EXTRACT(YEAR FROM l.d) * 100 + EXTRACT(MONTH FROM l.d), EXTRACT(DAY FROM l.d), EXTRACT(DAY FROM LAST_DAY(DATE(DIV(d.ym, 100), MOD(d.ym, 100), 1)))) arr
  FROM dm d CROSS JOIN ld l
),
mxm AS (SELECT seller_id, ARRAY_AGG(STRUCT(ym, arr) ORDER BY arr DESC LIMIT 1)[OFFSET(0)] t FROM mon GROUP BY 1),
curm AS (SELECT seller_id, arr FROM mon WHERE ym = (SELECT EXTRACT(YEAR FROM d) * 100 + EXTRACT(MONTH FROM d) FROM ld))
SELECT b.seller_id, IFNULL(TRIM(s.display_name), b.seller_id) name, b.gl, b.gm, b.src,
  CAST(ROUND(p.t.sp) AS INT64) pk, CAST(p.t.w AS STRING) pkw,
  CAST(ROUND(mm.t.arr) AS INT64) pa, mm.t.ym pam,
  CAST(ROUND(IFNULL(c.arr, 0)) AS INT64) ca,
  CAST(IFNULL(r.last_d, p.last_wk) AS STRING) lw
FROM base b
JOIN pk p ON p.seller_id = b.seller_id
LEFT JOIN rec r ON r.seller_id = b.seller_id
JOIN mxm mm ON mm.seller_id = b.seller_id
LEFT JOIN curm c ON c.seller_id = b.seller_id
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
WHERE IFNULL(r.sp4, 0) = 0 AND p.t.sp >= 20000 AND mm.t.arr >= 5000
ORDER BY p.t.sp DESC
