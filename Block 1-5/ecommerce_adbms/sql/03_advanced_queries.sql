-- ============================================================
-- BLOCK 2 / MILESTONE 2  (Weeks 4-5)  Advanced SQL
-- File: 03_advanced_queries.sql
-- Covers the A1 requirement "Advanced SQL (joins, nested queries, aggregation)".
-- Each query has a relational-algebra note (Week 5: Formal Query Languages).
-- Notation: pi = projection, sigma = selection, |x| = join, gamma = grouping/aggregation
-- NOTE: runs against the schema as created by 01 (before the Block 3 migration),
--       and does not touch addresses.city / addresses.country.
-- ============================================================
USE ecommerce_adbms;

-- ------------------------------------------------------------
-- A. JOINS
-- ------------------------------------------------------------

-- A1. INNER JOIN across four tables: full order-line detail
-- RA: pi(users |x| orders |x| order_items |x| products)
SELECT u.full_name, o.order_id, o.order_status,
       p.sku, p.name AS product, oi.quantity, oi.unit_price,
       oi.quantity * oi.unit_price AS line_total
FROM users u
JOIN orders o       ON o.user_id    = u.user_id
JOIN order_items oi ON oi.order_id  = o.order_id
JOIN products p     ON p.product_id = oi.product_id
ORDER BY o.order_id, oi.order_item_id;

-- A2. LEFT JOIN: every product, including products that never sold
SELECT p.product_id, p.sku, p.name, COALESCE(SUM(oi.quantity), 0) AS units_sold
FROM products p
LEFT JOIN order_items oi ON oi.product_id = p.product_id
GROUP BY p.product_id, p.sku, p.name
ORDER BY units_sold DESC, p.product_id;

-- A3. SELF JOIN: category with the name of its parent
SELECT c.category_id, c.name AS category, parent.name AS parent_category
FROM categories c
LEFT JOIN categories parent ON parent.category_id = c.parent_category_id
ORDER BY c.category_id;

-- A4. ANTI-JOIN (LEFT JOIN ... IS NULL): users who never placed an order
SELECT u.user_id, u.full_name, u.role
FROM users u
LEFT JOIN orders o ON o.user_id = u.user_id
WHERE o.order_id IS NULL;

-- A5. Product + category + stock per warehouse
SELECT p.sku, p.name, c.name AS category, i.warehouse_code, i.quantity_available
FROM products p
JOIN categories c ON c.category_id = p.category_id
JOIN inventory  i ON i.product_id  = p.product_id
ORDER BY p.sku, i.warehouse_code;

-- ------------------------------------------------------------
-- B. NESTED QUERIES (subqueries)
-- ------------------------------------------------------------

-- B1. Scalar subquery: products priced above the catalogue average
-- RA: sigma[base_price > avg](products)
SELECT product_id, name, base_price
FROM products
WHERE base_price > (SELECT AVG(base_price) FROM products);

-- B2. IN subquery: customers who bought anything in the 'Laptops & Accessories' category
SELECT u.user_id, u.full_name
FROM users u
WHERE u.user_id IN (
    SELECT o.user_id
    FROM orders o
    JOIN order_items oi ON oi.order_id = o.order_id
    JOIN products p     ON p.product_id = oi.product_id
    JOIN categories c   ON c.category_id = p.category_id
    WHERE c.name = 'Laptops & Accessories'
);

-- B3. NOT EXISTS: users with no orders (same answer as A4, different plan shape)
-- Prefer NOT EXISTS over NOT IN: NOT IN returns no rows at all if the subquery
-- yields a single NULL (three-valued logic).
SELECT u.user_id, u.full_name
FROM users u
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.user_id);

-- B4. CORRELATED subquery: products priced above the average of THEIR OWN category
SELECT p.product_id, p.name, p.category_id, p.base_price
FROM products p
WHERE p.base_price > (
    SELECT AVG(p2.base_price) FROM products p2 WHERE p2.category_id = p.category_id
);

-- B5. Derived table: spend per customer, then filter on the aggregate
SELECT s.user_id, s.full_name, s.total_spent
FROM (
    SELECT u.user_id, u.full_name, SUM(o.total_amount) AS total_spent
    FROM users u
    JOIN orders o ON o.user_id = u.user_id
    WHERE o.order_status <> 'cancelled'
    GROUP BY u.user_id, u.full_name
) AS s
WHERE s.total_spent > 5000
ORDER BY s.total_spent DESC;

-- ------------------------------------------------------------
-- C. AGGREGATION
-- ------------------------------------------------------------

-- C1. GROUP BY + HAVING: customers with at least one order and their spend
-- RA: gamma[user_id; COUNT(order_id), SUM(total_amount)](orders), then sigma[count >= 1]
SELECT o.user_id, COUNT(*) AS orders_placed, SUM(o.total_amount) AS total_spent
FROM orders o
GROUP BY o.user_id
HAVING COUNT(*) >= 1
ORDER BY total_spent DESC;

-- C2. Revenue per category with a grand total row (WITH ROLLUP)
SELECT c.name AS category, SUM(oi.quantity * oi.unit_price) AS revenue
FROM order_items oi
JOIN products p   ON p.product_id  = oi.product_id
JOIN categories c ON c.category_id = p.category_id
GROUP BY c.name WITH ROLLUP;

-- C3. Total stock per product across all warehouses
SELECT p.sku, p.name, SUM(i.quantity_available) AS total_stock,
       COUNT(*) AS warehouses_stocking
FROM products p
JOIN inventory i ON i.product_id = p.product_id
GROUP BY p.sku, p.name
ORDER BY total_stock DESC;

-- C4. Window functions: running total and rank of each order inside a customer
SELECT user_id, order_id, order_date, total_amount,
       SUM(total_amount) OVER (PARTITION BY user_id ORDER BY order_date, order_id) AS running_total,
       RANK() OVER (PARTITION BY user_id ORDER BY total_amount DESC)              AS rank_in_customer
FROM orders;

-- C5. Recursive CTE: walk the category hierarchy (adjacency list)
WITH RECURSIVE cat_tree AS (
    SELECT category_id, name, parent_category_id, 0 AS depth,
           CAST(name AS CHAR(500)) AS path
    FROM categories
    WHERE parent_category_id IS NULL
    UNION ALL
    SELECT c.category_id, c.name, c.parent_category_id, t.depth + 1,
           CONCAT(t.path, ' > ', c.name)
    FROM categories c
    JOIN cat_tree t ON c.parent_category_id = t.category_id
)
SELECT category_id, name, depth, path FROM cat_tree ORDER BY path;

-- ------------------------------------------------------------
-- D. CORRECTNESS / EFFICIENCY NOTES (A1: "query correctness and efficiency")
-- ------------------------------------------------------------
-- D1. Semantically equivalent forms of "customers who have an order":
--     IN-subquery, EXISTS and JOIN+DISTINCT. MySQL 8 rewrites IN/EXISTS to a
--     semi-join, so the plans are normally the same; compare them yourself:
EXPLAIN SELECT u.user_id FROM users u WHERE u.user_id IN (SELECT o.user_id FROM orders o);
EXPLAIN SELECT u.user_id FROM users u WHERE EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.user_id);
EXPLAIN SELECT DISTINCT u.user_id FROM users u JOIN orders o ON o.user_id = u.user_id;

-- D2. Correctness trap: join fan-out. Summing payments after joining BOTH
--     order_items and payments counts each payment once per order line.
--     Order 1 has 2 lines and 1 payment of 76800.00:
SELECT o.order_id, SUM(pay.amount) AS WRONG_amount_paid           -- 153600.00 (double counted)
FROM orders o
JOIN order_items oi ON oi.order_id = o.order_id
JOIN payments pay   ON pay.order_id = o.order_id
WHERE o.order_id = 1
GROUP BY o.order_id;

SELECT o.order_id,                                                 -- 76800.00 (correct)
       (SELECT SUM(amount) FROM payments p WHERE p.order_id = o.order_id) AS correct_amount_paid
FROM orders o
WHERE o.order_id = 1;
