# Implementation Approach

### Decision
Add **one migration file, `sql/migrations/V002__load_regions_customers.sql`**, using the repo's existing `V00n__` naming. It loads the snapshot of REGIONS and CUSTOMERS. It loads into **session temp tables first, then upserts**, so it is safe to run more than once.

### Script shape (one transaction)
1. `SET client_encoding = 'UTF8';` then `BEGIN;` written in the file, so the temp tables survive even when the file runs without `--single-transaction`. Under `psql --single-transaction` this produces only a warning, not an error.
2. `CREATE TEMP TABLE tmp_regions (LIKE orders_app.regions) ON COMMIT DROP;` and the same for `tmp_customers`. These are private to the session, so they are not a staging layer.
3. `COPY tmp_regions (region_id, region_name) FROM STDIN;` with 3 rows inline, ending in `\.`. Then `COPY tmp_customers (customer_id, region_id, full_name, email, credit_limit, created_at) FROM STDIN;` with 4 rows. Explicit column lists mean a DEFAULT can never stand in for a source value.
4. Upsert parents first, because V001 already creates `fk_customers_region`:
   `INSERT INTO orders_app.regions SELECT * FROM tmp_regions ON CONFLICT ON CONSTRAINT pk_regions DO UPDATE SET region_name = EXCLUDED.region_name WHERE regions.region_name IS DISTINCT FROM EXCLUDED.region_name;`
5. `INSERT INTO orders_app.customers … ON CONFLICT ON CONSTRAINT pk_customers DO UPDATE SET region_id, full_name, email, credit_limit, created_at = EXCLUDED.… WHERE (customers.region_id, …, customers.created_at) IS DISTINCT FROM (EXCLUDED.region_id, …, EXCLUDED.created_at)`. Unchanged rows are not rewritten, so a second run makes no row changes.
6. `COMMIT;`

### Data block rules (from the locked Ingestion decision)
- The data comes from Oracle `AS OF SCN`, after the Oracle test DB has been seeded from `data/03_seed.sql`. The extract query and the SCN go in the file's header comment, so the file can be regenerated.
- NULL is written as `\N`. Customer 102 (NULL) and customer 103 (`''`, which Oracle stores as NULL) both become `\N`, never an empty field.
- Numbers are exact decimal text at their declared scale: `1000.00`, `250.50`, `0.00`, `9999999999.99`.
- `created_at` is wall-clock text `YYYY-MM-DD HH24:MI:SS` with no time zone.
- The file is saved as UTF-8. `São Paulo` and `Test Customer Ç` are written as literal UTF-8.
- COPY text format: columns separated by a tab, with tab, newline and backslash escaped. None of these occur in these rows.

### Execution
- Run as `psql -v ON_ERROR_STOP=1 -f sql/migrations/V002__load_regions_customers.sql`, after V001.
- Re-running it is safe without `reset.sql`.
- `COPY … FROM STDIN` blocks need psql (or a psql-compatible runner). A plain driver `execute()` won't work.

### Scope notes
- `migration_ctl.load_audit` isn't in the repo and isn't in this story's acceptance criteria, so it's left to the story that sets up reconciliation and control. The SCN is recorded in the file header for now.
- No DDL change: V001's tables are used as they are.

### Tradeoffs and risks
- The upsert doesn't delete rows that disappear from Oracle. That's acceptable for a single snapshot.
- Upsert was chosen over empty-and-reload because a later story's `orders → customers` FK would block `TRUNCATE`.
