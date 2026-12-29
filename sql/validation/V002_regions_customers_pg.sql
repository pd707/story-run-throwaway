-- V002 reconciliation — PostgreSQL side (story: Load regions and customers).
--
-- Paired with sql/validation/oracle/V002_regions_customers_ora.sql. Both files return the same
-- (check_name, value) rows, both columns text. Pass = every row identical as text, zero tolerance
-- (MVS query_parity, rowset mode, in validation/V002_load_regions_customers.mvs.yaml).
--
-- Table names are UNQUALIFIED on purpose: they resolve through search_path, so the same file runs
-- against the harness scratch schema (${BUILD_DATASET}) or against orders_app
-- (SET search_path = orders_app) after a real `psql -v ON_ERROR_STOP=1 -f` load.
--
-- Canonical row string (TRD "Historical Data Transfer & Reconciliation"): DDL column order,
-- '|'-delimited, NULL -> \N, numbers at declared scale, timestamp(0) as YYYY-MM-DD HH24:MI:SS,
-- text as UTF-8 bytes, md5 as lower-case hex.
--
-- Expected values: regions_count 3, customers_count 4, regions_pk_set 1,2,3,
-- customers_pk_set 101,102,103,104, sum_credit_limit 10000001250.49, email_102/103_is_null true,
-- region_3_name_hex 53c3a36f205061756c6f, customer_103_name_hex 5465737420437573746f6d657220c387.
SELECT check_name, value
FROM (
          SELECT 'regions_count'::text AS check_name, count(*)::text AS value FROM regions
UNION ALL SELECT 'customers_count', count(*)::text FROM customers
UNION ALL SELECT 'regions_pk_set',
                 string_agg(region_id::text, ',' ORDER BY region_id) FROM regions
UNION ALL SELECT 'customers_pk_set',
                 string_agg(customer_id::text, ',' ORDER BY customer_id) FROM customers
UNION ALL SELECT 'sum_credit_limit',
                 to_char(sum(credit_limit), 'FM999999999990.00') FROM customers
UNION ALL SELECT 'email_102_is_null',
                 CASE WHEN count(*) = 1 AND bool_and(email IS NULL) THEN 'true' ELSE 'false' END
            FROM customers WHERE customer_id = 102
UNION ALL SELECT 'email_103_is_null',
                 CASE WHEN count(*) = 1 AND bool_and(email IS NULL) THEN 'true' ELSE 'false' END
            FROM customers WHERE customer_id = 103
UNION ALL SELECT 'region_3_name_hex',
                 encode(convert_to(region_name, 'UTF8'), 'hex') FROM regions WHERE region_id = 3
UNION ALL SELECT 'customer_103_name_hex',
                 encode(convert_to(full_name, 'UTF8'), 'hex') FROM customers WHERE customer_id = 103
UNION ALL SELECT 'created_at_' || customer_id::text,
                 to_char(created_at, 'YYYY-MM-DD HH24:MI:SS') FROM customers
UNION ALL SELECT 'row_md5_regions_' || region_id::text,
                 md5(region_id::text
                     || '|' || coalesce(region_name, '\N'))
            FROM regions
UNION ALL SELECT 'row_md5_customers_' || customer_id::text,
                 md5(customer_id::text
                     || '|' || coalesce(region_id::text, '\N')
                     || '|' || coalesce(full_name, '\N')
                     || '|' || coalesce(email, '\N')
                     || '|' || coalesce(to_char(credit_limit, 'FM9999999999990.00'), '\N')
                     || '|' || coalesce(to_char(created_at, 'YYYY-MM-DD HH24:MI:SS'), '\N'))
            FROM customers
) checks
ORDER BY check_name COLLATE "C"
