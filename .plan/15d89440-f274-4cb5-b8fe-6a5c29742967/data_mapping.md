# Data Mapping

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
