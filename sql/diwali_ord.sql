-- Diwali Pause recovery, Orders section: number of orders per seller on one IST day (same order filter as the Scaling Opportunity tab). __DAY__ and __IDS__ are filled in by api/refresh.js.
WITH d AS (SELECT __DAY__ AS day)
SELECT CAST(oi.seller_id AS STRING) seller_id, COUNT(DISTINCT oi.order_id) ord
FROM `nushop.orderitems` oi, d
WHERE oi.createdat >= TIMESTAMP(DATE_SUB(d.day, INTERVAL 2 DAY))
  AND oi.createdat < TIMESTAMP(DATE_ADD(d.day, INTERVAL 2 DAY))
  AND DATE(oi.createdat, 'Asia/Kolkata') = d.day
  AND CAST(oi.seller_id AS STRING) IN (__IDS__)
  AND oi.seller_last_status NOT IN ('initiated', 'enqueued', 'invalid')
  AND oi.awb_no != 'None'
  AND oi.in_house_status != 'awb_expired'
GROUP BY 1
