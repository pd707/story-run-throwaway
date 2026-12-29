# Validation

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
