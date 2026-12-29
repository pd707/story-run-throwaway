# Locked Decisions for Story 15d89440-f274-4cb5-b8fe-6a5c29742967

## Implementation Approach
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

## Data Mapping
### Decision
**No schema change.** `orders_app.regions` and `orders_app.customers` already exist in `V001__regions_customers.sql`, and their types match the locked Schema & Type Mapping. This story maps data only, one-to-one, column by column.

```mermaid
erDiagram
  regions ||--o{ customers : "fk_customers_region"
  regions {
    smallint region_id PK "NUMBER 4"
    varchar region_name "40, NOT NULL"
  }
  customers {
    bigint customer_id PK "NUMBER 10"
    smallint region_id FK "NOT NULL"
    varchar full_name "80, NOT NULL"
    varchar email "120, nullable"
    numeric credit_limit "12,2 default 0"
    timestamp created_at "precision 0"
  }
```

### Column mapping
| Oracle | PostgreSQL (V001) | Transformation |
|---|---|---|
| REGIONS.REGION_ID NUMBER(4) | regions.region_id smallint | Integer text, unchanged |
| REGIONS.REGION_NAME VARCHAR2(40 CHAR) | regions.region_name varchar(40) | UTF-8, byte-identical (`São Paulo`) |
| CUSTOMERS.CUSTOMER_ID NUMBER(10) | customers.customer_id bigint | Unchanged |
| CUSTOMERS.REGION_ID NUMBER(4) | customers.region_id smallint | Unchanged (FK to regions) |
| CUSTOMERS.FULL_NAME VARCHAR2(80 CHAR) | customers.full_name varchar(80) | UTF-8, byte-identical (`Test Customer Ç`) |
| CUSTOMERS.EMAIL VARCHAR2(120 CHAR) | customers.email varchar(120) NULL | Oracle NULL (including the `''` inserted for 103) → `\N` → SQL NULL |
| CUSTOMERS.CREDIT_LIMIT NUMBER(12,2) | customers.credit_limit numeric(12,2) | Exact decimal string, never a float |
| CUSTOMERS.CREATED_AT DATE | customers.created_at timestamp(0) | `YYYY-MM-DD HH24:MI:SS` text, no time-zone shift |

### Expected target rows
| region_id | region_name |
|---|---|
| 1 | North |
| 2 | South |
| 3 | São Paulo |

| customer_id | region_id | full_name | email | credit_limit | created_at |
|---|---|---|---|---|---|
| 101 | 1 | Test Customer A | a@example.com | 1000.00 | 2024-01-31 23:59:59 |
| 102 | 2 | Test Customer B | NULL | 250.50 | 2024-02-29 00:00:00 |
| 103 | 3 | Test Customer Ç | NULL | 0.00 | 2025-06-15 12:30:00 |
| 104 | 1 | Test Customer D | d@example.com | 9999999999.99 | 1999-12-31 08:00:00 |

### Notes
- V001's `created_at` default is `localtimestamp`, which rounds into `timestamp(0)`. The default never fires here, because the load always supplies `created_at`.
- The source values have whole seconds, so `timestamp(0)` rounding can't change them.

## Validation
### Decision
Add a **paired reconciliation**, one query file per side, both producing the same `(check_name, value)` rows. Pass means every value matches as text, with zero tolerance.
- `sql/validation/V002_regions_customers_pg.sql` runs on PostgreSQL.
- `sql/validation/oracle/V002_regions_customers_ora.sql` runs on Oracle, `AS OF SCN` the same SCN as the extract.

The MVS harness seeds Oracle from `data/03_seed.sql`, runs V001 then V002 on a clean target, and checks each criterion against Oracle as it is.

### Checks, mapped to the acceptance criteria
| AC | Check | Expected (both sides) |
|---|---|---|
| 1 | `count(*)` regions / customers | 3 / 4 |
| 1 | Primary-key sets match (full outer join on the PK, no missing rows on either side) | 0 missing |
| 2 | `SUM(credit_limit)` formatted at scale 2 (`to_char(…,'FM999999999990.00')` on both sides) | `10000001250.49` |
| 3 | Email of customer 103 is NULL | true. Customer 102 is checked too: NULL |
| 3 | Names as hex bytes: PG `encode(convert_to(x,'UTF8'),'hex')`, Oracle `RAWTOHEX(UTL_RAW.CAST_TO_RAW(x))` on a UTF-8 database | region 3 `São Paulo` and customer 103 `Test Customer Ç` identical |
| 4 | `created_at` as `YYYY-MM-DD HH24:MI:SS` for every customer | 101 `2024-01-31 23:59:59`, 102 `2024-02-29 00:00:00`, 103 `2025-06-15 12:30:00`, 104 `1999-12-31 08:00:00` |
| 1–4 | Per-row MD5 of the canonical string (DDL column order, `\|`-delimited, NULL→`\N`, decimals at declared scale, timestamp as above). PG `md5()`, Oracle `LOWER(STANDARD_HASH(…,'MD5'))` | 0 mismatches |
| 5 | Run V002 a **second** time | Exit code 0 with `ON_ERROR_STOP=1`, no error |
| 5 | Run all checks again after the second run | Same counts, sum and per-row MD5 as after the first run. Upsert reports 0 changed rows |

### Error handling and edge cases
- Any bad row (a type cast failure, or an FK violation if a customer's region is missing) makes the whole transaction fail under `ON_ERROR_STOP`, and nothing is half-loaded. Recovery: fix the data block and re-run. No reset is needed.
- Values are compared as fixed-scale text, so `250.5` and `250.50` can't cause a false mismatch.
- The Oracle side must use a UTF-8 client (`NLS_LANG=AMERICAN_AMERICA.AL32UTF8`). Otherwise the byte-hex check can fail even when the data is correct.
- Recording these results in `migration_ctl.validation_result` is deferred, together with `load_audit`, to the reconciliation and control story.
