-- ============================================================
-- BLOCK 1 / MILESTONE 1  (Weeks 1-3)  Basic SQL + data integrity
-- File: 02_basic_queries.sql
-- Fixes vs. the previous version:
--   * the duplicate-email test used an address that does not exist in the seed
--     data ('amina.ochieng@example.com'), so it would NOT have failed. It now
--     uses a real seeded email.
--   * all constraint tests now run automatically and are summarised in one
--     result table (no need to paste each failing statement by hand).
-- ============================================================
USE ecommerce_adbms;

-- 1. Basic SELECT queries -------------------------------------------------
SELECT user_id, full_name, email, role FROM users;
SELECT product_id, sku, name, base_price FROM products WHERE is_active = TRUE;
SELECT inventory_id, product_id, warehouse_code, quantity_available FROM inventory;

-- 2. Valid INSERT / UPDATE / DELETE on a temporary test product -----------
INSERT INTO products (category_id, sku, name, base_price, is_active)
VALUES (2, 'SKU-TEST-999', 'Temporary Test Mug', 650.00, TRUE);

UPDATE products SET base_price = 700.00 WHERE sku = 'SKU-TEST-999';

SELECT product_id, sku, name, base_price FROM products WHERE sku = 'SKU-TEST-999';

DELETE FROM products WHERE sku = 'SKU-TEST-999';

-- 3. Automated integrity tests ---------------------------------------------
-- Every statement below is EXPECTED to be rejected by the DBMS. A CONTINUE
-- handler records the error number instead of aborting the script.
-- Requires strict SQL mode (the MySQL 8.0 default) so that an invalid ENUM
-- value is an error and not silently stored as ''.
SELECT @@sql_mode AS active_sql_mode;

DROP TEMPORARY TABLE IF EXISTS constraint_test_results;
CREATE TEMPORARY TABLE constraint_test_results (
  test_no     INT AUTO_INCREMENT PRIMARY KEY,
  test_name   VARCHAR(80)  NOT NULL,
  outcome     VARCHAR(20)  NOT NULL,
  error_no    INT NULL,
  error_text  VARCHAR(200) NULL
);

DROP PROCEDURE IF EXISTS sp_log_constraint_test;
DROP PROCEDURE IF EXISTS sp_run_constraint_tests;

DELIMITER $$

CREATE PROCEDURE sp_log_constraint_test(IN p_name VARCHAR(80), IN p_errno INT, IN p_msg TEXT)
BEGIN
  INSERT INTO constraint_test_results (test_name, outcome, error_no, error_text)
  VALUES (p_name,
          IF(p_errno IS NULL, 'NOT REJECTED (BUG)', 'REJECTED (OK)'),
          p_errno,
          LEFT(p_msg, 200));
END$$

CREATE PROCEDURE sp_run_constraint_tests()
BEGIN
  DECLARE v_errno INT DEFAULT NULL;
  DECLARE v_msg   TEXT DEFAULT NULL;

  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
  END;

  -- T1 CHECK: negative price
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO products (category_id, sku, name, base_price, is_active)
  VALUES (2, 'SKU-BAD-001', 'Invalid Price Item', -50.00, TRUE);
  CALL sp_log_constraint_test('CHECK: negative product price', v_errno, v_msg);

  -- T2 UNIQUE: duplicate email (a REAL seeded email)
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO users (full_name, email, role)
  VALUES ('Duplicate Gary', 'gary.moss@gmail.com', 'customer');
  CALL sp_log_constraint_test('UNIQUE: duplicate user email', v_errno, v_msg);

  -- T3 UNIQUE: duplicate SKU
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO products (category_id, sku, name, base_price, is_active)
  VALUES (2, 'SKU-LAP-001', 'Clone Laptop', 100.00, TRUE);
  CALL sp_log_constraint_test('UNIQUE: duplicate product SKU', v_errno, v_msg);

  -- T4 UNIQUE composite: same product twice in the same warehouse
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO inventory (product_id, warehouse_code, quantity_available, reorder_level)
  VALUES (1, 'WH-NBO-01', 5, 5);
  CALL sp_log_constraint_test('UNIQUE: duplicate (product, warehouse)', v_errno, v_msg);

  -- T5 CHECK: negative stock
  SET v_errno = NULL, v_msg = NULL;
  UPDATE inventory SET quantity_available = -1 WHERE inventory_id = 1;
  CALL sp_log_constraint_test('CHECK: negative stock', v_errno, v_msg);

  -- T6 CHECK: zero quantity on an order line
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO order_items (order_id, product_id, quantity, unit_price)
  VALUES (1, 4, 0, 10.00);
  CALL sp_log_constraint_test('CHECK: order line quantity = 0', v_errno, v_msg);

  -- T7 FOREIGN KEY: order for a user that does not exist
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO orders (user_id, shipping_address_id) VALUES (9999, 1);
  CALL sp_log_constraint_test('FK: order for non-existent user', v_errno, v_msg);

  -- T8 ENUM domain: invalid role
  SET v_errno = NULL, v_msg = NULL;
  INSERT INTO users (full_name, email, role)
  VALUES ('Bad Role', 'bad.role@example.test', 'superuser');
  CALL sp_log_constraint_test('ENUM: invalid user role', v_errno, v_msg);

  -- T9 ON DELETE RESTRICT: delete a product that has stock and order lines
  SET v_errno = NULL, v_msg = NULL;
  DELETE FROM products WHERE product_id = 1;
  CALL sp_log_constraint_test('RESTRICT: delete referenced product', v_errno, v_msg);
END$$

DELIMITER ;

CALL sp_run_constraint_tests();
SELECT * FROM constraint_test_results ORDER BY test_no;

-- Sanity check: none of the rejected statements changed any data
SELECT (SELECT COUNT(*) FROM users)    AS users_rows,     -- expect 4
       (SELECT COUNT(*) FROM products) AS products_rows,  -- expect 4
       (SELECT COUNT(*) FROM inventory) AS inventory_rows;-- expect 4

DROP PROCEDURE IF EXISTS sp_run_constraint_tests;
DROP PROCEDURE IF EXISTS sp_log_constraint_test;
