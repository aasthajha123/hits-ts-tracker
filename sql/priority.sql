-- Priority sellers: >= 28,000 pre-tax spend and profit > -5% in W-1 (previous Monday-Sunday week),
-- with W-2 profit and the TS logged on each day of the current week. priority = no TS yet this week.
WITH wk AS (SELECT DATE_TRUNC(CURRENT_DATE('Asia/Kolkata'), ISOWEEK) ws),
base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
w1 AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    SUM(IF(year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 7 DAY)), marketing_spend, 0)) w1_spend,
    SAFE_DIVIDE(SUM(IF(year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 7 DAY)), profit_loss_abs2, 0)),
                SUM(IF(year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 7 DAY)), nmv, 0)))*100 w1_profit,
    SAFE_DIVIDE(SUM(IF(year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 14 DAY)), profit_loss_abs2, 0)),
                SUM(IF(year_week = FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 14 DAY)), nmv, 0)))*100 w2_profit
  FROM `nushop.gc_view_3`
  WHERE year_week IN (FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 7 DAY)), FORMAT_DATE('%G%V', DATE_SUB((SELECT ws FROM wk), INTERVAL 14 DAY)))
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
tsd AS (
  SELECT seller_id, d, IF(LOGICAL_OR(typ = 'Manual' AND nw) OR (LOGICAL_OR(typ = 'Manual') AND NOT LOGICAL_OR(typ = 'Auto')), 'Manual', 'Auto') typ
  FROM tev GROUP BY 1, 2
),
dd AS (
  SELECT seller_id,
    MAX(IF(d=(SELECT ws FROM wk), typ, NULL)) mon,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 1 DAY), typ, NULL)) tue,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 2 DAY), typ, NULL)) wed,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 3 DAY), typ, NULL)) thu,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 4 DAY), typ, NULL)) fri,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 5 DAY), typ, NULL)) sat,
    MAX(IF(d=DATE_ADD((SELECT ws FROM wk), INTERVAL 6 DAY), typ, NULL)) sun
  FROM tsd GROUP BY 1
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
  CAST(ROUND(w1.w1_spend) AS INT64) w1_spend, ROUND(w1.w1_profit,1) w1_profit, ROUND(w1.w2_profit,1) w2_profit,
  IFNULL(dd.mon,'') mon, IFNULL(dd.tue,'') tue, IFNULL(dd.wed,'') wed, IFNULL(dd.thu,'') thu, IFNULL(dd.fri,'') fri, IFNULL(dd.sat,'') sat, IFNULL(dd.sun,'') sun,
  (dd.seller_id IS NULL) priority
FROM base b JOIN w1 ON w1.seller_id=b.seller_id AND w1.w1_spend >= 28000 AND w1.w1_profit > -5
LEFT JOIN dd ON dd.seller_id=b.seller_id
LEFT JOIN nushop.sellers s ON s._id=b.seller_id
LEFT JOIN mgr m ON m.seller_id=b.seller_id
ORDER BY (dd.seller_id IS NULL) DESC, w1.w1_spend DESC
