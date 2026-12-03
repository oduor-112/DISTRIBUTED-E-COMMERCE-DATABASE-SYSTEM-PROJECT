-- ============================================================
-- BLOCK 2 / MILESTONE 2  (Weeks 4-5)  Views and stored procedures
-- File: 04_views_and_procedures.sql
--
-- Fixes vs. the previous version:
--  1. The old vw_customer_order_summary joined order_items AND payments in one
--     GROUP BY. Every payment row was repeated once per order line, so
--     amount_paid was inflated (order 1: 153600.00 instead of 76800.00), and
--     SUM(DISTINCT quantity) collapsed equal quantities (order 1: 1 unit
--     instead of 2). The view now pre-aggregates each child table separately.
--  2. The old script discovered column names at run time with PREPARE/EXECUTE
--     'to adapt to your schema'. The schema is fixed and known, so the view is
--     now plain, readable SQL (no black-box dynamic SQL).
-- ============================================================
USE ecommerce_adbms;

-- ------------------------------------------------------------
-- 1. VIEW: per-order customer summary
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_customer_order_summary AS
SELECT
    u.user_id,
    u.full_name,
    u.email,
    o.order_id,
    o.order_status,
    o.order_date,
    o.total_amount,
    COALESCE(li.line_item_count, 0)   AS line_item_count,
    COALESCE(li.total_units, 0)       AS total_units_ordered,
    COALESCE(pm.amount_paid, 0.00)    AS amount_paid
FROM users u
JOIN orders o ON o.user_id = u.user_id
LEFT JOIN (
    SELECT order_id, COUNT(*) AS line_item_count, SUM(quantity) AS total_units
    FROM order_items
    GROUP BY order_id
) li ON li.order_id = o.order_id
LEFT JOIN (
    SELECT order_id, SUM(amount) AS amount_paid
    FROM payments
    WHERE payment_status = 'completed'
    GROUP BY order_id
) pm ON pm.order_id = o.order_id;

-- ------------------------------------------------------------
-- 2. VIEW: stock status per warehouse row
-- (redefined with warehouse name/city in 06_normalization.sql)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_warehouse_stock_status AS
SELECT
    i.inventory_id,
    i.warehouse_code,
    p.product_id,
    p.sku,
    p.name AS product_name,
    c.name AS category_name,
    p.base_price,
    i.quantity_available,
    i.reorder_level,
    CASE
        WHEN i.quantity_available = 0                    THEN 'OUT_OF_STOCK'
        WHEN i.quantity_available <= i.reorder_level     THEN 'LOW_STOCK'
        ELSE 'HEALTHY'
    END AS stock_health
FROM inventory i
JOIN products p        ON p.product_id  = i.product_id
LEFT JOIN categories c ON c.category_id = p.category_id;

-- ------------------------------------------------------------
-- 3. VIEW: sales per product (cancelled orders excluded)
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_product_sales AS
SELECT
    p.product_id,
    p.sku,
    p.name AS product_name,
    c.name AS category_name,
    COALESCE(SUM(oi.quantity), 0)                  AS units_sold,
    COALESCE(SUM(oi.quantity * oi.unit_price), 0)  AS revenue
FROM products p
JOIN categories c ON c.category_id = p.category_id
LEFT JOIN (order_items oi
           JOIN orders o ON o.order_id = oi.order_id AND o.order_status <> 'cancelled')
       ON oi.product_id = p.product_id
GROUP BY p.product_id, p.sku, p.name, c.name;

-- ------------------------------------------------------------
-- 4. STORED PROCEDURES
-- ------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_get_user_order_history;
DROP PROCEDURE IF EXISTS sp_get_order_details;
DROP PROCEDURE IF EXISTS sp_restock_product;

DELIMITER $$

-- 4.1 Order history for one customer, newest first
CREATE PROCEDURE sp_get_user_order_history(IN p_user_id BIGINT UNSIGNED)
BEGIN
    SELECT order_id, order_status, total_amount, amount_paid,
           line_item_count, total_units_ordered, order_date
    FROM vw_customer_order_summary
    WHERE user_id = p_user_id
    ORDER BY order_date DESC, order_id DESC;
END$$

-- 4.2 One order: header result set + line-item result set
CREATE PROCEDURE sp_get_order_details(IN p_order_id BIGINT UNSIGNED)
BEGIN
    SELECT order_id, full_name, email, order_status, order_date,
           total_amount, amount_paid
    FROM vw_customer_order_summary
    WHERE order_id = p_order_id;

    SELECT oi.order_item_id, p.sku, p.name AS product, oi.quantity,
           oi.unit_price, oi.quantity * oi.unit_price AS line_total
    FROM order_items oi
    JOIN products p ON p.product_id = oi.product_id
    WHERE oi.order_id = p_order_id
    ORDER BY oi.order_item_id;
END$$

-- 4.3 Restock (insert-or-add) with input validation
CREATE PROCEDURE sp_restock_product(
    IN p_product_id     BIGINT UNSIGNED,
    IN p_warehouse_code VARCHAR(40),
    IN p_quantity       INT
)
BEGIN
    IF p_quantity IS NULL OR p_quantity < 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Restock quantity must be at least 1';
    END IF;

    INSERT INTO inventory (product_id, warehouse_code, quantity_available)
    VALUES (p_product_id, p_warehouse_code, p_quantity)
    ON DUPLICATE KEY UPDATE quantity_available = quantity_available + VALUES(quantity_available);

    SELECT inventory_id, product_id, warehouse_code, quantity_available
    FROM inventory
    WHERE product_id = p_product_id AND warehouse_code = p_warehouse_code;
END$$

DELIMITER ;

-- ------------------------------------------------------------
-- 5. VERIFICATION
-- ------------------------------------------------------------
-- expect order 1: line_item_count 2, total_units_ordered 2, amount_paid 76800.00
-- expect order 2: line_item_count 1, total_units_ordered 1, amount_paid 0.00 (payment still pending)
SELECT * FROM vw_customer_order_summary ORDER BY order_id;
SELECT * FROM vw_warehouse_stock_status ORDER BY warehouse_code, product_name;
SELECT * FROM vw_product_sales ORDER BY revenue DESC;
CALL sp_get_user_order_history(1);
CALL sp_get_order_details(1);
