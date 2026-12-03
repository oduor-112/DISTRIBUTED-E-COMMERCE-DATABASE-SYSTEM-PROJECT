-- ============================================================
-- BLOCK 5 / MILESTONE 5  (Week 13)  Transactions, concurrency control, deadlocks
-- File: 11_transactions.sql
--
-- Replaces the previous 05_transactions_and_locks.sql, which had these defects:
--   * the stock UPDATE used 'AND quantity_available >= @qty' but nobody checked
--     whether it matched a row, so with too little stock the script still
--     created a paid order and a payment (an oversell, committed);
--   * @current_stock was read FOR UPDATE and never used;
--   * the payment method was discovered by string-parsing COLUMN_TYPE and the
--     INSERT was assembled with PREPARE/EXECUTE (black-box dynamic SQL);
--   * it was a loose script, not a reusable unit: nothing the CLI could call and
--     no error handling or ROLLBACK on failure.
--
-- Transaction design rules used below
--   R1  one business operation = one transaction, wrapped in a stored procedure
--   R2  lock the contended row FIRST (SELECT ... FOR UPDATE), validate, then write
--   R3  any error -> EXIT HANDLER does ROLLBACK and RESIGNALs the original error
--   R4  when a transaction needs several locks, take them in ONE global order
--       (deadlock PREVENTION); callers still retry on error 1213 (deadlock
--       DETECTION is InnoDB's job, RETRY is the application's job)
--   R5  keep transactions short; never wait for user input inside one
-- ============================================================
USE ecommerce_adbms;

DROP PROCEDURE IF EXISTS sp_place_order;
DROP PROCEDURE IF EXISTS sp_transfer_stock;
DROP PROCEDURE IF EXISTS sp_demo_failed_checkout;
DROP PROCEDURE IF EXISTS sp_demo_savepoint;

DELIMITER $$

-- ------------------------------------------------------------
-- sp_place_order: atomic single-product checkout
-- Effects (all-or-nothing): stock decremented, order header, order line
-- (snapshot price), payment. Triggers from Block 2 then recompute the order
-- total and flip pending -> paid when a completed payment covers it.
-- NOTE: START TRANSACTION implicitly COMMITs any transaction already open in
-- the calling session, so do not call this from inside your own transaction.
-- ------------------------------------------------------------
CREATE PROCEDURE sp_place_order(
    IN  p_user_id    BIGINT UNSIGNED,
    IN  p_address_id BIGINT UNSIGNED,
    IN  p_product_id BIGINT UNSIGNED,
    IN  p_warehouse  VARCHAR(40),
    IN  p_qty        INT UNSIGNED,
    IN  p_method     VARCHAR(20),
    OUT p_order_id   BIGINT UNSIGNED
)
BEGIN
    DECLARE v_stock      INT;
    DECLARE v_price      DECIMAL(12,2);
    DECLARE v_pay_status VARCHAR(10);

    -- R3: any error rolls everything back and is re-raised to the caller
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    SET p_order_id = NULL;

    IF p_qty IS NULL OR p_qty < 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Quantity must be at least 1';
    END IF;
    -- explicit domain check: does not depend on strict SQL mode to reject bad values
    IF p_method NOT IN ('card', 'mobile_money', 'bank_transfer', 'cash_on_delivery') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid payment method';
    END IF;

    START TRANSACTION;

    -- R2: take the row lock on the contended resource first. Concurrent checkouts
    -- of the same product/warehouse queue here, so nobody reads a stale quantity.
    SELECT quantity_available INTO v_stock
    FROM inventory
    WHERE product_id = p_product_id AND warehouse_code = p_warehouse
    FOR UPDATE;

    IF v_stock IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No inventory record for this product and warehouse';
    END IF;
    IF v_stock < p_qty THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Insufficient stock';
    END IF;

    SELECT base_price INTO v_price
    FROM products
    WHERE product_id = p_product_id AND is_active = TRUE;

    IF v_price IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Product not found or inactive';
    END IF;

    UPDATE inventory
    SET quantity_available = quantity_available - p_qty
    WHERE product_id = p_product_id AND warehouse_code = p_warehouse;

    -- the composite FK (shipping_address_id, user_id) rejects another user's address
    INSERT INTO orders (user_id, shipping_address_id, order_status)
    VALUES (p_user_id, p_address_id, 'pending');
    SET p_order_id = LAST_INSERT_ID();

    -- trigger trg_order_items_ai sets orders.total_amount
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (p_order_id, p_product_id, p_qty, v_price);

    -- cash on delivery is collected later, every other method is captured now
    SET v_pay_status = IF(p_method = 'cash_on_delivery', 'pending', 'completed');

    -- trigger trg_payments_ai flips the order to 'paid' when a completed payment covers the total
    INSERT INTO payments (order_id, payment_method, payment_status, amount, paid_at)
    VALUES (p_order_id, p_method, v_pay_status, v_price * p_qty,
            IF(v_pay_status = 'completed', NOW(), NULL));

    COMMIT;
END$$

-- ------------------------------------------------------------
-- sp_transfer_stock: move stock between two warehouses (needs TWO row locks)
-- Deadlock PREVENTION: both rows are always locked in ascending warehouse_code
-- order, whatever the direction of the transfer. Two opposite transfers
-- (A->B and B->A) then queue on the same first lock instead of each holding
-- one lock and waiting for the other.
-- ------------------------------------------------------------
CREATE PROCEDURE sp_transfer_stock(
    IN p_product_id BIGINT UNSIGNED,
    IN p_from       VARCHAR(40),
    IN p_to         VARCHAR(40),
    IN p_qty        INT UNSIGNED
)
BEGIN
    DECLARE v_from_qty INT;
    DECLARE v_to_qty   INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_qty IS NULL OR p_qty < 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Quantity must be at least 1';
    END IF;
    IF p_from = p_to THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Source and destination must differ';
    END IF;

    START TRANSACTION;

    IF p_from < p_to THEN
        SELECT quantity_available INTO v_from_qty FROM inventory
        WHERE product_id = p_product_id AND warehouse_code = p_from FOR UPDATE;
        SELECT quantity_available INTO v_to_qty FROM inventory
        WHERE product_id = p_product_id AND warehouse_code = p_to FOR UPDATE;
    ELSE
        SELECT quantity_available INTO v_to_qty FROM inventory
        WHERE product_id = p_product_id AND warehouse_code = p_to FOR UPDATE;
        SELECT quantity_available INTO v_from_qty FROM inventory
        WHERE product_id = p_product_id AND warehouse_code = p_from FOR UPDATE;
    END IF;

    IF v_from_qty IS NULL OR v_to_qty IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Inventory row missing in source or destination warehouse';
    END IF;
    IF v_from_qty < p_qty THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Insufficient stock in source warehouse';
    END IF;

    UPDATE inventory SET quantity_available = quantity_available - p_qty
    WHERE product_id = p_product_id AND warehouse_code = p_from;

    UPDATE inventory SET quantity_available = quantity_available + p_qty
    WHERE product_id = p_product_id AND warehouse_code = p_to;

    COMMIT;
END$$

-- ------------------------------------------------------------
-- ATOMICITY TEST: inject a failure in the LAST-but-one step of a checkout.
-- Address 3 belongs to user 2, so the INSERT INTO orders for user 1 violates
-- the composite FK AFTER the stock was already decremented. The ROLLBACK in
-- sp_place_order must undo the stock change.
-- ------------------------------------------------------------
CREATE PROCEDURE sp_demo_failed_checkout()
BEGIN
    DECLARE v_orders_before INT;
    DECLARE v_stock_before  INT;
    DECLARE v_orders_after  INT;
    DECLARE v_stock_after   INT;
    DECLARE v_errno         INT DEFAULT NULL;
    DECLARE v_msg           TEXT DEFAULT NULL;
    DECLARE v_oid           BIGINT UNSIGNED;

    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
    END;

    SELECT COUNT(*) INTO v_orders_before FROM orders;
    SELECT quantity_available INTO v_stock_before FROM inventory
    WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';

    CALL sp_place_order(1, 3, 2, 'WH-NBO-01', 1, 'card', v_oid);

    SELECT COUNT(*) INTO v_orders_after FROM orders;
    SELECT quantity_available INTO v_stock_after FROM inventory
    WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';

    SELECT v_errno AS error_raised,                      -- expect 1452 (foreign key)
           LEFT(v_msg, 120) AS error_text,
           v_stock_before, v_stock_after,                -- must be equal
           v_orders_before, v_orders_after,              -- must be equal
           IF(v_stock_before = v_stock_after AND v_orders_before = v_orders_after,
              'ATOMIC: nothing persisted', 'BROKEN: partial write') AS verdict;
END$$

-- ------------------------------------------------------------
-- SAVEPOINT demo: undo only part of a transaction
-- ------------------------------------------------------------
CREATE PROCEDURE sp_demo_savepoint()
BEGIN
    DECLARE v_price_in_sp DECIMAL(12,2);
    DECLARE v_stock_in_sp INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
        UPDATE inventory SET quantity_available = quantity_available - 1
        WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';
        SAVEPOINT after_stock_step;

        UPDATE products SET base_price = 1.00 WHERE product_id = 2;      -- a mistake
        ROLLBACK TO SAVEPOINT after_stock_step;                           -- undo only the mistake

        SELECT base_price INTO v_price_in_sp FROM products WHERE product_id = 2;
        SELECT quantity_available INTO v_stock_in_sp FROM inventory
        WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';
    ROLLBACK;   -- this demo leaves the data untouched

    SELECT v_price_in_sp AS price_after_rollback_to_savepoint,       -- 1800.00 restored
           v_stock_in_sp AS stock_still_decremented_inside_tx;       -- original - 1
END$$

DELIMITER ;

-- ------------------------------------------------------------
-- DEMONSTRATIONS
-- ------------------------------------------------------------
SELECT @@transaction_isolation AS isolation_level, @@autocommit AS autocommit,
       @@innodb_lock_wait_timeout AS lock_wait_timeout_s, @@innodb_deadlock_detect AS deadlock_detect;

-- D1. A successful checkout (1 mouse, card)
SELECT quantity_available AS stock_before FROM inventory WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';
CALL sp_place_order(1, 1, 2, 'WH-NBO-01', 1, 'card', @new_order_id);
SELECT @new_order_id AS created_order_id;
SELECT order_id, order_status, total_amount FROM orders WHERE order_id = @new_order_id;   -- 'paid', 1800.00
SELECT quantity_available AS stock_after FROM inventory WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';
SELECT inventory_id, old_quantity, new_quantity, changed_by FROM inventory_audit ORDER BY audit_id DESC LIMIT 1;

-- D2. Atomicity under failure
CALL sp_demo_failed_checkout();

-- D3. Savepoints
CALL sp_demo_savepoint();

-- D4. Deadlock-safe transfer: give product 1 a second warehouse, move 3 units, move 3 back
INSERT INTO inventory (product_id, warehouse_code, quantity_available, reorder_level)
VALUES (1, 'WH-MBA-01', 10, 5)
ON DUPLICATE KEY UPDATE quantity_available = quantity_available;
SELECT product_id, warehouse_code, quantity_available FROM inventory WHERE product_id = 1 ORDER BY warehouse_code;
CALL sp_transfer_stock(1, 'WH-NBO-01', 'WH-MBA-01', 3);
CALL sp_transfer_stock(1, 'WH-MBA-01', 'WH-NBO-01', 3);
SELECT product_id, warehouse_code, quantity_available FROM inventory WHERE product_id = 1 ORDER BY warehouse_code;

-- D5. Plain ROLLBACK (the earlier Block 2 'rollback verification', kept)
START TRANSACTION;
UPDATE inventory SET quantity_available = quantity_available + 500
WHERE product_id = 1 AND warehouse_code = 'WH-NBO-01';
SELECT quantity_available AS during_uncommitted_tx FROM inventory WHERE product_id = 1 AND warehouse_code = 'WH-NBO-01';
ROLLBACK;
SELECT quantity_available AS after_rollback FROM inventory WHERE product_id = 1 AND warehouse_code = 'WH-NBO-01';

-- Failing calls you can try by hand (each must raise an error and change nothing):
--   CALL sp_place_order(1, 1, 2, 'WH-NBO-01', 100000, 'card', @o);   -- ERROR 1644 Insufficient stock
--   CALL sp_place_order(1, 1, 2, 'WH-NBO-01', 1, 'bitcoin', @o);     -- ERROR 1644 Invalid payment method
--   CALL sp_place_order(1, 3, 2, 'WH-NBO-01', 1, 'card', @o);        -- ERROR 1452 other user's address
