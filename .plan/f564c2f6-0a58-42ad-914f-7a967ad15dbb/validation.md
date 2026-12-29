# Validation

### How the acceptance criteria are proven
The MVS declarative build-and-verify harness rebuilds `V001` + `V002` into a clean **PostgreSQL 16** database and runs the assertions below. A matching hand-runnable script is committed at `sql/validation/V002_orders_order_items_checks.sql`, so the operator can repeat the checks from the bastion.

**AC1: clean apply.** Run `psql -v ON_ERROR_STOP=1 --single-transaction -f V001__regions_customers.sql` and then the same for `V002__orders_order_items.sql` on an empty PG16 database. Both must exit with code 0 and no `ERROR`.

**AC2: column parity.** Assert against `information_schema.columns` (schema `orders_app`) for every column of both tables: `ordinal_position`, `data_type`, `character_maximum_length`, `numeric_precision`/`numeric_scale`, `datetime_precision`, `is_nullable` and `column_default`, exactly as in the Data Mapping table. Expected values:
- orders: 1 order_id bigint NO; 2 customer_id bigint NO; 3 status character(1) NO default `'N'::bpchar`; 4 ordered_at timestamp without time zone, precision 0, NO; 5 shipped_at timestamp, precision 6, YES; 6 notes text YES.
- order_items: 1 order_id bigint NO; 2 line_no smallint NO; 3 sku character varying(20) NO; 4 quantity integer NO; 5 unit_price numeric(12,4) NO.
- Each table has exactly that many columns, so no extras. Every default other than `status` is NULL.

**AC3: constraints and index.** In `pg_constraint`: `pk_orders` (p), `pk_order_items` (p, columns order_id, line_no), `fk_orders_customer` (f → customers.customer_id), `fk_items_order` (f → orders.order_id) and `ck_orders_status` (c, definition contains 'N','S','C'). In `pg_indexes`: `ix_orders_customer` on `orders_app.orders (customer_id)`.

**AC4: rejection tests.** These run inside a transaction that is rolled back, after inserting one region, one customer and one valid order as fixtures:
- `INSERT INTO orders_app.orders (order_id, customer_id, status, ordered_at) VALUES (…, 'X', …)` must fail with SQLSTATE **23514** (check_violation, `ck_orders_status`).
- `INSERT INTO orders_app.order_items VALUES (999999, 1, 'SKU', 1, 1.0000)` for a non-existent order must fail with SQLSTATE **23503** (foreign_key_violation, `fk_items_order`).
- Positive control: a valid order with status omitted gets `'N'`, and a valid item on that order is accepted, which proves the refusals come from the constraints and not from a broken fixture.

**V001 unchanged.** The file's bytes are unchanged in Git, and the `regions`/`customers` catalog definitions are identical before and after V002.

### Tolerance
Exact match on every catalog attribute. Zero tolerance. No data parity is checked here, because loading is a separate story.
