-- V002 reconciliation — Oracle side (story: Load regions and customers).
--
-- Paired with sql/validation/V002_regions_customers_pg.sql. Both files return the same
-- (check_name, value) rows, both columns text. Pass = every row identical as text, zero tolerance
-- (MVS query_parity, rowset mode, in validation/V002_load_regions_customers.mvs.yaml).
--
-- Table names are UNQUALIFIED: they resolve to the connecting user's schema (APP).
-- No AS OF SCN literal is hardcoded: the harness re-seeds APP from data/03_seed.sql on every run,
-- so any fixed SCN would be stale. Run it AS OF the extract SCN by hand by adding
-- `AS OF SCN <scn>` after each table name (the SCN of the committed V002 data block is in the
-- header of sql/migrations/V002__load_regions_customers.sql). The seeded data is static, so a
-- live read gives the same result.
-- Use a UTF-8 client (NLS_LANG=AMERICAN_AMERICA.AL32UTF8, or python-oracledb which is always
-- UTF-8) on the AL32UTF8 database, or the hex checks can differ while the data is correct.
-- No trailing ';' (Oracle rejects it when the statement is sent through a driver).
--
-- Canonical row string: DDL column order, '|'-delimited, NULL -> \N (Oracle's || treats NULL as
-- '', so every nullable operand is wrapped in NVL), NUMBER(12,2) at scale 2, DATE as
-- YYYY-MM-DD HH24:MI:SS, text as AL32UTF8 bytes, MD5 as lower-case hex.
SELECT check_name, value
FROM (
          SELECT CAST('regions_count' AS VARCHAR2(64)) AS check_name,
                 CAST(TO_CHAR(COUNT(*)) AS VARCHAR2(4000)) AS value FROM regions
UNION ALL SELECT 'customers_count', TO_CHAR(COUNT(*)) FROM customers
UNION ALL SELECT 'regions_pk_set',
                 LISTAGG(TO_CHAR(region_id), ',') WITHIN GROUP (ORDER BY region_id) FROM regions
UNION ALL SELECT 'customers_pk_set',
                 LISTAGG(TO_CHAR(customer_id), ',') WITHIN GROUP (ORDER BY customer_id) FROM customers
UNION ALL SELECT 'sum_credit_limit',
                 TO_CHAR(SUM(credit_limit), 'FM999999999990.00') FROM customers
UNION ALL SELECT 'email_102_is_null',
                 CASE WHEN COUNT(*) = 1 AND COUNT(email) = 0 THEN 'true' ELSE 'false' END
            FROM customers WHERE customer_id = 102
UNION ALL SELECT 'email_103_is_null',
                 CASE WHEN COUNT(*) = 1 AND COUNT(email) = 0 THEN 'true' ELSE 'false' END
            FROM customers WHERE customer_id = 103
UNION ALL SELECT 'region_3_name_hex',
                 LOWER(RAWTOHEX(UTL_RAW.CAST_TO_RAW(region_name))) FROM regions WHERE region_id = 3
UNION ALL SELECT 'customer_103_name_hex',
                 LOWER(RAWTOHEX(UTL_RAW.CAST_TO_RAW(full_name))) FROM customers WHERE customer_id = 103
UNION ALL SELECT 'created_at_' || TO_CHAR(customer_id),
                 TO_CHAR(created_at, 'YYYY-MM-DD HH24:MI:SS') FROM customers
UNION ALL SELECT 'row_md5_regions_' || TO_CHAR(region_id),
                 LOWER(STANDARD_HASH(TO_CHAR(region_id)
                     || '|' || NVL(region_name, '\N'), 'MD5'))
            FROM regions
UNION ALL SELECT 'row_md5_customers_' || TO_CHAR(customer_id),
                 LOWER(STANDARD_HASH(TO_CHAR(customer_id)
                     || '|' || NVL(TO_CHAR(region_id), '\N')
                     || '|' || NVL(full_name, '\N')
                     || '|' || NVL(email, '\N')
                     || '|' || NVL(TO_CHAR(credit_limit, 'FM9999999999990.00'), '\N')
                     || '|' || NVL(TO_CHAR(created_at, 'YYYY-MM-DD HH24:MI:SS'), '\N'), 'MD5'))
            FROM customers
) checks
ORDER BY check_name
