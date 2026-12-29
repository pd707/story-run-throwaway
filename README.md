# Orders (target, PostgreSQL)

Migrations run in order from `sql/migrations`. `V001` is already applied. Stories add the next files.

- `V002__orders_order_items.sql`: creates `orders_app.orders` and `orders_app.order_items` (PKs, FKs, `ck_orders_status`, `ix_orders_customer`).
