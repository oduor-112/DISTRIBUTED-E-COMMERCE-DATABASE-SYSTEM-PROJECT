-- ============================================================
-- BLOCK 3 / MILESTONE 3  (Weeks 6-7, normalization theory from Week 10)
-- File: 06_normalization.sql
-- Conceptual design + schema optimisation. The analysis (functional
-- dependencies, BCNF check per table, trade-offs) is in
-- reports/block3_report.md; this script is the IMPLEMENTATION.
--
-- Changes made to the Block 1 schema (see report for the reasoning):
--   N1  addresses: city -> country is a transitive dependency (3NF violation)
--       => decompose into countries, cities, addresses(city_id)
--   N2  inventory.warehouse_code was free text (no warehouse entity)
--       => new warehouses table + FK
--   N3  orders.shipping_address_id could point at ANOTHER user's address
--       => composite FK (shipping_address_id, user_id) -> addresses(address_id, user_id)
--   N4  nothing stopped a user having several default addresses
--       => UNIQUE index on a generated column
--   N5  nothing stopped the same product appearing twice in one order
--       => UNIQUE (order_id, product_id)
--   N6  orders.total_amount is derived data: kept on purpose (controlled
--       denormalisation) and maintained by the Block 2 triggers
--
-- Run once, after 01-05, on a freshly created database.
-- ============================================================
USE ecommerce_adbms;

-- ------------------------------------------------------------
-- 0. Evidence BEFORE the change
-- ------------------------------------------------------------
-- FD test: does city -> country hold in the data? Expect an EMPTY result
-- (a city that maps to 2 different countries would break the assumption).
SELECT city, COUNT(DISTINCT country) AS countries_for_city
FROM addresses
GROUP BY city
HAVING COUNT(DISTINCT country) > 1;

-- Snapshot of the old (unnormalised) addresses table for the lossless-join proof
DROP TEMPORARY TABLE IF EXISTS addresses_before;
CREATE TEMPORARY TABLE addresses_before AS
SELECT address_id, user_id, street, city, country, is_default FROM addresses;

-- ------------------------------------------------------------
-- N1. Decompose addresses (city -> country)
-- ------------------------------------------------------------
CREATE TABLE countries (
    country_id SMALLINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    name       VARCHAR(100) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE cities (
    city_id    INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    country_id SMALLINT UNSIGNED NOT NULL,
    name       VARCHAR(100) NOT NULL,
    CONSTRAINT uq_cities_country_name UNIQUE (country_id, name),
    CONSTRAINT fk_cities_country
        FOREIGN KEY (country_id) REFERENCES countries(country_id)
        ON DELETE RESTRICT ON UPDATE CASCADE
) ENGINE=InnoDB;

-- ids are assigned in order of first appearance: Nairobi=1, Mombasa=2, Nakuru=3
INSERT INTO countries (name)
SELECT country FROM addresses GROUP BY country ORDER BY MIN(address_id);

INSERT INTO cities (country_id, name)
SELECT co.country_id, a.city
FROM addresses a
JOIN countries co ON co.name = a.country
GROUP BY co.country_id, a.city
ORDER BY MIN(a.address_id);

ALTER TABLE addresses ADD COLUMN city_id INT UNSIGNED NULL AFTER street;

UPDATE addresses a
JOIN countries co ON co.name = a.country
JOIN cities ci    ON ci.country_id = co.country_id AND ci.name = a.city
SET a.city_id = ci.city_id;

ALTER TABLE addresses
    MODIFY city_id INT UNSIGNED NOT NULL,
    ADD CONSTRAINT fk_addresses_city
        FOREIGN KEY (city_id) REFERENCES cities(city_id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    DROP COLUMN city,
    DROP COLUMN country;

-- View that reproduces the OLD addresses shape (logical data independence:
-- queries/apps written against city & country keep working)
CREATE OR REPLACE VIEW vw_address_full AS
SELECT a.address_id, a.user_id, a.street,
       ci.name AS city, co.name AS country, a.is_default
FROM addresses a
JOIN cities ci    ON ci.city_id    = a.city_id
JOIN countries co ON co.country_id = ci.country_id;

-- Lossless-join proof: re-joining the decomposed tables must give back exactly
-- the original rows. Expect 0.
SELECT COUNT(*) AS mismatched_rows_expect_0
FROM addresses_before b
LEFT JOIN vw_address_full v ON v.address_id = b.address_id
WHERE v.address_id IS NULL
   OR NOT (v.user_id    <=> b.user_id)
   OR NOT (v.street     <=> b.street)
   OR NOT (v.city       <=> b.city)
   OR NOT (v.country    <=> b.country)
   OR NOT (v.is_default <=> b.is_default);

-- ------------------------------------------------------------
-- N2. Warehouse entity
-- ------------------------------------------------------------
CREATE TABLE warehouses (
    warehouse_code VARCHAR(40)  NOT NULL PRIMARY KEY,
    name           VARCHAR(120) NOT NULL,
    city_id        INT UNSIGNED NOT NULL,
    CONSTRAINT fk_warehouses_city
        FOREIGN KEY (city_id) REFERENCES cities(city_id)
        ON DELETE RESTRICT ON UPDATE CASCADE
) ENGINE=InnoDB;

INSERT INTO warehouses (warehouse_code, name, city_id) VALUES
    ('WH-NBO-01', 'Nairobi Main Warehouse',    (SELECT city_id FROM cities WHERE name = 'Nairobi')),
    ('WH-MBA-01', 'Mombasa Coastal Warehouse', (SELECT city_id FROM cities WHERE name = 'Mombasa'));

ALTER TABLE inventory
    ADD CONSTRAINT fk_inventory_warehouse
        FOREIGN KEY (warehouse_code) REFERENCES warehouses(warehouse_code)
        ON DELETE RESTRICT ON UPDATE CASCADE;

-- ------------------------------------------------------------
-- N3. An order may only ship to an address owned by the ordering user
-- ------------------------------------------------------------
ALTER TABLE addresses ADD CONSTRAINT uq_addresses_id_user UNIQUE (address_id, user_id);

ALTER TABLE orders DROP FOREIGN KEY fk_orders_address;

ALTER TABLE orders
    ADD CONSTRAINT fk_orders_user_address
        FOREIGN KEY (shipping_address_id, user_id)
        REFERENCES addresses (address_id, user_id)
        ON DELETE RESTRICT ON UPDATE CASCADE;

-- ------------------------------------------------------------
-- N4. At most ONE default address per user
-- MySQL has no partial unique index, so a VIRTUAL generated column holds the
-- user_id only for default rows (NULL otherwise) and carries the UNIQUE index.
-- UNIQUE allows many NULLs, so non-default rows never collide.
-- VIRTUAL (not STORED) because a STORED generated column may not sit on a
-- base column that has a CASCADE foreign key (addresses.user_id has one).
-- ------------------------------------------------------------
ALTER TABLE addresses
    ADD COLUMN default_owner_id BIGINT UNSIGNED
        GENERATED ALWAYS AS (IF(is_default, user_id, NULL)) VIRTUAL,
    ADD CONSTRAINT uq_addresses_one_default UNIQUE (default_owner_id);

-- ------------------------------------------------------------
-- N5. One line per product per order
-- ------------------------------------------------------------
ALTER TABLE order_items
    ADD CONSTRAINT uq_order_items_order_product UNIQUE (order_id, product_id);

-- ------------------------------------------------------------
-- Views affected by the migration
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_warehouse_stock_status AS
SELECT
    i.inventory_id,
    i.warehouse_code,
    w.name  AS warehouse_name,
    ci.name AS warehouse_city,
    p.product_id,
    p.sku,
    p.name  AS product_name,
    c.name  AS category_name,
    p.base_price,
    i.quantity_available,
    i.reorder_level,
    CASE
        WHEN i.quantity_available = 0                THEN 'OUT_OF_STOCK'
        WHEN i.quantity_available <= i.reorder_level THEN 'LOW_STOCK'
        ELSE 'HEALTHY'
    END AS stock_health
FROM inventory i
JOIN warehouses w      ON w.warehouse_code = i.warehouse_code
JOIN cities ci         ON ci.city_id       = w.city_id
JOIN products p        ON p.product_id     = i.product_id
LEFT JOIN categories c ON c.category_id    = p.category_id;

-- ------------------------------------------------------------
-- Integrity verification after the migration
-- ------------------------------------------------------------
-- (1) derived total consistent with lines. Expect 0 rows.
SELECT o.order_id, o.total_amount, SUM(oi.quantity * oi.unit_price) AS lines_total
FROM orders o
JOIN order_items oi ON oi.order_id = o.order_id
GROUP BY o.order_id, o.total_amount
HAVING o.total_amount <> SUM(oi.quantity * oi.unit_price);

-- (2) no order ships to someone else's address. Expect 0.
SELECT COUNT(*) AS cross_user_shipments_expect_0
FROM orders o JOIN addresses a ON a.address_id = o.shipping_address_id
WHERE a.user_id <> o.user_id;

-- (3) one default address per user. Expect 0 rows.
SELECT user_id, COUNT(*) AS default_addresses
FROM addresses WHERE is_default = TRUE
GROUP BY user_id HAVING COUNT(*) > 1;

-- (4) the new constraints really reject bad data (each statement must FAIL):
--   INSERT INTO addresses (user_id, street, city_id, is_default) VALUES (1, 'Second default', 1, TRUE);
--       -> ERROR 1062 (uq_addresses_one_default)
--   INSERT INTO orders (user_id, shipping_address_id) VALUES (1, 3);   -- address 3 belongs to user 2
--       -> ERROR 1452 (fk_orders_user_address)
--   INSERT INTO order_items (order_id, product_id, quantity, unit_price) VALUES (1, 1, 1, 75000.00);
--       -> ERROR 1062 (uq_order_items_order_product)
--   INSERT INTO inventory (product_id, warehouse_code, quantity_available) VALUES (2, 'WH-XXX-99', 1);
--       -> ERROR 1452 (fk_inventory_warehouse)

-- ------------------------------------------------------------
-- DATA DICTIONARY / METADATA (Week 7: metadata and system design)
-- ------------------------------------------------------------
SELECT c.TABLE_NAME, c.ORDINAL_POSITION AS pos, c.COLUMN_NAME, c.COLUMN_TYPE,
       c.IS_NULLABLE AS nullable, c.COLUMN_KEY AS col_key, c.EXTRA
FROM information_schema.COLUMNS c
WHERE c.TABLE_SCHEMA = 'ecommerce_adbms'
ORDER BY c.TABLE_NAME, c.ORDINAL_POSITION;

SELECT kcu.TABLE_NAME, kcu.CONSTRAINT_NAME, kcu.COLUMN_NAME,
       kcu.REFERENCED_TABLE_NAME, kcu.REFERENCED_COLUMN_NAME,
       rc.UPDATE_RULE, rc.DELETE_RULE
FROM information_schema.KEY_COLUMN_USAGE kcu
JOIN information_schema.REFERENTIAL_CONSTRAINTS rc
  ON rc.CONSTRAINT_SCHEMA = kcu.CONSTRAINT_SCHEMA AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME
WHERE kcu.TABLE_SCHEMA = 'ecommerce_adbms' AND kcu.REFERENCED_TABLE_NAME IS NOT NULL
ORDER BY kcu.TABLE_NAME, kcu.CONSTRAINT_NAME, kcu.ORDINAL_POSITION;

SELECT tc.TABLE_NAME, cc.CONSTRAINT_NAME, cc.CHECK_CLAUSE
FROM information_schema.CHECK_CONSTRAINTS cc
JOIN information_schema.TABLE_CONSTRAINTS tc
  ON tc.CONSTRAINT_SCHEMA = cc.CONSTRAINT_SCHEMA AND tc.CONSTRAINT_NAME = cc.CONSTRAINT_NAME
WHERE cc.CONSTRAINT_SCHEMA = 'ecommerce_adbms'
ORDER BY tc.TABLE_NAME, cc.CONSTRAINT_NAME;

DROP TEMPORARY TABLE IF EXISTS addresses_before;
