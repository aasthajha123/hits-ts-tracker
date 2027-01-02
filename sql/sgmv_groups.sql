-- S/GMV trend tab: which group each seller is in, database 23. api/refresh.js fills __REV__ (card 19838 ids), __EXTRA__ (sql/hits_extra.tsv) and __HC__ (accounts under GM Anshika Satpathy).
-- new  = first HIT month Dec 2026 or later (any team).
-- core = 1k-10k: team HITS, good seller blank, hit before Dec 2026, GM not Anshika.
-- rev  = Revenue returned: the card 19838 list, GM not Anshika.
-- hc   = Hypercare: GM Anshika, from the core and Revenue returned sets.
-- ent  = Enterprise (csv_upload.enterprise_sellers); can overlap the other groups.
WITH nw AS (
  SELECT CAST(seller_id AS STRING) sid FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE seller_id IS NOT NULL
  GROUP BY 1 HAVING MIN(CONCAT(CAST(hit_year AS STRING), LPAD(CAST(hit_month AS STRING), 2, '0'))) >= '202612'
),
rev AS (SELECT DISTINCT id AS sid FROM UNNEST([__REV__]) id LEFT JOIN nw ON nw.sid = id WHERE nw.sid IS NULL),
core0 AS (
  SELECT CAST(seller_id AS STRING) sid FROM `blitzscale-prod-project.csv_upload.hit_master_data` WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
  UNION ALL SELECT id FROM UNNEST([__EXTRA__]) id
),
core AS (SELECT DISTINCT c.sid FROM core0 c LEFT JOIN nw ON nw.sid = c.sid LEFT JOIN rev ON rev.sid = c.sid WHERE nw.sid IS NULL AND rev.sid IS NULL AND c.sid IS NOT NULL),
hc AS (SELECT DISTINCT id AS sid FROM UNNEST([__HC__]) id),
base AS (SELECT 'core' b, sid FROM core UNION ALL SELECT 'rev', sid FROM rev)
SELECT sid AS seller_id, 'new' b FROM nw
UNION ALL SELECT x.sid, IF(h.sid IS NULL, x.b, 'hc') FROM base x LEFT JOIN hc h ON h.sid = x.sid
UNION ALL SELECT DISTINCT CAST(seller_id AS STRING), 'ent' FROM csv_upload.enterprise_sellers
