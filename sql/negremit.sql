-- Negative remittance: HITS sellers (team = HITS, no good-seller tag) whose latest payment cycle has a pending payable amount below -10,000, i.e. the seller owes more than 10k.
-- Runs on Metabase database 23. Source: nushop.payment_cycles (the same table behind Metabase questions 7719 and 15881). neg_amount is negative; cycle_end is the IST end date of that cycle.
-- payment_mode = Seller paid (seller_paid) or Nushop paid (nushop_postpaid), from the seller's latest spend row in nushop.marketing_spends (logic of Metabase question 19154).
WITH base AS (
  SELECT DISTINCT CAST(seller_id AS STRING) seller_id
  FROM `blitzscale-prod-project.csv_upload.hit_master_data`
  WHERE UPPER(team) = 'HITS' AND good_seller IS NULL
),
lc AS (
  SELECT CAST(seller_id AS STRING) seller_id, cycle_start_date, cycle_end_date, pending_payable_amount
  FROM `nushop.payment_cycles`
  WHERE CAST(seller_id AS STRING) IN (SELECT seller_id FROM base)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY cycle_start_date DESC) = 1
),
neg AS (
  SELECT * FROM lc WHERE pending_payable_amount < -10000
),
pm AS (
  SELECT CAST(seller_id AS STRING) seller_id,
    CASE spend_type WHEN 'seller_paid' THEN 'Seller paid' WHEN 'nushop_postpaid' THEN 'Nushop paid' END AS payment_mode
  FROM `blitzscale-prod-project.nushop.marketing_spends`
  WHERE date IS NOT NULL
    AND date < TIMESTAMP(DATE_ADD(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY), 'Asia/Kolkata')
    AND spend > 0
    AND spend_type IN ('seller_paid', 'nushop_postpaid')
    AND CAST(seller_id AS STRING) IN (SELECT seller_id FROM neg)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY seller_id ORDER BY date DESC, _id DESC) = 1
),
mgr AS (
  SELECT CAST(sm.seller_id AS STRING) seller_id,
    ANY_VALUE(IF(sm.manager_type='growth_manager', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gm,
    ANY_VALUE(IF(sm.manager_type='growth_consultant', REGEXP_REPLACE(TRIM(CONCAT(u.first_name,' ',IFNULL(u.last_name,''))), r'\s+', ' '), NULL)) gl
  FROM `nushop.seller_managers` sm JOIN `nushop.users` u ON u._id = sm.manager_id
  WHERE sm.manager_type IN ('growth_manager', 'growth_consultant')
  GROUP BY 1
),
gc AS (
  SELECT CAST(seller_id AS STRING) seller_id, MAX(company) company
  FROM `nushop.gc_view_3`
  WHERE CAST(seller_id AS STRING) IN (SELECT seller_id FROM neg)
  GROUP BY 1
)
SELECT n.seller_id,
  IFNULL(NULLIF(TRIM(gc.company), ''), IFNULL(TRIM(s.display_name), n.seller_id)) name,
  IFNULL(m.gl, 'Unassigned') gl,
  IFNULL(m.gm, 'Unassigned') gm,
  CAST(ROUND(n.pending_payable_amount) AS INT64) neg_amount,
  CAST(DATE(n.cycle_end_date, 'Asia/Kolkata') AS STRING) cycle_end,
  IFNULL(pm.payment_mode, 'No recorded spend') payment_mode
FROM neg n
LEFT JOIN gc ON gc.seller_id = n.seller_id
LEFT JOIN pm ON pm.seller_id = n.seller_id
LEFT JOIN mgr m ON m.seller_id = n.seller_id
LEFT JOIN `nushop.sellers` s ON s._id = n.seller_id
ORDER BY n.pending_payable_amount
