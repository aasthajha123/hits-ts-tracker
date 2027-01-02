-- S/GMV trend tab: which group each seller is in, database 23. api/refresh.js fills __REV__ (card 19838 ids), __EXTRA__ (sql/hits_extra.tsv) and __HC__ (accounts under GM Anshika Satpathy).
-- new  = first HIT month Dec 2026 or later (any team).
-- core = 1k-10k: team HITS, good seller blank, hit before Dec 2026, GM not Anshika.
-- rev  = Revenue returned: the card 19838 list, GM not Anshika.
-- hc   = Hypercare: GM Anshika, from the core and Revenue returned sets.
-- ent  = Enterprise (csv_upload.enterprise_sellers); can overlap the other groups.
WITH nw AS (
  SELECT CAST(seller_id AS STRING) seller_id FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  GROUP BY 1 HAVING MIN(CONCAT(CAST(hit_year AS STRING), LPAD(CAST(hit_month AS STRING), 2, '0'))) >= '202612'
),
rev AS (SELECT DISTINCT seller_id FROM UNNEST([__REV__]) seller_id WHERE seller_id NOT IN (SELECT seller_id FROM nw WHERE seller_id IS NOT NULL)),
core AS (
  SELECT DISTINCT seller_id FROM (
    SELECT CAST(seller_id AS STRING) seller_id FROM `blitzscale-prod-project.csv_upload.hit_master_data` WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
    UNION ALL SELECT seller_id FROM UNNEST([__EXTRA__]) seller_id)
  WHERE seller_id NOT IN (SELECT seller_id FROM rev) AND seller_id NOT IN (SELECT seller_id FROM nw WHERE seller_id IS NOT NULL)
),
hc AS (SELECT DISTINCT seller_id FROM UNNEST([__HC__]) seller_id),
base AS (SELECT 'core' b, seller_id FROM core UNION ALL SELECT 'rev', seller_id FROM rev)
SELECT seller_id, 'new' b FROM nw WHERE seller_id IS NOT NULL
UNION ALL SELECT x.seller_id, IF(h.seller_id IS NULL, x.b, 'hc') FROM base x LEFT JOIN hc h USING (seller_id)
UNION ALL SELECT DISTINCT CAST(seller_id AS STRING), 'ent' FROM csv_upload.enterprise_sellers
