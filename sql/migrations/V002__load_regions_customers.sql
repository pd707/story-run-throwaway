-- V002__load_regions_customers.sql
-- Story: Load regions and customers (15d89440-f274-4cb5-b8fe-6a5c29742967)
--
-- Loads the Oracle snapshot of REGIONS and CUSTOMERS into the V001 tables
-- orders_app.regions and orders_app.customers. No DDL change; no staging layer.
-- Rows go COPY -> session temp tables (ON COMMIT DROP) -> upsert, in ONE
-- transaction, so the file is safe to run more than once (re-run = 0 row changes).
--
-- Source snapshot
--   Oracle 19c+ FREEPDB1, schema APP, NLS_CHARACTERSET AL32UTF8,
--   seeded from story-run-throwaway/schema/01_tables.sql + data/03_seed.sql.
--   SCN: 2292773  (captured with SELECT TIMESTAMP_TO_SCN(SYSTIMESTAMP) FROM dual;
--                v$database is not granted to APP)
--   Session: NLS_SORT=BINARY, NLS_COMP=BINARY, UTF-8 client (python-oracledb thin).
--
-- Extract queries (regenerate the data blocks with these, same SCN):
--   SELECT TO_CHAR(region_id), region_name
--     FROM regions AS OF SCN :scn ORDER BY region_id;
--   SELECT TO_CHAR(customer_id), TO_CHAR(region_id), full_name, email,
--          TO_CHAR(credit_limit,'FM9999999999990.00'),
--          TO_CHAR(created_at,'YYYY-MM-DD HH24:MI:SS')
--     FROM customers AS OF SCN :scn ORDER BY customer_id;
--
-- Data block rules: COPY text format, tab-separated; NULL -> \N (customer 102
-- NULL and customer 103 '' which Oracle stores as NULL); tab/newline/backslash
-- escaped (none occur); decimals at declared scale 2; created_at wall-clock
-- text without time zone. File is UTF-8 (São Paulo, Test Customer Ç literal).
--
-- Run (after V001):
--   psql -v ON_ERROR_STOP=1 -f sql/migrations/V002__load_regions_customers.sql
-- or, where psql is not installed, the psql-compatible runner:
--   python tools/run_sql_file.py sql/migrations/V002__load_regions_customers.sql
-- COPY ... FROM STDIN needs psql or that runner; a plain driver execute() won't work.
-- Under psql --single-transaction the BEGIN below only raises a warning.

SET client_encoding = 'UTF8';
BEGIN;

CREATE TEMP TABLE tmp_regions (LIKE orders_app.regions) ON COMMIT DROP;
CREATE TEMP TABLE tmp_customers (LIKE orders_app.customers) ON COMMIT DROP;

COPY tmp_regions (region_id, region_name) FROM STDIN;
1	North
2	South
3	São Paulo
\.

COPY tmp_customers (customer_id, region_id, full_name, email, credit_limit, created_at) FROM STDIN;
101	1	Test Customer A	a@example.com	1000.00	2024-01-31 23:59:59
102	2	Test Customer B	\N	250.50	2024-02-29 00:00:00
103	3	Test Customer Ç	\N	0.00	2025-06-15 12:30:00
104	1	Test Customer D	d@example.com	9999999999.99	1999-12-31 08:00:00
\.

-- Parents first: fk_customers_region exists since V001.
INSERT INTO orders_app.regions (region_id, region_name)
SELECT region_id, region_name FROM tmp_regions
ON CONFLICT ON CONSTRAINT pk_regions DO UPDATE
   SET region_name = EXCLUDED.region_name
 WHERE regions.region_name IS DISTINCT FROM EXCLUDED.region_name;

INSERT INTO orders_app.customers (customer_id, region_id, full_name, email, credit_limit, created_at)
SELECT customer_id, region_id, full_name, email, credit_limit, created_at FROM tmp_customers
ON CONFLICT ON CONSTRAINT pk_customers DO UPDATE
   SET region_id    = EXCLUDED.region_id,
       full_name    = EXCLUDED.full_name,
       email        = EXCLUDED.email,
       credit_limit = EXCLUDED.credit_limit,
       created_at   = EXCLUDED.created_at
 WHERE (customers.region_id, customers.full_name, customers.email, customers.credit_limit, customers.created_at)
       IS DISTINCT FROM
       (EXCLUDED.region_id, EXCLUDED.full_name, EXCLUDED.email, EXCLUDED.credit_limit, EXCLUDED.created_at);

COMMIT;
