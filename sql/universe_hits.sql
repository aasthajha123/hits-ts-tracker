-- 1k-5k HITS seller ids of the agreed set (api/refresh.js adds sql/hits_extra.tsv and removes the card 19838 list).
SELECT DISTINCT CAST(seller_id AS STRING) seller_id
FROM `blitzscale-prod-project.csv_upload.hit_master_data`
WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
