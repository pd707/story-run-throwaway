# Orders (target, PostgreSQL)

Migrations run in order from `sql/migrations`. `V001` is already applied. Stories add the next files.

## Running a migration file

Migrations are plain psql scripts; `V002` loads data with in-line `COPY … FROM STDIN`, so it needs psql
or a psql-compatible runner (a plain driver `execute()` cannot run it):

```sh
psql -v ON_ERROR_STOP=1 -f sql/migrations/V002__load_regions_customers.sql
```

Where psql is not installed, `tools/run_sql_file.py` is equivalent (needs `psycopg`; connection from
`PG_HOST`, `PG_PORT`, `PG_DATABASE`, `PG_USER`, `PG_PASSWORD`, optional `PG_SSLMODE`):

```sh
python tools/run_sql_file.py sql/migrations/V002__load_regions_customers.sql
```

It stops at the first error and rolls back (exit 1). With `BUILD_DATASET` set (validation harness) or
`--schema-map orders_app=<schema>`, it rewrites the `orders_app` schema name to that schema.
`V002` is safe to run again: unchanged rows are not rewritten (`INSERT 0 0`).
