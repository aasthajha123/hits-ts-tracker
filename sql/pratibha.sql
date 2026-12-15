-- HITS accounts (team = HITS, no good-seller tag) whose growth manager is Maloo Pratibha. They belong to the Moved from Revenue dashboards, so the refresh adds them to that list and leaves them out of 1k-5k.
WITH base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl
  FROM nushop.seller_managers sm JOIN nushop.users u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager','growth_consultant')
    AND CAST(sm.seller_id AS STRING) IN (SELECT seller_id FROM base)
  GROUP BY 1
)
SELECT m.seller_id, TRIM(s.display_name) name, IFNULL(m.gl, 'Unassigned') gl, 'Maloo Pratibha' gm
FROM mgr m
LEFT JOIN nushop.sellers s ON s._id = m.seller_id
WHERE LOWER(m.gm) = 'maloo pratibha'
ORDER BY gl, name
