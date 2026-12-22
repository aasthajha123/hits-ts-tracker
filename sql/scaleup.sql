-- Scaleup: one row per account. Accounts = sellers moved from Revenue (list and new GL / GM in sql/revenue_sellers.tsv) plus the HITS standup sellers (team = HITS, no good-seller tag).
-- Hypercare (GM Anshika Satpathy) is removed afterwards by api/refresh.js. p1 / p2 = Meta (Facebook) net_profit_percentage from analytics.seller_fb_pnl_weekly (Metabase question 7240) for the last two completed ISO weeks (week starts are Mondays); a week with no Meta spend is left blank.
-- ys = Meta spend yesterday (IST), tsp = Meta spend so far today (IST), yb = daily budget at the same hourly snapshot yesterday (budget = latest snapshot, i.e. today's budget; btime = that snapshot time), ysm = Meta spend yesterday up to the same hour (hourly table; hs = latest hour of spend data today). budget = current total daily Meta budget (campaigns + ad sets, latest hourly snapshot). arr = yesterday's ARR (arr_overall). The account rows are filled in by api/refresh.js.
WITH nowt AS (
  SELECT CURRENT_DATE('Asia/Kolkata') d
),
wk AS (
  SELECT DATE_TRUNC(DATE_SUB(d, INTERVAL 7 DAY), ISOWEEK) m1, DATE_TRUNC(DATE_SUB(d, INTERVAL 14 DAY), ISOWEEK) m2 FROM nowt
),
mp AS (
  SELECT DISTINCT r.seller_id, r.gl, r.gm
  FROM UNNEST(ARRAY<STRUCT<seller_id STRING, gl STRING, gm STRING>>[__ROWS__]) r
),
hits AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type = 'growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type = 'growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
base AS (
  SELECT seller_id, gl, gm, 'revenue' src FROM mp
  UNION ALL
  SELECT h.seller_id, IFNULL(m.gl, 'Unassigned') gl, IFNULL(m.gm, 'Unassigned') gm, 'standup' src
  FROM hits h LEFT JOIN mgr m ON m.seller_id = h.seller_id
  LEFT JOIN (SELECT DISTINCT seller_id FROM mp) x ON x.seller_id = h.seller_id
  WHERE x.seller_id IS NULL
),
ids AS (
  SELECT DISTINCT seller_id sid FROM base
),
pnl AS (
  SELECT CAST(g.seller_id AS STRING) seller_id,
    MAX(IF(DATE(g.week_start_date) = wk.m1 AND IFNULL(g.total_marketing_spend, 0) != 0, g.net_profit_percentage, NULL)) p1,
    MAX(IF(DATE(g.week_start_date) = wk.m2 AND IFNULL(g.total_marketing_spend, 0) != 0, g.net_profit_percentage, NULL)) p2
  FROM `blitzscale-prod-project.analytics.seller_fb_pnl_weekly` g CROSS JOIN wk JOIN ids ON ids.sid = CAST(g.seller_id AS STRING)
  WHERE DATE(g.week_start_date) IN (wk.m1, wk.m2)
  GROUP BY 1
),
t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 2 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 2 DAY)
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
),
bnow AS (
  SELECT seller_id, budget FROM bud
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
bsnap AS (
  SELECT MAX(hr) h FROM bud
),
byd AS (
  SELECT seller_id, budget FROM bud, bsnap
  WHERE hr <= DATETIME_SUB(bsnap.h, INTERVAL 1 DAY) AND hr >= DATETIME_SUB(bsnap.h, INTERVAL 30 HOUR)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY hr DESC) = 1
),
hsp AS (
  SELECT CAST(h.seller_id AS STRING) seller_id, DATE(h.spend_date) d, CAST(SUBSTR(h.hourly_stats_aggregated_by_audience_time_zone, 1, 2) AS INT64) hh, h.spend
  FROM `fb_marketings.hourly_fb_marketing_spends` h JOIN ids ON ids.sid = CAST(h.seller_id AS STRING)
  WHERE h.spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY))
),
hcut AS (
  SELECT MAX(hh) c FROM hsp WHERE d = CURRENT_DATE('Asia/Kolkata')
),
ysm AS (
  SELECT seller_id, SUM(IF(d = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY) AND hh <= hcut.c, spend, 0)) sp_same
  FROM hsp, hcut
  GROUP BY 1
),
ysp AS (
  SELECT CAST(f.seller_id AS STRING) seller_id,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') = CURRENT_DATE('Asia/Kolkata'), f.spend, 0)) tsp,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY), f.spend, 0)) sp2,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp3,
    SUM(IF(DATE(f.spend_date, 'Asia/Kolkata') BETWEEN DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY) AND DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), f.spend, 0)) sp7
  FROM `fb_marketings.fb_marketing_insights` f JOIN ids ON ids.sid = CAST(f.seller_id AS STRING)
  WHERE f.breakdown_key IS NULL
    AND f.spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 8 DAY))
  GROUP BY 1
),
arr AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(IFNULL(arr_overall, 0)) arr
  FROM `analytics.seller_wise_day_wise_arr_frm_jan25` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE date = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  GROUP BY 1
),
-- th / h7 / f7 = Meta spend (hourly table) today through the last complete hour, the previous 7 full days through that same hour, and those 7 days in full; the Bucket view uses them to predict today's closing spend.
-- o1 / ot / om = orders as defined by card 19861 (distinct seller_group_id, excluding invalid, initiated and enqueued) created yesterday, today so far, and yesterday up to the same hour as today's latest spend snapshot (hs).
-- S/GMV: Meta spend (pre-tax, fb_marketing_insights) divided by order GMV (nushop.orderitems, the same definition as the Management board / question 10773) over the last 3 and 7 complete days (today excluded). Breakeven S/GMV = analytics.fb_seller_breakeven.breakeven_0_perc; the 84.75 default (no cost data) and zeros are treated as missing.
hp AS (
  SELECT CAST(h.seller_id AS STRING) seller_id,
    SUM(IF(DATE(h.spend_date) = CURRENT_DATE('Asia/Kolkata') AND CAST(SUBSTR(h.hourly_stats_aggregated_by_audience_time_zone, 1, 2) AS INT64) < hcut.c, h.spend, 0)) th,
    SUM(IF(DATE(h.spend_date) < CURRENT_DATE('Asia/Kolkata') AND CAST(SUBSTR(h.hourly_stats_aggregated_by_audience_time_zone, 1, 2) AS INT64) < hcut.c, h.spend, 0)) h7,
    SUM(IF(DATE(h.spend_date) < CURRENT_DATE('Asia/Kolkata'), h.spend, 0)) f7,
    SUM(IF(DATE(h.spend_date) = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY) AND CAST(SUBSTR(h.hourly_stats_aggregated_by_audience_time_zone, 1, 2) AS INT64) < hcut.c, h.spend, 0)) hw,
    SUM(IF(DATE(h.spend_date) = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY), h.spend, 0)) fw
  FROM `fb_marketings.hourly_fb_marketing_spends` h JOIN ids ON ids.sid = CAST(h.seller_id AS STRING) CROSS JOIN hcut
  WHERE h.spend_date >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY))
  GROUP BY 1
),
ordd AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id,
    COUNT(DISTINCT IF(DATE(oi.createdat, 'Asia/Kolkata') = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), oi.seller_group_id, NULL)) o1,
    COUNT(DISTINCT IF(DATE(oi.createdat, 'Asia/Kolkata') = CURRENT_DATE('Asia/Kolkata') AND EXTRACT(HOUR FROM DATETIME(oi.createdat, 'Asia/Kolkata')) <= hcut.c, oi.seller_group_id, NULL)) ot,
    COUNT(DISTINCT IF(DATE(oi.createdat, 'Asia/Kolkata') = DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY) AND EXTRACT(HOUR FROM DATETIME(oi.createdat, 'Asia/Kolkata')) <= hcut.c, oi.seller_group_id, NULL)) om
  FROM `nushop.orderitems` oi JOIN ids ON ids.sid = CAST(oi.seller_id AS STRING) CROSS JOIN hcut
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 2 DAY))
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
  GROUP BY 1
),
gmvd AS (
  SELECT CAST(oi.seller_id AS STRING) seller_id,
    SUM(IF(DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 3 DAY), oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount, 0)) g3,
    SUM(oi.selling_price * oi.quantity + oi.cod_charge + oi.delivery_fees - oi.total_discount) g7
  FROM `nushop.orderitems` oi JOIN ids ON ids.sid = CAST(oi.seller_id AS STRING)
  WHERE oi.createdat >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 9 DAY))
    AND DATE(oi.createdat, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 7 DAY)
    AND DATE(oi.createdat, 'Asia/Kolkata') <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
    AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
    AND oi.awb_no != 'None'
    AND oi.in_house_status != 'awb_expired'
  GROUP BY 1
),
bev AS (
  SELECT CAST(seller_id AS STRING) seller_id, IF(breakeven_0_perc > 0 AND breakeven_0_perc < 84, breakeven_0_perc, NULL) b0
  FROM `analytics.fb_seller_breakeven`
),
-- sb_y / sb_t / sb_w = hourly "hour:spend:budget" for yesterday, today and 7 days ago, LOWEST_COST_WITHOUT_CAP campaigns only, up to the cutoff (current hour - 2) on the page. Same sources and joins as the team's spend/budget query.
sbp AS (
  SELECT CURRENT_DATE('Asia/Kolkata') td, EXTRACT(HOUR FROM CURRENT_DATETIME('Asia/Kolkata')) - 2 ch
),
sb_hist AS (
  SELECT CAST(m.seller_id AS STRING) sid, DATE(m.spend_date) d, CAST(m.spend_hour AS INT64) h, COALESCE(SUM(m.normal_spend), 0) sp, COALESCE(SUM(m.normal_budget), 0) bu
  FROM `analytics.seller_fb_hourly_metrics` m JOIN ids ON ids.sid = CAST(m.seller_id AS STRING) CROSS JOIN sbp
  WHERE DATE(m.spend_date) IN (DATE_SUB(sbp.td, INTERVAL 1 DAY), DATE_SUB(sbp.td, INTERVAL 7 DAY))
  GROUP BY 1, 2, 3
),
sb_sp AS (
  SELECT CAST(seller_id AS STRING) sid, campaign_id, CAST(LEFT(hourly_stats_aggregated_by_audience_time_zone, 2) AS INT64) h, SUM(spend) sp
  FROM `fb_marketings.hourly_fb_marketing_spends` JOIN ids ON ids.sid = CAST(seller_id AS STRING) CROSS JOIN sbp
  WHERE DATE(spend_date) = sbp.td
  GROUP BY 1, 2, 3
),
sb_acc AS (
  SELECT facebook_ad_account_id FROM fb_marketings.fb_marketing_insights CROSS JOIN sbp
  WHERE DATE(spend_date) BETWEEN DATE_SUB(sbp.td, INTERVAL 30 DAY) AND sbp.td
  GROUP BY 1 HAVING SUM(spend) > 10
),
sb_b1 AS (
  SELECT CAST(seller_id AS STRING) sid, TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE) sh, campaign_id, SUM(daily_budget) / 100 budget, MIN(bid_strategy) bid
  FROM fb_marketings.fb_campaign_budgets JOIN ids ON ids.sid = CAST(seller_id AS STRING) CROSS JOIN sbp
  WHERE DATE(scheduled_hour, 'Asia/Kolkata') = sbp.td AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM sb_acc)
  GROUP BY 1, 2, 3
),
sb_b2 AS (
  SELECT CAST(seller_id AS STRING) sid, TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE) sh, campaign_id, SUM(daily_budget) / 100 budget, MIN(bid_strategy) bid
  FROM fb_marketings.fb_campaign_adsets_budget JOIN ids ON ids.sid = CAST(seller_id AS STRING) CROSS JOIN sbp
  WHERE DATE(scheduled_hour, 'Asia/Kolkata') = sbp.td AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND facebook_ad_account_id IN (SELECT facebook_ad_account_id FROM sb_acc)
  GROUP BY 1, 2, 3
),
sb_bud AS (
  SELECT b1.sid, EXTRACT(HOUR FROM b1.sh) h, b1.campaign_id, COALESCE(b1.bid, b2.bid) bid, COALESCE(SUM(b1.budget), 0) + COALESCE(SUM(b2.budget), 0) budget
  FROM sb_b1 b1 LEFT JOIN sb_b2 b2 ON b1.sid = b2.sid AND b1.sh = b2.sh AND b1.campaign_id = b2.campaign_id
  GROUP BY 1, 2, 3, 4
),
sb_today AS (
  SELECT COALESCE(s.sid, b.sid) sid, sbp.td d, COALESCE(s.h, b.h) h,
    COALESCE(SUM(IF(b.bid = 'LOWEST_COST_WITHOUT_CAP', s.sp, NULL)), 0) sp, COALESCE(SUM(IF(b.bid = 'LOWEST_COST_WITHOUT_CAP', b.budget, NULL)), 0) bu
  FROM sb_sp s FULL OUTER JOIN sb_bud b ON s.sid = b.sid AND s.campaign_id = b.campaign_id AND s.h = b.h
  CROSS JOIN sbp
  GROUP BY 1, 2, 3
),
sbq AS (
  SELECT a.sid,
    STRING_AGG(IF(a.d = DATE_SUB(sbp.td, INTERVAL 1 DAY), FORMAT('%d:%d:%d', a.h, CAST(ROUND(a.sp) AS INT64), CAST(ROUND(a.bu) AS INT64)), NULL), ';') sb_y,
    STRING_AGG(IF(a.d = sbp.td, FORMAT('%d:%d:%d', a.h, CAST(ROUND(a.sp) AS INT64), CAST(ROUND(a.bu) AS INT64)), NULL), ';') sb_t,
    STRING_AGG(IF(a.d = DATE_SUB(sbp.td, INTERVAL 7 DAY), FORMAT('%d:%d:%d', a.h, CAST(ROUND(a.sp) AS INT64), CAST(ROUND(a.bu) AS INT64)), NULL), ';') sb_w
  FROM (SELECT * FROM sb_hist UNION ALL SELECT * FROM sb_today) a CROSS JOIN sbp
  WHERE a.sp > 0 OR a.bu > 0
  GROUP BY 1
)
SELECT b.seller_id, TRIM(s.display_name) name, b.gl, b.gm, b.src,
  ROUND(p.p1, 1) p1, ROUND(p.p2, 1) p2,
  CAST(ROUND(bn.budget) AS INT64) budget,
  CAST(ROUND(IFNULL(a.arr, 0)) AS INT64) arr,
  CAST(ROUND(IFNULL(y.sp, 0)) AS INT64) ys,
  CAST(ROUND(IFNULL(y.sp2, 0)) AS INT64) ys2,
  CAST(ROUND(IFNULL(y.tsp, 0)) AS INT64) tsp,
  CAST(ROUND(IFNULL(hp.th, 0)) AS INT64) th, CAST(ROUND(IFNULL(hp.h7, 0)) AS INT64) h7, CAST(ROUND(IFNULL(hp.f7, 0)) AS INT64) f7, CAST(ROUND(IFNULL(hp.hw, 0)) AS INT64) hw, CAST(ROUND(IFNULL(hp.fw, 0)) AS INT64) fw,
  IFNULL(od.o1, 0) o1, IFNULL(od.ot, 0) ot, IFNULL(od.om, 0) om,
  CAST(ROUND(bd.budget) AS INT64) yb,
  CAST(ROUND(IFNULL(sm.sp_same, 0)) AS INT64) ysm,
  ROUND(100 * SAFE_DIVIDE(y.sp3, g.g3), 1) s3, ROUND(100 * SAFE_DIVIDE(y.sp7, g.g7), 1) s7, ROUND(bv.b0, 1) be,
  hc.c hs, FORMAT_DATETIME('%H:%M', bs.h) btime,
  sbp.ch sbh, sbq.sb_y, sbq.sb_t, sbq.sb_w,
  EXTRACT(ISOWEEK FROM wk.m1) w1, EXTRACT(ISOWEEK FROM wk.m2) w2
FROM base b
CROSS JOIN wk
CROSS JOIN hcut hc
CROSS JOIN bsnap bs
CROSS JOIN sbp
LEFT JOIN nushop.sellers s ON s._id = b.seller_id
LEFT JOIN pnl p ON p.seller_id = b.seller_id
LEFT JOIN bnow bn ON bn.seller_id = b.seller_id
LEFT JOIN byd bd ON bd.seller_id = b.seller_id
LEFT JOIN ysm sm ON sm.seller_id = b.seller_id
LEFT JOIN arr a ON a.seller_id = b.seller_id
LEFT JOIN ysp y ON y.seller_id = b.seller_id
LEFT JOIN hp ON hp.seller_id = b.seller_id
LEFT JOIN ordd od ON od.seller_id = b.seller_id
LEFT JOIN gmvd g ON g.seller_id = b.seller_id
LEFT JOIN bev bv ON bv.seller_id = b.seller_id
LEFT JOIN sbq ON sbq.sid = b.seller_id
