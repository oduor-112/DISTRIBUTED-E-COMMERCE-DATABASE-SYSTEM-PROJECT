-- ============================================================
-- BLOCK 4 / MILESTONE 4  (Weeks 11-12)  Query-plan analysis
-- File: 08_workload_explain.sql
--
-- RUN THIS FILE TWICE: once BEFORE 09_create_indexes.sql (baseline) and once
-- AFTER it. Save both outputs (e.g. with `tee results/explain_before.txt`) and
-- compare. Same queries, same data, only the indexes differ.
--
-- For every query:
--   EXPLAIN          -> chosen access path (type, key, rows, Extra)
--   EXPLAIN ANALYZE  -> executes the query and reports ACTUAL time and rows
--                       per plan node (MySQL 8.0.18+)
-- What to read in the output
--   type     ALL = full table scan | ref / range = index used | index = full index scan
--   key      index actually chosen
--   rows     optimiser's estimate of rows examined
--   Extra    'Using filesort' = extra sort pass | 'Using index' = covering index
--            (no table lookup) | 'Using temporary' = temp table
-- ============================================================
USE ecommerce_adbms;

-- Statistics: make information_schema reflect the current state, not a 24h cache
SET SESSION information_schema_stats_expiry = 0;

-- ------------------------------------------------------------
-- 0. Physical design snapshot
-- ------------------------------------------------------------
-- 0a. Indexes that exist right now
SELECT TABLE_NAME, INDEX_NAME, NON_UNIQUE, SEQ_IN_INDEX, COLUMN_NAME, COLLATION AS sort_dir, INDEX_TYPE
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = 'ecommerce_adbms'
  AND TABLE_NAME IN ('orders', 'order_items', 'products', 'inventory', 'payments')
ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX;

-- 0b. Storage: data pages vs index pages (the COST side of indexing)
SELECT TABLE_NAME, TABLE_ROWS,
       ROUND(DATA_LENGTH  / 1048576, 2) AS data_mb,
       ROUND(INDEX_LENGTH / 1048576, 2) AS index_mb
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = 'ecommerce_adbms' AND TABLE_TYPE = 'BASE TABLE'
ORDER BY DATA_LENGTH DESC;

-- 0c. Selectivity of candidate columns: distinct values / rows.
--     Close to 1.0 = good index column, close to 0 = poor on its own.
SELECT 'orders.user_id'      AS candidate, COUNT(DISTINCT user_id)      / COUNT(*) AS selectivity FROM orders
UNION ALL SELECT 'orders.order_status',    COUNT(DISTINCT order_status)  / COUNT(*) FROM orders
UNION ALL SELECT 'orders.order_date',      COUNT(DISTINCT order_date)    / COUNT(*) FROM orders
UNION ALL SELECT 'payments.payment_status',COUNT(DISTINCT payment_status)/ COUNT(*) FROM payments
UNION ALL SELECT 'products.category_id',   COUNT(DISTINCT category_id)   / COUNT(*) FROM products
UNION ALL SELECT 'inventory.warehouse_code',COUNT(DISTINCT warehouse_code)/COUNT(*) FROM inventory;

-- ------------------------------------------------------------
-- Q1  Customer order history (hot path of the CLI / sp_get_user_order_history)
--     equality on user_id + ORDER BY order_date DESC LIMIT
-- ------------------------------------------------------------
SELECT '=== Q1 order history ===' AS query_marker;
EXPLAIN
SELECT order_id, order_status, total_amount, order_date
FROM orders
WHERE user_id = 1500
ORDER BY order_date DESC
LIMIT 20;

EXPLAIN ANALYZE
SELECT order_id, order_status, total_amount, order_date
FROM orders
WHERE user_id = 1500
ORDER BY order_date DESC
LIMIT 20;

-- ------------------------------------------------------------
-- Q2  Monthly revenue by status: equality + range
-- ------------------------------------------------------------
SELECT '=== Q2 monthly paid orders ===' AS query_marker;
EXPLAIN
SELECT COUNT(*) AS orders_paid, SUM(total_amount) AS revenue
FROM orders
WHERE order_status = 'paid'
  AND order_date >= '2026-01-01' AND order_date < '2026-02-01';

EXPLAIN ANALYZE
SELECT COUNT(*) AS orders_paid, SUM(total_amount) AS revenue
FROM orders
WHERE order_status = 'paid'
  AND order_date >= '2026-01-01' AND order_date < '2026-02-01';

-- ------------------------------------------------------------
-- Q3  Catalogue browse: category filter, active only, cheapest first
-- ------------------------------------------------------------
SELECT '=== Q3 catalogue browse ===' AS query_marker;
EXPLAIN
SELECT product_id, sku, name, base_price
FROM products
WHERE category_id = 3 AND is_active = TRUE
ORDER BY base_price
LIMIT 20;

EXPLAIN ANALYZE
SELECT product_id, sku, name, base_price
FROM products
WHERE category_id = 3 AND is_active = TRUE
ORDER BY base_price
LIMIT 20;

-- ------------------------------------------------------------
-- Q4  Out-of-stock list for one warehouse
-- ------------------------------------------------------------
SELECT '=== Q4 out of stock ===' AS query_marker;
EXPLAIN
SELECT product_id, quantity_available
FROM inventory
WHERE warehouse_code = 'WH-NBO-01' AND quantity_available = 0;

EXPLAIN ANALYZE
SELECT product_id, quantity_available
FROM inventory
WHERE warehouse_code = 'WH-NBO-01' AND quantity_available = 0;

-- ------------------------------------------------------------
-- Q5  Completed payments in a month grouped by method
-- ------------------------------------------------------------
SELECT '=== Q5 payments report ===' AS query_marker;
EXPLAIN
SELECT payment_method, COUNT(*) AS payments, SUM(amount) AS amount
FROM payments
WHERE payment_status = 'completed'
  AND paid_at >= '2026-03-01' AND paid_at < '2026-04-01'
GROUP BY payment_method;

EXPLAIN ANALYZE
SELECT payment_method, COUNT(*) AS payments, SUM(amount) AS amount
FROM payments
WHERE payment_status = 'completed'
  AND paid_at >= '2026-03-01' AND paid_at < '2026-04-01'
GROUP BY payment_method;

-- ------------------------------------------------------------
-- Q6  Top 10 products by revenue in a month (3-table join + aggregation)
-- ------------------------------------------------------------
SELECT '=== Q6 top products ===' AS query_marker;
EXPLAIN
SELECT p.product_id, p.name, SUM(oi.quantity * oi.unit_price) AS revenue
FROM orders o
JOIN order_items oi ON oi.order_id   = o.order_id
JOIN products p     ON p.product_id  = oi.product_id
WHERE o.order_status IN ('paid', 'shipped', 'delivered')
  AND o.order_date >= '2026-03-01' AND o.order_date < '2026-04-01'
GROUP BY p.product_id, p.name
ORDER BY revenue DESC
LIMIT 10;

EXPLAIN ANALYZE
SELECT p.product_id, p.name, SUM(oi.quantity * oi.unit_price) AS revenue
FROM orders o
JOIN order_items oi ON oi.order_id   = o.order_id
JOIN products p     ON p.product_id  = oi.product_id
WHERE o.order_status IN ('paid', 'shipped', 'delivered')
  AND o.order_date >= '2026-03-01' AND o.order_date < '2026-04-01'
GROUP BY p.product_id, p.name
ORDER BY revenue DESC
LIMIT 10;
