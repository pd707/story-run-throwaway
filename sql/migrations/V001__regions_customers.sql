CREATE SCHEMA IF NOT EXISTS orders_app;

CREATE TABLE orders_app.regions (
  region_id    smallint     NOT NULL,
  region_name  varchar(40)  NOT NULL,
  CONSTRAINT pk_regions PRIMARY KEY (region_id)
);

CREATE TABLE orders_app.customers (
  customer_id   bigint         NOT NULL,
  region_id     smallint       NOT NULL,
  full_name     varchar(80)    NOT NULL,
  email         varchar(120),
  credit_limit  numeric(12,2)  NOT NULL DEFAULT 0,
  created_at    timestamp(0)   NOT NULL DEFAULT localtimestamp,
  CONSTRAINT pk_customers PRIMARY KEY (customer_id),
  CONSTRAINT fk_customers_region FOREIGN KEY (region_id) REFERENCES orders_app.regions (region_id)
);
