-- Daily Meta S/GMV for the TS Tracker "S/GMV trend" tab: last 30 complete days, database 23.
-- S/GMV = Meta spend (pre-tax) / Meta GMV from analytics.campaign_pnl_base_table. This matches Metabase card 20776 (Enterprise) to within about 0.1 point.
-- The seller groups come from sql/sgmv_groups.sql; api/refresh.js fills __PAIRS__ with (seller_id, group). The Enterprise line is not computed here: it is read from card 20776 itself.
WITH ids AS (SELECT b, seller_id FROM UNNEST([__PAIRS__])),
-- Impressions and clicks: Meta's daily table. Only the rows with no breakdown_key are totals; the other keys repeat the same spend.
ad AS (
  SELECT DATE(f.spend_date, 'Asia/Kolkata') d, i.b, SUM(f.spend) ad_spend, SUM(f.impressions) impressions, SUM(f.clicks) clicks
  FROM `fb_marketings.fb_marketing_insights` f JOIN ids i ON i.seller_id = CAST(f.seller_id AS STRING)
  WHERE f.breakdown_key IS NULL
    AND DATE(f.spend_date, 'Asia/Kolkata') >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 30 DAY)
    AND DATE(f.spend_date, 'Asia/Kolkata') <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
  GROUP BY 1, 2
),
pnl AS (
SELECT DATE(p.order_date) d, i.b,
  COUNT(DISTINCT IF(p.fb_spend_pre_tax > 0, p.seller_id, NULL)) sellers,
  ROUND(SUM(p.fb_spend_pre_tax)) spend, ROUND(SUM(p.fb_gmv)) gmv, SUM(IF(p.utm_source_final = 'facebook', p.source_orders, 0)) orders  -- Meta orders only
FROM `analytics.campaign_pnl_base_table` p JOIN ids i ON i.seller_id = CAST(p.seller_id AS STRING)
WHERE DATE(p.order_date) >= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 30 DAY)
  AND DATE(p.order_date) <= DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)
GROUP BY 1, 2
)
SELECT CAST(p.d AS STRING) d, p.b, p.sellers, p.spend, p.gmv, p.orders, a.impressions, a.clicks, ROUND(a.ad_spend) ad_spend
FROM pnl p LEFT JOIN ad a USING (d, b)
ORDER BY 1, 2
