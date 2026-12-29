-- AC4 rejection tests for V002 (orders / order_items), plus a positive control.
--
-- Runs after V001 + V002, either:
--   * by the harness: "$PYTHON" scripts/apply_migrations.py sql/validation/V002_orders_order_items_checks.sql
--     (the runner rewrites `orders_app` to the scratch build schema), or
--   * by hand from the bastion:  psql -v ON_ERROR_STOP=1 --single-transaction -f <this file>
--
-- Any unexpected outcome RAISEs (non-zero exit). All fixtures are rolled back via a sentinel
-- exception, so the script leaves no rows behind and is safe to re-run.
DO $$
DECLARE
  v_status     char(1);
  v_accepted   boolean;
  v_state      text;
  v_constraint text;
  v_left       bigint;
BEGIN
  BEGIN
    -- Fixtures: one region, one customer, one valid order with status omitted.
    INSERT INTO orders_app.regions (region_id, region_name) VALUES (9001, 'AC4 region');
    INSERT INTO orders_app.customers (customer_id, region_id, full_name)
      VALUES (900001, 9001, 'AC4 customer');
    INSERT INTO orders_app.orders (order_id, customer_id, ordered_at)
      VALUES (900001, 900001, TIMESTAMP '2026-01-15 10:30:00');

    -- Positive control 1: the omitted status defaults to 'N'.
    SELECT status INTO v_status FROM orders_app.orders WHERE order_id = 900001;
    IF v_status IS DISTINCT FROM 'N' THEN
      RAISE EXCEPTION 'AC4 FAIL: default status expected ''N'', got %', coalesce(v_status, 'NULL');
    END IF;
    RAISE NOTICE 'AC4 PASS: order with status omitted accepted, status = %', v_status;

    -- Positive control 2: a valid item on the existing order is accepted.
    INSERT INTO orders_app.order_items VALUES (900001, 1, 'SKU-1', 2, 9.9900);
    RAISE NOTICE 'AC4 PASS: valid order_items row on an existing order accepted';

    -- Rejection 1: status 'X' must be refused by ck_orders_status (SQLSTATE 23514).
    v_accepted := false;
    BEGIN
      INSERT INTO orders_app.orders (order_id, customer_id, status, ordered_at)
        VALUES (900002, 900001, 'X', TIMESTAMP '2026-01-15 11:00:00');
      v_accepted := true;
    EXCEPTION WHEN check_violation THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_constraint = CONSTRAINT_NAME;
    END;
    IF v_accepted THEN
      RAISE EXCEPTION 'AC4 FAIL: order with status ''X'' was accepted';
    END IF;
    IF v_state <> '23514' OR v_constraint <> 'ck_orders_status' THEN
      RAISE EXCEPTION 'AC4 FAIL: status X refused by % / %, expected 23514 / ck_orders_status',
        v_state, v_constraint;
    END IF;
    RAISE NOTICE 'AC4 PASS: status X refused, SQLSTATE % (%)', v_state, v_constraint;

    -- Rejection 2: an item for a non-existent order must be refused by fk_items_order (23503).
    v_accepted := false;
    BEGIN
      INSERT INTO orders_app.order_items VALUES (999999, 1, 'SKU', 1, 1.0000);
      v_accepted := true;
    EXCEPTION WHEN foreign_key_violation THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_constraint = CONSTRAINT_NAME;
    END;
    IF v_accepted THEN
      RAISE EXCEPTION 'AC4 FAIL: order_items row for non-existent order 999999 was accepted';
    END IF;
    IF v_state <> '23503' OR v_constraint <> 'fk_items_order' THEN
      RAISE EXCEPTION 'AC4 FAIL: orphan item refused by % / %, expected 23503 / fk_items_order',
        v_state, v_constraint;
    END IF;
    RAISE NOTICE 'AC4 PASS: orphan item refused, SQLSTATE % (%)', v_state, v_constraint;

    -- Sentinel: undo every fixture row (only this code is swallowed below).
    RAISE EXCEPTION USING ERRCODE = 'P0099', MESSAGE = 'ac4 fixtures rollback';
  EXCEPTION WHEN SQLSTATE 'P0099' THEN
    NULL;
  END;

  -- Nothing left behind.
  SELECT (SELECT count(*) FROM orders_app.regions     WHERE region_id   = 9001)
       + (SELECT count(*) FROM orders_app.customers   WHERE customer_id = 900001)
       + (SELECT count(*) FROM orders_app.orders      WHERE order_id IN (900001, 900002))
       + (SELECT count(*) FROM orders_app.order_items WHERE order_id IN (900001, 999999))
    INTO v_left;
  IF v_left <> 0 THEN
    RAISE EXCEPTION 'AC4 FAIL: % fixture row(s) left behind', v_left;
  END IF;
  RAISE NOTICE 'AC4 PASS: fixtures rolled back, 0 rows left';
END
$$;
