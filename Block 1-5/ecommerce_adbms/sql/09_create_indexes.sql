-- ============================================================
-- BLOCK 4 / MILESTONE 4  (Weeks 11-12)  Index design
-- File: 09_create_indexes.sql
--
-- Fixes vs. the previous 03_indexes_and_tuning.sql:
--   * it referenced orders.status / orders.ordered_at, which do not exist (real
--     columns: order_status, order_date). Both the EXPLAIN statements and
--     CREATE INDEX idx_orders_user_ordered_at would have FAILED (errors 1054/1072).
--   * it tuned a 4-row database, where the optimiser always scans, so the
--     before/after EXPLAINs could not show any benefit. Run 07_bulk_data.sql first.
--   * idx_payments_order_status (order_id, payment_status, paid_at) was dropped:
--     payments.order_id already has the foreign-key index, an order has only a
--     handful of payments, so the wider index adds write cost and no read benefit.
--   * the 'low stock' index was replaced: 'quantity_available <= reorder_level'
--     compares two columns, which no B-tree can use as a range.
--
-- Rules used to choose every column order
--   1. equality columns first, then the range / ORDER BY column last
--   2. the column order must match how the query filters and sorts
--   3. add a trailing column only when it makes the index COVERING for a hot query
--   4. every index is paid for on each INSERT/UPDATE/DELETE and in disk space
-- ============================================================
USE ecommerce_adbms;

-- Q1: WHERE user_id = ? ORDER BY order_date DESC LIMIT n
--     equality column, then the sort column in the same direction: no filesort.
--     Also makes the FK index on user_id redundant (MySQL may drop that implicit index).
CREATE INDEX idx_orders_user_date
    ON orders (user_id, order_date DESC);

-- Q2 / Q6: WHERE order_status [= | IN (...)] AND order_date BETWEEN ...
--     status has only 5 values so it is poor ALONE, but as the leading equality
--     column it narrows the range scan on order_date to a small slice.
CREATE INDEX idx_orders_status_date
    ON orders (order_status, order_date);

-- Q3: WHERE category_id = ? AND is_active = ? ORDER BY base_price LIMIT n
--     two equalities then the sort column: rows come out already ordered.
CREATE INDEX idx_products_cat_active_price
    ON products (category_id, is_active, base_price);

-- Q4: WHERE warehouse_code = ? AND quantity_available = 0  (selects product_id)
--     product_id last => covering index, the table itself is never touched.
CREATE INDEX idx_inventory_wh_qty_product
    ON inventory (warehouse_code, quantity_available, product_id);

-- Q5: WHERE payment_status = ? AND paid_at BETWEEN ...
CREATE INDEX idx_payments_status_paid
    ON payments (payment_status, paid_at);

-- Used by 10_rewrites_and_hash.sql (prefix LIKE and full-text search)
CREATE INDEX idx_products_name ON products (name);
CREATE FULLTEXT INDEX ft_products_name ON products (name);

ANALYZE TABLE orders, products, inventory, payments;

-- Result: list the indexes that exist now
SELECT TABLE_NAME, INDEX_NAME, GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) AS index_columns, INDEX_TYPE
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = 'ecommerce_adbms'
  AND TABLE_NAME IN ('orders', 'products', 'inventory', 'payments')
GROUP BY TABLE_NAME, INDEX_NAME, INDEX_TYPE
ORDER BY TABLE_NAME, INDEX_NAME;

-- ------------------------------------------------------------
-- Safe-drop technique (MySQL 8 invisible indexes): hide an index from the
-- optimiser to test what happens without it, WITHOUT dropping/rebuilding it.
-- ------------------------------------------------------------
-- ALTER TABLE orders ALTER INDEX idx_orders_status_date INVISIBLE;
-- EXPLAIN SELECT ...;                      -- plan without the index
-- ALTER TABLE orders ALTER INDEX idx_orders_status_date VISIBLE;
