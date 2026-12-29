-- My view tab: weekly profitability per seller, same rules as Metabase card 12081 (run on Metabase database 6).
-- api/refresh.js fills in the SQL of card 11794 (FB PNL from dec 2025) and the quoted seller ids.
-- A week counts only when Meta spend without tax is above 3,000. Code per week: 2 = net profit above 5%, 1 = 0 to 5% (break-even), 0 = loss or no sales.
WITH pnl AS (SELECT * FROM (
__CARD__
)),
w AS (
  SELECT CAST(seller_id AS STRING) seller_id, week_year * 100 + week_number AS yw, net_profit_percentage AS np, IFNULL(total_sales, 0) AS sales
  FROM pnl
  WHERE CAST(seller_id AS STRING) IN (__IDS__) AND ABS(total_marketing_spend_without_tax) > 3000
)
SELECT seller_id, STRING_AGG(CONCAT(CAST(yw AS STRING), ':', CASE WHEN sales = 0 OR IFNULL(np, -1) < 0 THEN '0' WHEN np > 5 THEN '2' ELSE '1' END), ',' ORDER BY yw) AS wk
FROM w GROUP BY seller_id
