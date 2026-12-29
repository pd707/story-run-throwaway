# Data Mapping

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
