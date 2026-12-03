-- ============================================================
-- BLOCK 4 / MILESTONE 4  (Weeks 11-12)  Query rewriting + hashing
-- File: 10_rewrites_and_hash.sql
-- Run AFTER 09_create_indexes.sql. An index cannot help a query that is
-- written so the optimiser cannot use it ("non-sargable" predicates).
-- ============================================================
USE ecommerce_adbms;

-- ------------------------------------------------------------
-- R1. Function wrapped around the indexed column
-- ------------------------------------------------------------
-- BAD: YEAR()/MONTH() must be evaluated for every row, so idx_orders_status_date
-- cannot be used for the date part: expect type=ALL or a full index scan.
EXPLAIN
SELECT COUNT(*) FROM orders
WHERE YEAR(order_date) = 2026 AND MONTH(order_date) = 3;

-- GOOD: same rows, written as a half-open range on the bare column
EXPLAIN
SELECT COUNT(*) FROM orders
WHERE order_date >= '2026-03-01' AND order_date < '2026-04-01';

-- ------------------------------------------------------------
-- R2. Text search: leading wildcard vs prefix vs full-text index
-- ------------------------------------------------------------
-- BAD: a leading % defeats a B-tree (it is sorted from the first character)
EXPLAIN SELECT product_id, name FROM products WHERE name LIKE '%Laptop%';

-- GOOD when the user types the beginning of the name: range scan on idx_products_name
EXPLAIN SELECT product_id, name FROM products WHERE name LIKE '14-inch%';

-- GOOD for 'contains word' searches: inverted full-text index
EXPLAIN SELECT product_id, name FROM products
WHERE MATCH(name) AGAINST('Laptop' IN NATURAL LANGUAGE MODE);

-- ------------------------------------------------------------
-- R3. Equivalent subquery rewrites (compare the three plans)
-- ------------------------------------------------------------
EXPLAIN SELECT u.user_id, u.full_name FROM users u
WHERE u.user_id IN (SELECT o.user_id FROM orders o
                    WHERE o.order_status = 'delivered' AND o.order_date >= '2026-06-01');

EXPLAIN SELECT u.user_id, u.full_name FROM users u
WHERE EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.user_id
              AND o.order_status = 'delivered' AND o.order_date >= '2026-06-01');

EXPLAIN SELECT DISTINCT u.user_id, u.full_name FROM users u
JOIN orders o ON o.user_id = u.user_id
WHERE o.order_status = 'delivered' AND o.order_date >= '2026-06-01';

-- ------------------------------------------------------------
-- R4. Covering index: SELECT only what the index contains
-- ------------------------------------------------------------
-- 'Using index' in Extra => answered from the index alone, no row lookup
EXPLAIN SELECT order_id, order_date FROM orders WHERE user_id = 1500 ORDER BY order_date DESC;
-- adding total_amount (not in the index) forces a lookup of each row
EXPLAIN SELECT order_id, order_date, total_amount FROM orders WHERE user_id = 1500 ORDER BY order_date DESC;

-- ------------------------------------------------------------
-- H. HASH vs B-TREE (A1: "Indexing strategies (B-Trees, hashing)")
-- InnoDB does NOT let you create a user-defined hash index: USING HASH is
-- accepted but silently built as a B-tree. Hash indexes exist in the MEMORY
-- engine, so the demonstration uses two MEMORY tables with identical data.
-- InnoDB's own adaptive hash index is built automatically and is not controlled
-- per query: see SHOW VARIABLES LIKE 'innodb_adaptive_hash_index'.
-- ------------------------------------------------------------
DROP TABLE IF EXISTS demo_sku_hash;
DROP TABLE IF EXISTS demo_sku_btree;

CREATE TABLE demo_sku_hash (
    sku VARCHAR(60) NOT NULL, name VARCHAR(160), base_price DECIMAL(12,2),
    INDEX idx_sku USING HASH (sku)
) ENGINE=MEMORY;

CREATE TABLE demo_sku_btree (
    sku VARCHAR(60) NOT NULL, name VARCHAR(160), base_price DECIMAL(12,2),
    INDEX idx_sku USING BTREE (sku)
) ENGINE=MEMORY;

INSERT INTO demo_sku_hash  SELECT sku, name, base_price FROM products;
INSERT INTO demo_sku_btree SELECT sku, name, base_price FROM products;

-- Equality: both use their index (hash = O(1) bucket lookup, B-tree = O(log n))
EXPLAIN SELECT * FROM demo_sku_hash  WHERE sku = 'SKU-GEN-00500';
EXPLAIN SELECT * FROM demo_sku_btree WHERE sku = 'SKU-GEN-00500';

-- Range: only the B-tree can use its index (a hash destroys key order).
-- Expect type=ALL on the hash table and type=range on the B-tree table.
EXPLAIN SELECT * FROM demo_sku_hash  WHERE sku BETWEEN 'SKU-GEN-00100' AND 'SKU-GEN-00200';
EXPLAIN SELECT * FROM demo_sku_btree WHERE sku BETWEEN 'SKU-GEN-00100' AND 'SKU-GEN-00200';

-- ORDER BY: a B-tree returns rows in key order, a hash index cannot
EXPLAIN SELECT sku FROM demo_sku_hash  ORDER BY sku LIMIT 5;
EXPLAIN SELECT sku FROM demo_sku_btree ORDER BY sku LIMIT 5;

SHOW VARIABLES LIKE 'innodb_adaptive_hash_index';

DROP TABLE demo_sku_hash;
DROP TABLE demo_sku_btree;
