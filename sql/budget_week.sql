-- Budget tab: daily budget and Meta spend, Monday of last week to today, for the Bucket view sellers, by bucket and GM.
-- Only accounts that spent that day (any campaign) count towards the budget.
-- budget = each account's latest budget snapshot up to 19:00 IST that day (same campaigns as Bucket view: lowest-cost, no cap). Today uses the latest snapshot so far.
-- nocap = spend of those campaigns (comparable with budget); spend = spend of all campaigns. maxh = latest hour with spend.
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
t1 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_budgets` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP(DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 7 DAY), 'Asia/Kolkata')
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
t2 AS (
  SELECT CAST(seller_id AS STRING) seller_id, DATETIME(TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) hr, CAST(campaign_id AS STRING) campaign_id, SUM(daily_budget) / 100 budget
  FROM `fb_marketings.fb_campaign_adsets_budget` JOIN ids ON ids.sid = CAST(seller_id AS STRING)
  WHERE scheduled_hour >= TIMESTAMP(DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 7 DAY), 'Asia/Kolkata')
    AND EXTRACT(MINUTE FROM TIMESTAMP_ADD(scheduled_hour, INTERVAL 330 MINUTE)) = 0
    AND (bid_strategy = 'LOWEST_COST_WITHOUT_CAP' OR bid_strategy IS NULL)
  GROUP BY 1, 2, 3
),
bud AS (
  SELECT t1.seller_id, t1.hr, COALESCE(SUM(t1.budget), 0) + COALESCE(SUM(t2.budget), 0) budget
  FROM t1 LEFT JOIN t2 ON t1.seller_id = t2.seller_id AND t1.hr = t2.hr AND t1.campaign_id = t2.campaign_id
  GROUP BY 1, 2
)
,
cal AS (
  SELECT dd d, CURRENT_DATE('Asia/Kolkata') td,
    DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 7 DAY) ws
  FROM UNNEST(GENERATE_DATE_ARRAY(DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 7 DAY), CURRENT_DATE('Asia/Kolkata'))) dd
),
bk AS (
  SELECT seller_id, ANY_VALUE(IF(gm = 'Anshika Satpathy', 'hc', IF(src = 'revenue', 'revenue', 'standup'))) bucket,
    ANY_VALUE(IFNULL(NULLIF(TRIM(gl), ''), 'Unassigned')) gl,
    ANY_VALUE(IF(src = 'standup' AND LOWER(gl) = 'harsh pratapsingh', 'Vatsal Sharma', IFNULL(NULLIF(TRIM(REGEXP_REPLACE(gm, r'\s+', ' ')), ''), 'Unassigned'))) gm
  FROM base GROUP BY 1
),
pick AS (
  SELECT c.d, b.seller_id, b.budget FROM bud b CROSS JOIN cal c
  WHERE b.hr <= DATETIME(c.d, TIME '19:00:00') AND b.hr >= DATETIME(c.d, IF(c.d = c.td, TIME '00:00:00', TIME '13:00:00'))
  QUALIFY ROW_NUMBER() OVER (PARTITION BY c.d, b.seller_id ORDER BY b.hr DESC) = 1
),
nc AS (SELECT DISTINCT campaign_id FROM t1),
sp AS (
  SELECT CAST(h.seller_id AS STRING) seller_id, DATE(h.spend_date) d, CAST(SUBSTR(h.hourly_stats_aggregated_by_audience_time_zone, 1, 2) AS INT64) hh, h.spend, nc.campaign_id IS NOT NULL nocap
  FROM `fb_marketings.hourly_fb_marketing_spends` h JOIN ids ON ids.sid = CAST(h.seller_id AS STRING)
  LEFT JOIN nc ON nc.campaign_id = CAST(h.campaign_id AS STRING)
  WHERE h.spend_date >= TIMESTAMP(DATE_SUB(DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK), INTERVAL 8 DAY))
),
sd AS (
  SELECT sp.seller_id, sp.d, SUM(sp.spend) spend, SUM(IF(sp.nocap, sp.spend, 0)) nocap, MAX(IF(sp.spend > 0, sp.hh, 0)) maxh
  FROM sp JOIN cal c ON c.d = sp.d GROUP BY 1, 2
),
nm AS (
  SELECT CAST(s._id AS STRING) seller_id, ANY_VALUE(TRIM(s.display_name)) name
  FROM nushop.sellers s JOIN ids ON ids.sid = CAST(s._id AS STRING) GROUP BY 1
)
-- One row per seller. days = "date:budget:spend:nocap:maxh;...". Budget is given only for days the account spent.
-- The refresh adds these up by bucket and GM for the totals.
SELECT bk.seller_id, ANY_VALUE(nm.name) name, ANY_VALUE(bk.bucket) bucket, ANY_VALUE(bk.gm) gm, ANY_VALUE(bk.gl) gl,
  STRING_AGG(CONCAT(CAST(sd.d AS STRING), ':', IF(sd.spend > 0, IFNULL(CAST(CAST(ROUND(pick.budget) AS INT64) AS STRING), ''), ''), ':',
    CAST(CAST(ROUND(sd.spend) AS INT64) AS STRING), ':', CAST(CAST(ROUND(sd.nocap) AS INT64) AS STRING), ':', CAST(IFNULL(sd.maxh, 0) AS STRING)), ';' ORDER BY sd.d) days
FROM sd
JOIN bk ON bk.seller_id = sd.seller_id
LEFT JOIN pick ON pick.seller_id = sd.seller_id AND pick.d = sd.d
LEFT JOIN nm ON nm.seller_id = sd.seller_id
GROUP BY bk.seller_id
