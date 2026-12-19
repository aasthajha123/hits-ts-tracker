-- Eligible HITs sellers (7-day spend >= 3,500 pre-tax) with this week's TS status.
-- Week = Monday to Sunday (IST). Auto TS = logged by user 64d156455a26610014b266a9 (Hitesh Agarwal), or an action of the new troubleshoot tool (unified_ts_actions) closed by the system; a new-tool action closed with a person's note counts as Manual TS.
WITH wk AS (SELECT DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK) ws),
base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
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
sp AS (
  SELECT CAST(seller_id AS STRING) seller_id, SUM(spend) mg7
  FROM total_spend WHERE spend_date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 6 DAY) GROUP BY 1
),
-- A manual TS (note starting 'done - ') in the new troubleshoot tool always counts as Manual, even when the old tool also logged an Auto TS for that seller.
-- W-1 (previous Monday-Sunday week) spend, profit and S/GMV from gc_view_3, used for the TS day rule (Mon = top 10% of each GL's accounts by S/GMV, Tue/Wed = profitable accounts with potentials first, Thu/Fri = the rest).
w1 AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    SUM(marketing_spend) w1_spend,
    SAFE_DIVIDE(SUM(profit_loss_abs2), SUM(nmv)) * 100 w1_pnl,
    SAFE_DIVIDE(SUM(marketing_spend), SUM(gmv)) * 100 w1_sgmv
  FROM `nushop.gc_view_3`
  WHERE year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 7 DAY))
  GROUP BY 1
),
wf AS (
  SELECT short_id, system_user_id FROM `nushop.troubleshoot_workflow_report`
  WHERE DATE(created_at,'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 90 DAY)
),
tc AS (
  -- Task log (logic of Metabase card 18405 "Auto TS Raw Data", dashboard 1345): who completed each TS task. No actor and named System = system, anyone else = a person.
  SELECT task_id, IF(actor_id IS NULL AND actor_name = 'System', 'system', 'person') who
  FROM `blitzscale-prod-project.nushop.task_timeline`
  WHERE created_at >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 21 DAY))
    AND action_type = 'status_updated' AND attribute = 'status' AND new_value = 'completed'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY task_id ORDER BY created_at DESC, id DESC) = 1
),
tpar AS (
  SELECT id pid FROM `blitzscale-prod-project.nushop.workboard_tasks`
  WHERE created_at >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 60 DAY))
    AND parent_task_id IS NULL AND description LIKE '%unified-ts-reports/hits1-5k/%'
),
tev AS (
  SELECT CAST(c.seller_id AS STRING) seller_id, DATE(c.createdat,'Asia/Kolkata') d,
    IF(t.short_id IS NOT NULL AND IFNULL(t.system_user_id,'') != '64d156455a26610014b266a9', 'Manual', 'Auto') typ, FALSE nw
  FROM `blitzscale-prod-project.nushop.troubleshoots_actions_completions` c
  LEFT JOIN wf t ON c.troubleshoot_workflow_short_id = t.short_id
  WHERE DATE(c.createdat,'Asia/Kolkata') >= (SELECT ws FROM wk)
  UNION ALL
  -- New troubleshoot tool (unified TS): an executed action counts as a TS done on the day it was executed. Closed with a person's note ("done - ...") = Manual TS; closed by the system (plain "done" or "Completed by system") = Auto TS.
  SELECT CAST(a.seller_id AS STRING), DATE(a.executed_at,'Asia/Kolkata'),
    IF(LOWER(IFNULL(a.status_reason,'')) LIKE 'done - %', 'Manual', 'Auto'), TRUE
  FROM `blitzscale-prod-project.nushop.unified_ts_actions` a
  WHERE a.createdAt >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 14 DAY))
    AND a.source = 'troubleshoot' AND a.status = 'executed' AND a.executed_at IS NOT NULL
    AND DATE(a.executed_at,'Asia/Kolkata') >= (SELECT ws FROM wk)
  UNION ALL
  -- Task log: a TS task completed this week (self-assigned TS tasks and the tasks of the HITS 1-5k auto TS report). Completed by a person = Manual TS, by the system = Auto TS. Google tasks are left out.
  SELECT CAST(t.seller_id AS STRING), DATE(t.completed_at,'Asia/Kolkata'), IF(tc.who = 'person', 'Manual', 'Auto'), TRUE
  FROM `blitzscale-prod-project.nushop.workboard_tasks` t
  LEFT JOIN tc ON tc.task_id = t.id
  LEFT JOIN tpar ON tpar.pid = REGEXP_REPLACE(t.parent_task_id, r'\.0+$', '')
  WHERE t.created_at >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 60 DAY))
    AND t.status = 'completed' AND t.completed_at IS NOT NULL
    AND DATE(t.completed_at,'Asia/Kolkata') >= (SELECT ws FROM wk)
    AND (t.source = 'troubleshoot_action' OR t.description LIKE '%unified-ts-reports/hits1-5k/%' OR tpar.pid IS NOT NULL)
    AND LOWER(IFNULL(t.title,'')) NOT LIKE '%google%'
  UNION ALL
  -- TS workflow reports (Metabase card 11318 "ts done by GMs"): a TS report filed this week. Filed by the system user = Auto TS, by anyone else = Manual TS.
  SELECT TRIM(r.seller_id), DATE(r.created_at,'Asia/Kolkata'), IF(IFNULL(r.system_user_id,'') = '64d156455a26610014b266a9', 'Auto', 'Manual'), TRUE
  FROM `nushop.troubleshoot_workflow_report` r
  WHERE r.created_at >= TIMESTAMP(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 10 DAY))
    AND DATE(r.created_at,'Asia/Kolkata') >= (SELECT ws FROM wk)
    AND r.seller_id IS NOT NULL AND TRIM(r.seller_id) != ''
),
ts AS (
  SELECT seller_id, LOGICAL_OR(typ = 'Manual') has_manual, LOGICAL_OR(typ = 'Auto') has_auto, LOGICAL_OR(typ = 'Manual' AND nw) has_new_manual, CAST(MAX(d) AS STRING) last_ts
  FROM tev GROUP BY 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gc
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager','growth_consultant')
  GROUP BY 1
)
SELECT b.seller_id, TRIM(s.display_name) display_name, IFNULL(m.gm,'Unassigned') gm, IFNULL(m.gc,'Unassigned') gc,
  CAST(ROUND(sp.mg7) AS INT64) spend_7d,
  CASE WHEN ts.seller_id IS NULL THEN 'Pending' WHEN ts.has_new_manual OR (ts.has_manual AND NOT ts.has_auto) THEN 'Manual' ELSE 'Auto' END status,
  IFNULL(ts.last_ts,'') ts_date,
  CAST(ROUND(w.w1_spend) AS INT64) w1_spend, ROUND(w.w1_pnl, 1) w1_pnl, ROUND(w.w1_sgmv, 1) w1_sgmv
FROM base b JOIN sp ON sp.seller_id=b.seller_id AND sp.mg7 >= 3500
LEFT JOIN ts ON ts.seller_id=b.seller_id
LEFT JOIN w1 w ON w.seller_id=b.seller_id
LEFT JOIN nushop.sellers s ON s._id=b.seller_id
LEFT JOIN mgr m ON m.seller_id=b.seller_id
ORDER BY sp.mg7 DESC
