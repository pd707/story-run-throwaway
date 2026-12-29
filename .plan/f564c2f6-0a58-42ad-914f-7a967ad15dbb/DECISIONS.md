# Locked Decisions for Story f564c2f6-0a58-42ad-914f-7a967ad15dbb

## Implementation Approach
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

## Data Mapping
### Target tables (new in V002; `customers` already exists in V001 and is only referenced)

```mermaid
erDiagram
  customers ||--o{ orders : "fk_orders_customer"
  orders ||--o{ order_items : "fk_items_order"
  customers {
    bigint customer_id PK "existing in V001, unchanged"
  }
  orders {
    bigint order_id PK "NOT NULL"
    bigint customer_id FK "NOT NULL, ix_orders_customer"
    char status "1, NOT NULL DEFAULT N, ck_orders_status N S C"
    timestamp ordered_at "precision 0, NOT NULL"
    timestamp shipped_at "precision 6, nullable"
    text notes "nullable"
  }
  order_items {
    bigint order_id PK,FK "NOT NULL"
    smallint line_no PK "NOT NULL"
    varchar sku "20, NOT NULL"
    integer quantity "NOT NULL"
    numeric unit_price "12,4 NOT NULL"
  }
```

### Column mapping (order = Oracle DDL order = target ordinal position)
| # | Oracle `ORDERS` | Oracle type / null / default | PG `orders_app.orders` | PG type / null / default |
|---|---|---|---|---|
| 1 | ORDER_ID | NUMBER(10) NOT NULL | order_id | bigint NOT NULL |
| 2 | CUSTOMER_ID | NUMBER(10) NOT NULL | customer_id | bigint NOT NULL |
| 3 | STATUS | CHAR(1) NOT NULL DEFAULT 'N' | status | char(1) NOT NULL DEFAULT 'N' |
| 4 | ORDERED_AT | DATE NOT NULL | ordered_at | timestamp(0) NOT NULL |
| 5 | SHIPPED_AT | TIMESTAMP(6) NULL | shipped_at | timestamp(6) NULL |
| 6 | NOTES | CLOB NULL | notes | text NULL |

| # | Oracle `ORDER_ITEMS` | Oracle type / null / default | PG `orders_app.order_items` | PG type / null / default |
|---|---|---|---|---|
| 1 | ORDER_ID | NUMBER(10) NOT NULL | order_id | bigint NOT NULL |
| 2 | LINE_NO | NUMBER(4) NOT NULL | line_no | smallint NOT NULL |
| 3 | SKU | VARCHAR2(20) BYTE NOT NULL | sku | varchar(20) NOT NULL |
| 4 | QUANTITY | NUMBER(8) NOT NULL | quantity | integer NOT NULL |
| 5 | UNIT_PRICE | NUMBER(12,4) NOT NULL | unit_price | numeric(12,4) NOT NULL |

No column has a default except `status`. Neither table has a `SYSDATE` default, so the timezone-pinning caveat does not apply here.

### Constraints and indexes
| Oracle | PostgreSQL | Definition |
|---|---|---|
| PK_ORDERS | pk_orders | PRIMARY KEY (order_id) |
| FK_ORDERS_CUSTOMER | fk_orders_customer | FOREIGN KEY (customer_id) REFERENCES orders_app.customers (customer_id) |
| CK_ORDERS_STATUS | ck_orders_status | CHECK (status IN ('N','S','C')) |
| PK_ORDER_ITEMS | pk_order_items | PRIMARY KEY (order_id, line_no) |
| FK_ITEMS_ORDER | fk_items_order | FOREIGN KEY (order_id) REFERENCES orders_app.orders (order_id) |
| IX_ORDERS_CUSTOMER | ix_orders_customer | btree (customer_id) on orders_app.orders |

### Transformations
No tables are renamed, split or merged. Names are lower-cased. The type mapping follows the locked Schema & Type Mapping rules: precision-driven integers, exact `numeric`, `timestamp(0)` for DATE, `text` for CLOB. `status` stays `char(1)` (a 3-value code, not a boolean). No `orders.customer_id` type mismatch: it is `bigint`, matching `customers.customer_id bigint` in V001.

## Validation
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
