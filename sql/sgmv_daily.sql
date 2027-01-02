-- Daily Meta S/GMV for the TS Tracker "S/GMV trend" tab: last 30 complete days, database 23.
-- S/GMV = Meta spend (pre-tax) / Meta GMV from analytics.campaign_pnl_base_table. This matches Metabase card 20776 (Enterprise) to within about 0.1 point.
-- 'hits' = the 1k-10k set (hit_master_data team = HITS, good seller blank, plus sql/hits_extra.tsv, minus the card 19838 list); 'rev' = the card 19838 list.
-- api/refresh.js fills __EXTRA__ and __REV__. The Enterprise line is not computed here: it is read from card 20776 itself.
WITH rev AS (SELECT seller_id FROM UNNEST([__REV__]) seller_id),
hits AS (
  SELECT DISTINCT seller_id FROM (
    SELECT CAST(seller_id AS STRING) seller_id FROM `blitzscale-prod-project.csv_upload.hit_master_data` WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
    UNION ALL SELECT seller_id FROM UNNEST([__EXTRA__]) seller_id)
  WHERE seller_id NOT IN (SELECT seller_id FROM rev WHERE seller_id IS NOT NULL)
),
ids AS (SELECT 'hits' b, seller_id FROM hits UNION ALL SELECT DISTINCT 'rev', seller_id FROM rev)
SELECT CAST(DATE(p.order_date) AS STRING) d, i.b,
  COUNT(DISTINCT IF(p.fb_spend_pre_tax > 0, p.seller_id, NULL)) sellers,
  ROUND(SUM(p.fb_spend_pre_tax)) spend, ROUND(SUM(p.fb_gmv)) gmv
FROM `analytics.campaign_pnl_base_table` p JOIN ids i ON i.seller_id = CAST(p.seller_id AS STRING)
WHERE DATE(p.order_date) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 30 DAY)
  AND DATE(p.order_date) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
GROUP BY 1, 2
ORDER BY 1, 2
