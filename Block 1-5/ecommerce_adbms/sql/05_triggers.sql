-- ============================================================
-- BLOCK 2 / MILESTONE 2  (Weeks 4-5)  Triggers
-- File: 05_triggers.sql
-- A1 requires "Views, triggers, and stored procedures". The previous Block 2
-- delivery had views and one procedure but NO triggers.
--
-- This file is idempotent (DROP ... IF EXISTS before every CREATE) because
-- 07_bulk_data.sql drops the order/payment triggers for fast loading and
-- re-sources this file afterwards.
--
-- Trigger design
--   trg_order_items_bi  BEFORE INSERT  reject lines for inactive products
--   trg_order_items_ai/au/ad           keep orders.total_amount = SUM(lines)
--   trg_payments_ai/au                 pending order -> 'paid' once completed
--                                      payments cover the total
--   trg_inventory_au                   write every stock change to inventory_audit
-- Limits worth knowing: MySQL does not fire triggers for FK cascaded actions
-- (e.g. ON DELETE CASCADE from orders to order_items).
-- ============================================================
USE ecommerce_adbms;

-- Audit table (deliberately NO foreign key: audit rows must outlive the data)
CREATE TABLE IF NOT EXISTS inventory_audit (
    audit_id      BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    inventory_id  BIGINT UNSIGNED NOT NULL,
    old_quantity  INT NOT NULL,
    new_quantity  INT NOT NULL,
    changed_by    VARCHAR(100) NOT NULL,
    changed_at    TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    KEY idx_audit_inventory (inventory_id, changed_at)
) ENGINE=InnoDB;

DROP TRIGGER IF EXISTS trg_order_items_bi;
DROP TRIGGER IF EXISTS trg_order_items_ai;
DROP TRIGGER IF EXISTS trg_order_items_au;
DROP TRIGGER IF EXISTS trg_order_items_ad;
DROP TRIGGER IF EXISTS trg_payments_ai;
DROP TRIGGER IF EXISTS trg_payments_au;
DROP TRIGGER IF EXISTS trg_inventory_au;
DROP PROCEDURE IF EXISTS sp_recalculate_order_total;
DROP PROCEDURE IF EXISTS sp_refresh_order_payment_status;

DELIMITER $$

-- Helper: recompute the derived orders.total_amount from its lines
CREATE PROCEDURE sp_recalculate_order_total(IN p_order_id BIGINT UNSIGNED)
BEGIN
    UPDATE orders
    SET total_amount = (SELECT COALESCE(SUM(quantity * unit_price), 0.00)
                        FROM order_items
                        WHERE order_id = p_order_id)
    WHERE order_id = p_order_id;
END$$

-- Helper: promote a pending order to 'paid' when completed payments cover the total
CREATE PROCEDURE sp_refresh_order_payment_status(IN p_order_id BIGINT UNSIGNED)
BEGIN
    UPDATE orders
    SET order_status = 'paid'
    WHERE order_id = p_order_id
      AND order_status = 'pending'
      AND total_amount > 0
      AND (SELECT COALESCE(SUM(amount), 0.00)
           FROM payments
           WHERE order_id = p_order_id AND payment_status = 'completed') >= total_amount;
END$$

-- ---- order_items -------------------------------------------------
CREATE TRIGGER trg_order_items_bi BEFORE INSERT ON order_items
FOR EACH ROW
BEGIN
    DECLARE v_active BOOLEAN;
    SELECT is_active INTO v_active FROM products WHERE product_id = NEW.product_id;
    -- unknown product: leave it to the foreign key to reject
    IF v_active IS NOT NULL AND v_active = FALSE THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot order an inactive product';
    END IF;
END$$

CREATE TRIGGER trg_order_items_ai AFTER INSERT ON order_items
FOR EACH ROW
BEGIN
    CALL sp_recalculate_order_total(NEW.order_id);
END$$

CREATE TRIGGER trg_order_items_au AFTER UPDATE ON order_items
FOR EACH ROW
BEGIN
    CALL sp_recalculate_order_total(NEW.order_id);
    IF OLD.order_id <> NEW.order_id THEN
        CALL sp_recalculate_order_total(OLD.order_id);
    END IF;
END$$

CREATE TRIGGER trg_order_items_ad AFTER DELETE ON order_items
FOR EACH ROW
BEGIN
    CALL sp_recalculate_order_total(OLD.order_id);
END$$

-- ---- payments ----------------------------------------------------
CREATE TRIGGER trg_payments_ai AFTER INSERT ON payments
FOR EACH ROW
BEGIN
    CALL sp_refresh_order_payment_status(NEW.order_id);
END$$

CREATE TRIGGER trg_payments_au AFTER UPDATE ON payments
FOR EACH ROW
BEGIN
    CALL sp_refresh_order_payment_status(NEW.order_id);
END$$

-- ---- inventory ---------------------------------------------------
CREATE TRIGGER trg_inventory_au AFTER UPDATE ON inventory
FOR EACH ROW
BEGIN
    IF NEW.quantity_available <> OLD.quantity_available THEN
        INSERT INTO inventory_audit (inventory_id, old_quantity, new_quantity, changed_by)
        VALUES (NEW.inventory_id, OLD.quantity_available, NEW.quantity_available, CURRENT_USER());
    END IF;
END$$

DELIMITER ;

-- ------------------------------------------------------------
-- VERIFICATION (everything is rolled back, no seed data is changed)
-- ------------------------------------------------------------
SHOW TRIGGERS FROM ecommerce_adbms;

START TRANSACTION;
    -- (a) add a line to pending order 2: total must become 4500 + 1800 = 6300.00
    INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES (2, 2, 1, 1800.00);
    SELECT order_id, total_amount AS total_after_insert FROM orders WHERE order_id = 2;

    -- (b) a completed payment covering the total must flip the order to 'paid'
    INSERT INTO payments (order_id, payment_method, payment_status, amount, paid_at)
    VALUES (2, 'card', 'completed', 6300.00, NOW());
    SELECT order_id, order_status AS status_after_payment FROM orders WHERE order_id = 2;

    -- (c) stock change is audited
    UPDATE inventory SET quantity_available = quantity_available - 1 WHERE inventory_id = 1;
    SELECT inventory_id, old_quantity, new_quantity, changed_by FROM inventory_audit ORDER BY audit_id DESC LIMIT 1;
ROLLBACK;

-- (d) the guard trigger: deactivate-and-order test is done in the rolled-back block above only
--     if you want to see error 1644 run:
--       UPDATE products SET is_active = FALSE WHERE product_id = 4;
--       INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES (2, 4, 1, 2900.00);
--       -- ERROR 1644 (45000): Cannot order an inactive product
--       UPDATE products SET is_active = TRUE WHERE product_id = 4;

SELECT order_id, order_status, total_amount FROM orders ORDER BY order_id;  -- unchanged: 76800.00 / 4500.00
SELECT COUNT(*) AS audit_rows_after_rollback FROM inventory_audit;          -- 0: audit rolled back with the transaction
