-- Days since each dashboard account last spent: the 1k-5k HITS accounts and the accounts moved from Revenue. Feeds the Core view section of the Standup tab.
-- Last spend = the last day with spend above Rs 1 in the day-wise ARR table; days paused = from that day to yesterday. An account that never spent has no date.
-- arr15 and arr21 = average daily ARR over the last 15 and 21 days up to yesterday (a day without a row counts as 0).
WITH hits AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
ids AS (
  SELECT seller_id FROM hits
  UNION DISTINCT
  SELECT id FROM UNNEST([__IDS__]) id
)
SELECT ids.seller_id,
  CAST(MAX(IF(IFNULL(d.spend_overall, 0) > 1, d.date, NULL)) AS STRING) last_spend,
  DATE_DIFF(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), MAX(IF(IFNULL(d.spend_overall, 0) > 1, d.date, NULL)), DAY) paused_days,
  ROUND(SUM(IF(d.date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 15 DAY) AND d.date <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), IFNULL(d.arr_overall, 0), 0)) / 15) arr15,
  ROUND(SUM(IF(d.date >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 21 DAY) AND d.date <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), IFNULL(d.arr_overall, 0), 0)) / 21) arr21
FROM ids
LEFT JOIN `analytics.seller_wise_day_wise_arr_frm_jan25` d ON CAST(d.seller_id AS STRING) = ids.seller_id
GROUP BY 1
