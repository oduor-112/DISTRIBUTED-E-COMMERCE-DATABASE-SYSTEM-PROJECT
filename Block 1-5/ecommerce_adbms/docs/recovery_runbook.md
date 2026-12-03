# Recovery runbook (Block 5 — logging, rollback, crash and point-in-time recovery)

Commands are for MySQL 8.0 on Windows (PowerShell) with a default install; adapt paths on Linux.
Run backups/restores from the **project root**. Never commit dumps containing real data or passwords.

## 1. What protects what

| Mechanism | Where | Protects against | ACID property |
|---|---|---|---|
| Undo log | InnoDB undo tablespaces | `ROLLBACK`, errors inside a transaction, consistent reads | Atomicity, Isolation |
| Redo log (write-ahead) | `#innodb_redo` (8.0.30+) / `ib_logfile*` | server crash after COMMIT but before data pages were written | Durability |
| Doublewrite buffer | system tablespace | half-written (torn) pages after power loss | Durability |
| Binary log | `binlog.00000N` | accidental `DELETE/DROP`, restore to a point in time, replication | Durability (logical) |
| Logical backup | `mysqldump` file | disk loss, corruption, migration | — |
| App audit trail | table `inventory_audit` (trigger) | tracing who changed stock and when | — |

Durable settings: `innodb_flush_log_at_trx_commit = 1` and `sync_binlog = 1` (check with `sql/13_recovery.sql`). Value 2 or 0 is faster but can lose the last second of commits on a crash.

## 2. Full logical backup

```powershell
mysqldump -u root -p --single-transaction --routines --triggers --events --flush-logs --source-data=2 ecommerce_adbms > results/backup_full.sql
```
* `--single-transaction`: consistent snapshot of InnoDB tables without locking writers.
* `--source-data=2` (8.0.26+; older: `--master-data=2`): writes the binlog file/position into the dump as a comment — the starting point for replay.
* `--routines --triggers --events`: without them procedures and triggers are NOT in the dump.

## 3. Crash recovery test (redo log)

1. In mysql: `CALL sp_place_order(1,1,2,'WH-NBO-01',1,'card',@o); SELECT @o;` (committed order, note the id).
2. In a second session start an UNCOMMITTED change: `START TRANSACTION; UPDATE inventory SET quantity_available = 999 WHERE inventory_id = 2;` (leave it open).
3. Kill the server brutally (administrator PowerShell): `taskkill /F /IM mysqld.exe` (Linux: `kill -9 <mysqld pid>`).
4. Start the service again: `net start MySQL80`.
5. Check: the committed order from step 1 exists (redo log replayed) and `inventory_id = 2` is NOT 999 (uncommitted work was rolled back with the undo log). The error log shows the "Starting crash recovery" lines.

## 4. Point-in-time recovery after a human error

```sql
-- 1. state at backup time is in results/backup_full.sql; make some committed changes, then the "accident":
DELETE FROM payments;          -- oops, at e.g. 2026-11-28 15:42:10
```
```powershell
# 2. restore the backup into a clean database
mysql -u root -p -e "DROP DATABASE IF EXISTS ecommerce_adbms; CREATE DATABASE ecommerce_adbms;"
mysql -u root -p ecommerce_adbms < results/backup_full.sql      # use cmd /c in PowerShell if '<' is rejected

# 3. find the binlog position recorded in the dump header (-- CHANGE REPLICATION SOURCE TO SOURCE_LOG_FILE=..., SOURCE_LOG_POS=...)
# 4. replay everything after the backup, but stop just BEFORE the accident
mysqlbinlog --database=ecommerce_adbms --start-position=<pos> --stop-datetime="2026-11-28 15:42:09" "C:\ProgramData\MySQL\MySQL Server 8.0\Data\binlog.000012" | mysql -u root -p
```
Check with `SELECT COUNT(*) FROM payments;`. Find the exact accident time or position with `mysqlbinlog --verbose <file>` or `SHOW BINLOG EVENTS IN 'binlog.000012';`.

## 5. Record your own run

Paste real output (timestamps, counts before/after) into `reports/block5_report.md`, section "Run log".
