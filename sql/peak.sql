-- Peak spend: the highest single-day Meta spend (pre-tax, IST, full days only) ever reached by each Moved from Revenue seller, and the day it happened. The seller id list in the query below is filled in by api/refresh.js from sql/revenue_sellers.tsv. Used by the Peak accounts tab.
WITH ids AS (
  SELECT sid FROM UNNEST([__IDS__]) sid
),
dd AS (
  SELECT CAST(f.seller_id AS STRING) seller_id, DATE(f.spend_date, 'Asia/Kolkata') d, SUM(f.spend) sp
  FROM `fb_marketings.fb_marketing_insights` f JOIN ids ON ids.sid = CAST(f.seller_id AS STRING)
  WHERE f.breakdown_key IS NULL
    AND DATE(f.spend_date, 'Asia/Kolkata') < CURRENT_DATE('Asia/Kolkata')
  GROUP BY 1, 2
)
SELECT seller_id,
  CAST(ROUND(MAX(sp)) AS INT64) pk,
  CAST(ARRAY_AGG(d ORDER BY sp DESC LIMIT 1)[OFFSET(0)] AS STRING) pd
FROM dd
GROUP BY 1
