-- ============================================================
-- BLOCK 4 / MILESTONE 4  (Weeks 11-12)  Bulk test data
-- File: 07_bulk_data.sql
-- Why: with 4 users and 2 orders MySQL always picks a full table scan (it is
-- the cheapest plan), so EXPLAIN before/after an index would look identical.
-- Index and optimiser behaviour only becomes visible on realistic volumes.
--
-- Generated (deterministic, no RAND(), so every run gives the same data):
--   10,000 users (+10,000 addresses) | 1,000 products | 2,000 inventory rows
--   100,000 orders | ~166,000 order lines | 100,000 payments
-- Order dates span 2025-01-01 .. ~2026-08-24.
-- Generated ids start at 1001 so they never collide with the hand-made seed rows.
--
-- Run AFTER 06_normalization.sql (uses addresses.city_id, warehouses).
-- Runtime: roughly 1-3 minutes on a laptop.
--
-- Loading strategy: the order/payment triggers are dropped during the load
-- (otherwise ~270,000 trigger executions would recompute totals row by row),
-- totals are computed once with a set-based UPDATE, then 05_triggers.sql is
-- sourced again to restore them. Run from the PROJECT ROOT so SOURCE finds
-- the relative path.
-- ============================================================
USE ecommerce_adbms;

SET SESSION cte_max_recursion_depth = 200000;   -- default is 1000

DROP TRIGGER IF EXISTS trg_order_items_bi;
DROP TRIGGER IF EXISTS trg_order_items_ai;
DROP TRIGGER IF EXISTS trg_order_items_au;
DROP TRIGGER IF EXISTS trg_order_items_ad;
DROP TRIGGER IF EXISTS trg_payments_ai;
DROP TRIGGER IF EXISTS trg_payments_au;

-- 1. Helper numbers table 1..100000 ---------------------------------------
DROP TABLE IF EXISTS tmp_numbers;
CREATE TABLE tmp_numbers (n INT UNSIGNED NOT NULL PRIMARY KEY) ENGINE=InnoDB;

INSERT INTO tmp_numbers
WITH RECURSIVE s(n) AS (
    SELECT 1
    UNION ALL
    SELECT n + 1 FROM s WHERE n < 100000
)
SELECT n FROM s;

-- 2. Users (ids 1001..11000) and one default address each ----------------
INSERT INTO users (user_id, full_name, email, role, created_at)
SELECT 1000 + n,
       CONCAT('Test User ', n),
       CONCAT('user', n, '@example.test'),
       IF(MOD(n, 50) = 0, 'seller', 'customer'),
       TIMESTAMP('2025-01-01 00:00:00') + INTERVAL MOD(n * 97, 31536000) SECOND
FROM tmp_numbers
WHERE n <= 10000;

-- city_id 1..3 = Nairobi, Mombasa, Nakuru (created by 06_normalization.sql)
INSERT INTO addresses (user_id, street, city_id, is_default)
SELECT u.user_id, CONCAT(MOD(u.user_id, 300) + 1, ' Test Street'), 1 + MOD(u.user_id, 3), TRUE
FROM users u
WHERE u.user_id > 1000;

-- 3. Products (ids 1001..2000), 10% inactive -----------------------------
INSERT INTO products (product_id, category_id, sku, name, base_price, is_active)
SELECT 1000 + n,
       1 + MOD(n, 4),
       CONCAT('SKU-GEN-', LPAD(n, 5, '0')),
       CONCAT('Generated Product ', n),
       100 + MOD(n * 37, 5000) * 10,
       MOD(n, 10) <> 0
FROM tmp_numbers
WHERE n <= 1000;

-- 4. Inventory: every generated product in both warehouses ----------------
INSERT INTO inventory (product_id, warehouse_code, quantity_available, reorder_level)
SELECT p.product_id, w.warehouse_code,
       MOD(p.product_id * 17 + w.k * 31, 500),
       5 + MOD(p.product_id, 20)
FROM products p
CROSS JOIN (SELECT 'WH-NBO-01' AS warehouse_code, 1 AS k
            UNION ALL
            SELECT 'WH-MBA-01', 2) w
WHERE p.product_id > 1000;

-- 5. Orders (ids 1001..101000) ---------------------------------------------
-- user  = 1001 + MOD(n*7919, 10000): 7919 is prime, coprime with 10000 => every user gets ~10 orders
-- Shipping address = that user's default address (satisfies the composite FK from Block 3).
INSERT INTO orders (order_id, user_id, shipping_address_id, order_status, order_date, total_amount)
SELECT 1000 + t.n,
       a.user_id,
       a.address_id,
       ELT(1 + MOD(t.n, 6), 'delivered', 'delivered', 'shipped', 'paid', 'pending', 'cancelled'),
       TIMESTAMP('2025-01-01 00:00:00') + INTERVAL MOD(t.n * 7907, 51840000) SECOND,
       0.00
FROM tmp_numbers t
JOIN addresses a ON a.user_id = 1001 + MOD(t.n * 7919, 10000) AND a.is_default = TRUE;

-- 6. Order lines. Line 1 for every order, line 2 for two orders out of three.
-- The two product formulas can never collide: 13n = 29n+7 (mod 1000) has no solution.
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT 1000 + t.n, p.product_id, 1 + MOD(t.n, 3), p.base_price
FROM tmp_numbers t
JOIN products p ON p.product_id = 1001 + MOD(t.n * 13, 1000);

INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT 1000 + t.n, p.product_id, 1 + MOD(t.n, 2), p.base_price
FROM tmp_numbers t
JOIN products p ON p.product_id = 1001 + MOD(t.n * 29 + 7, 1000)
WHERE MOD(t.n, 3) <> 0;

-- 7. Totals, set-based (replaces the per-row trigger) -----------------------
UPDATE orders o
JOIN (SELECT order_id, SUM(quantity * unit_price) AS t
      FROM order_items
      WHERE order_id > 1000
      GROUP BY order_id) x ON x.order_id = o.order_id
SET o.total_amount = x.t;

-- 8. Payments: one per generated order, consistent with the order status ------
INSERT INTO payments (order_id, payment_method, payment_status, amount, paid_at)
SELECT o.order_id,
       CASE o.order_status
           WHEN 'pending' THEN 'cash_on_delivery'
           ELSE ELT(1 + MOD(o.order_id, 3), 'card', 'mobile_money', 'bank_transfer')
       END,
       CASE o.order_status
           WHEN 'pending'   THEN 'pending'
           WHEN 'cancelled' THEN 'refunded'
           ELSE 'completed'
       END,
       o.total_amount,
       CASE o.order_status
           WHEN 'pending' THEN NULL
           ELSE o.order_date + INTERVAL 5 MINUTE
       END
FROM orders o
WHERE o.order_id > 1000;

-- 9. Clean up, restore triggers, refresh optimiser statistics ---------------
DROP TABLE tmp_numbers;

SOURCE sql/05_triggers.sql;

ANALYZE TABLE users, addresses, categories, products, inventory, orders, order_items, payments;

-- 10. Verification -----------------------------------------------------------
SELECT 'users' AS tbl, COUNT(*) AS row_count FROM users
UNION ALL SELECT 'addresses',   COUNT(*) FROM addresses
UNION ALL SELECT 'products',    COUNT(*) FROM products
UNION ALL SELECT 'inventory',   COUNT(*) FROM inventory
UNION ALL SELECT 'orders',      COUNT(*) FROM orders
UNION ALL SELECT 'order_items', COUNT(*) FROM order_items
UNION ALL SELECT 'payments',    COUNT(*) FROM payments;

-- totals must agree with lines. Expect 0.
SELECT COUNT(*) AS inconsistent_orders_expect_0
FROM orders o
JOIN (SELECT order_id, SUM(quantity * unit_price) AS t FROM order_items GROUP BY order_id) x
  ON x.order_id = o.order_id
WHERE o.total_amount <> x.t;

SELECT order_status, COUNT(*) AS orders FROM orders GROUP BY order_status;
