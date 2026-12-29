# Implementation Approach

### Decision
Add **one** new file, `sql/migrations/V002__orders_order_items.sql`, following the Flyway-style convention already set by `V001__regions_customers.sql`. **V001 is not modified.** The file contains the complete DDL for `orders_app.orders` and `orders_app.order_items`, including both PKs, both FKs, `ck_orders_status` and `ix_orders_customer`.

### Content and ordering in the file
1. `CREATE TABLE orders_app.orders (…)`: columns in Oracle DDL order, with `pk_orders`, `fk_orders_customer → orders_app.customers(customer_id)` and `ck_orders_status CHECK (status IN ('N','S','C'))` declared inline as named table constraints.
2. `CREATE TABLE orders_app.order_items (…)`: columns in Oracle order, with `pk_order_items (order_id, line_no)` and `fk_items_order → orders_app.orders(order_id)` inline.
3. `CREATE INDEX ix_orders_customer ON orders_app.orders (customer_id);`

### Style rules (matched to V001)
- Schema-qualified, lower-case, unquoted identifiers. Constraint names are the Oracle names lower-cased.
- No `IF NOT EXISTS` on tables. Re-runs go through the reset path, as in the CI/CD decision. No `BEGIN`/`COMMIT` in the file, because it runs with `psql -v ON_ERROR_STOP=1 --single-transaction -f`.
- Default FK behaviour (`NO ACTION`, not deferrable), matching Oracle's default FK semantics.
- No grants, comments or `ANALYZE` in this file. Grants belong to the later grants step, and loading data is another story.

### Deviations from the TRD (recorded)
- **Filename:** the repo uses `V###__name.sql`, not the TRD's `0002_tables.sql`. `0002` would sort before `V001` and fail.
- **FK and index timing:** the TRD defers FKs and `ix_orders_customer` to a post-load `0004`. This story needs them in place after V001 + V002 (AC3/AC4) and loads no data, so they are created inline, consistent with V001's inline `fk_customers_region`. The future load story loads into tables with FKs already present, so it must load in parent→child order (already the locked load order).

### Out of scope
Data load, view `order_totals_v`, function `credit_left`, roles and grants, and any change to `regions`/`customers`.
