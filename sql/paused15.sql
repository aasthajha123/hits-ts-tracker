-- Moved-from-Revenue accounts that have not spent for 15 or more days. The refresh puts them under GM Anshika Satpathy (hypercare), keeping their GL, until they spend again.
-- Paused days = days from the last day with spend above Rs 1 (all channels, day-wise ARR table) to yesterday. Accounts that never spent are left out.
-- The refresh fills in the Moved from Revenue seller ids at the placeholder in the IN list below.
SELECT CAST(d.seller_id AS STRING) seller_id
FROM `analytics.seller_wise_day_wise_arr_frm_jan25` d
WHERE CAST(d.seller_id AS STRING) IN (__IDS__)
GROUP BY 1
HAVING DATE_DIFF(DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), MAX(IF(IFNULL(d.spend_overall, 0) > 1, d.date, NULL)), DAY) >= 15
