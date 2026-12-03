-- ============================================================
-- BLOCK 5 / MILESTONE 5  (Week 13)  Recovery mechanisms
-- File: 13_recovery.sql
-- A1 requires "Recovery mechanisms (logging, rollback)". This script inspects
-- the logging machinery InnoDB uses and shows rollback + application-level
-- audit logging. Backup / crash / point-in-time recovery steps (which need OS
-- commands, not SQL) are in docs/recovery_runbook.md.
-- ============================================================
USE ecommerce_adbms;

-- 1. The three logs that make recovery possible ---------------------------------
--   redo log   : sequential write-ahead log of page changes; replayed after a crash (Durability)
--   undo log   : old row versions; used by ROLLBACK and for consistent reads (Atomicity, Isolation)
--   binary log : logical record of committed changes; used for point-in-time recovery and replication
SHOW VARIABLES WHERE Variable_name IN (
    'innodb_flush_log_at_trx_commit',   -- 1 = redo flushed to disk at every COMMIT (full durability)
    'sync_binlog',                       -- 1 = binlog fsync at every COMMIT
    'innodb_doublewrite',                -- protects against torn (half-written) pages
    'log_bin',                           -- ON by default in MySQL 8.0
    'binlog_format',
    'innodb_redo_log_capacity',          -- MySQL 8.0.30+ (older: innodb_log_file_size)
    'innodb_log_file_size',
    'innodb_undo_log_truncate',
    'innodb_deadlock_detect',
    'innodb_lock_wait_timeout',
    'transaction_isolation'
);

SHOW BINARY LOGS;
-- Current binlog file + position (the starting point recorded for point-in-time recovery).
-- MySQL 8.0 syntax; from 8.2 the name is SHOW BINARY LOG STATUS (SHOW MASTER STATUS removed in 8.4).
SHOW MASTER STATUS;

-- 2. Rollback uses the undo log: nothing partial survives -----------------------
SELECT COUNT(*) AS orders_before FROM orders;

START TRANSACTION;
    INSERT INTO orders (user_id, shipping_address_id, order_status) VALUES (1, 1, 'pending');
    SELECT COUNT(*) AS orders_inside_tx FROM orders;            -- +1, visible only to this session
ROLLBACK;

SELECT COUNT(*) AS orders_after_rollback FROM orders;           -- back to orders_before

-- 3. Application-level audit trail (inventory_audit, trigger trg_inventory_au) ---
--    every committed stock change is traceable: who, when, old value, new value.
SELECT audit_id, inventory_id, old_quantity, new_quantity, changed_by, changed_at
FROM inventory_audit
ORDER BY audit_id DESC
LIMIT 10;

--    The audit row is part of the SAME transaction as the stock change, so a
--    rollback removes both. Proof:
SELECT COUNT(*) AS audit_before FROM inventory_audit;
START TRANSACTION;
    UPDATE inventory SET quantity_available = quantity_available + 1
    WHERE product_id = 2 AND warehouse_code = 'WH-NBO-01';
    SELECT COUNT(*) AS audit_inside_tx FROM inventory_audit;    -- +1
ROLLBACK;
SELECT COUNT(*) AS audit_after_rollback FROM inventory_audit;   -- equals audit_before

-- 4. Reconstruct stock from the audit trail (consistency check of the log) ------
--    For each inventory row that has audit entries, the last new_quantity must equal
--    the live stock. Expect 0 rows.
SELECT i.inventory_id, i.quantity_available AS live_stock, a.new_quantity AS last_audited
FROM inventory i
JOIN inventory_audit a ON a.audit_id = (
        SELECT MAX(a2.audit_id) FROM inventory_audit a2 WHERE a2.inventory_id = i.inventory_id)
WHERE i.quantity_available <> a.new_quantity;

-- 5. Logical backup of the schema + data (run in the OS shell, not in mysql):
--    see docs/recovery_runbook.md  (mysqldump --single-transaction --routines --triggers ...)
