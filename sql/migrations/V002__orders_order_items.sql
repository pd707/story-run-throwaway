CREATE TABLE orders_app.orders (
  order_id     bigint        NOT NULL,
  customer_id  bigint        NOT NULL,
  status       char(1)       NOT NULL DEFAULT 'N',
  ordered_at   timestamp(0)  NOT NULL,
  shipped_at   timestamp(6),
  notes        text,
  CONSTRAINT pk_orders PRIMARY KEY (order_id),
  CONSTRAINT fk_orders_customer FOREIGN KEY (customer_id) REFERENCES orders_app.customers (customer_id),
  CONSTRAINT ck_orders_status CHECK (status IN ('N', 'S', 'C'))
);

CREATE TABLE orders_app.order_items (
  order_id    bigint         NOT NULL,
  line_no     smallint       NOT NULL,
  sku         varchar(20)    NOT NULL,
  quantity    integer        NOT NULL,
  unit_price  numeric(12,4)  NOT NULL,
  CONSTRAINT pk_order_items PRIMARY KEY (order_id, line_no),
  CONSTRAINT fk_items_order FOREIGN KEY (order_id) REFERENCES orders_app.orders (order_id)
);

CREATE INDEX ix_orders_customer ON orders_app.orders (customer_id);
