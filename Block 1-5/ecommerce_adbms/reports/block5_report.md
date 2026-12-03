# Block 5 Report — Transactions, Concurrency & System Reliability (Milestone 5, Week 13)

- **Group members:** Gary Moss, Leon Muuo, Brian Sigei, Gregory Oduor
- **Files:** `sql/11_transactions.sql`, `12_concurrency_demos.sql` (manual, two sessions), `13_recovery.sql`, `app/stress_test.py`, `docs/recovery_runbook.md`
- **A1 deliverables:** concurrent database system · transaction management documentation · failure and recovery analysis

> Sections 8 and 9 hold the evidence (outputs, PASS/FAIL lines) and must be filled from *your* run.

## 1. Weekly schedule coverage (Week 13)
| Schedule item | Where |
|---|---|
| Transaction models and ACID | §2, `sp_place_order`, `sp_demo_failed_checkout` |
| Concurrency control techniques | §3, `12_concurrency_demos.sql`, `stress_test.py --mode oversell` |
| Recovery mechanisms and fault tolerance | §6, `13_recovery.sql`, `recovery_runbook.md` |
| (A1) Deadlock handling strategy | §4, `sp_transfer_stock`, `stress_test.py --mode deadlock` |

## 2. Part 1 — Conceptual notes
* **Transaction** = unit of work that is **A**tomic (all or nothing — undo log), **C**onsistent (constraints hold before and after), **I**solated (concurrent transactions behave as if serial — locks + MVCC), **D**urable (committed data survives a crash — redo log).
* **Anomalies:** dirty read, non-repeatable read, phantom, **lost update**. Isolation levels (READ UNCOMMITTED < READ COMMITTED < REPEATABLE READ < SERIALIZABLE) trade anomalies for concurrency. InnoDB default = REPEATABLE READ: plain `SELECT` reads a snapshot (MVCC, no locks); locking reads (`FOR UPDATE`) and writes use row locks with next-key/gap locks.
* **Concurrency control:** *pessimistic* (lock first: `SELECT … FOR UPDATE`, used here for stock) vs *optimistic* (read a version, write only if unchanged, retry — an alternative needing a `version` column). **Two-phase locking** (grow then shrink; InnoDB holds all locks until COMMIT/ROLLBACK = strict 2PL) guarantees serialisable schedules but allows deadlock. **Timestamp ordering** avoids deadlock by aborting late transactions; InnoDB does not use it.
* **Deadlock:** cycle in the wait-for graph. Strategies: *prevention* (global lock order — used), *detection* (InnoDB wait-for graph, picks the cheaper transaction as victim, error 1213), *timeout* (`innodb_lock_wait_timeout`, error 1205), *retry* in the application.
* **Recovery:** write-ahead logging — change is logged (redo) before the page is written; on restart: redo committed work, undo uncommitted work (ARIES-style). Binary log + backup = point-in-time recovery.

## 3. Part 2 — Implementation: transactions and concurrency control
**`sp_place_order`** — atomic checkout. Order of operations is the design:
1. validate inputs → 2. `START TRANSACTION` → 3. **lock the inventory row first** (`SELECT … FOR UPDATE`) → 4. check stock and price → 5. decrement stock → 6. insert order, line (price snapshot), payment → 7. `COMMIT`. Any error → `EXIT HANDLER` → `ROLLBACK` + `RESIGNAL`. Block 2 triggers recompute the total and flip the order to `paid`; Block 3's composite FK rejects another user's address.

Why lock first: all competing checkouts of a product queue on one row lock, so the stock they read is always current and no lock cycle can form with later steps (every transaction takes the inventory lock before any other).

**What was wrong with the earlier Block 2 transaction script** (replaced): stock `UPDATE … AND quantity_available >= @qty` matched 0 rows when stock was short but nothing checked it, so a *paid order was still created* (oversell committed); `@current_stock` was read and unused; the payment method was found by string-parsing `COLUMN_TYPE` and the `INSERT` built with `PREPARE`; no error handling or rollback; not callable from the CLI.

**Tests**
| Test | How | Expected |
|---|---|---|
| Atomicity under failure | `sp_demo_failed_checkout`: fault injected *after* the stock decrement (other user's address → error 1452) | stock and order count unchanged, verdict `ATOMIC` |
| Savepoint | `sp_demo_savepoint` | price restored, stock change kept until the final rollback |
| Oversell | `stress_test.py --mode oversell --threads 40 --stock 10` | exactly 10 successes, 30 `Insufficient stock`, final stock 0, one payment per order, totals correct |
| Lost update vs fix | `12` demos 1–2 | demo 1 loses an update, demo 2 (FOR UPDATE) does not |
| Isolation | `12` demo 4 | repeatable read keeps snapshot, read committed shows the change |

## 4. Part 2 — Deadlock handling strategy
1. **Prevent:** any transaction needing several row locks takes them in one global order. `sp_transfer_stock` locks the two inventory rows in ascending `warehouse_code` whatever the direction. Naive version (lock source first) deadlocks when A→B and B→A overlap (`12` demo 5a, `stress_test.py --mode deadlock`).
2. **Detect:** InnoDB (`innodb_deadlock_detect = ON`) finds the cycle immediately and rolls back one transaction with error 1213. Inspect with `SHOW ENGINE INNODB STATUS` (section LATEST DETECTED DEADLOCK) or log all with `innodb_print_all_deadlocks`.
3. **Bound waiting:** `innodb_lock_wait_timeout` (default 50 s) → error 1205. Note: on 1205 only the *statement* is rolled back, not the transaction.
4. **Retry:** `app/db.py: run_with_retry` re-runs the *whole* transaction on 1213/1205 with exponential back-off and random jitter, and counts retries.
5. **Reduce exposure:** short transactions, no user interaction inside a transaction, indexes on the filtered columns (an un-indexed `UPDATE … WHERE` locks far more rows), consistent access order across procedures.

## 5. Concurrency design decisions
* Pessimistic locking on a single hot row is simple and correct for stock; optimistic versioning would waste retries when many users buy the last units.
* Row, not table, locks (`WHERE` uses the unique `(product_id, warehouse_code)` index so only one record is locked).
* REPEATABLE READ kept (default): consistent reports; checkout correctness does not depend on isolation level because the stock row is read with `FOR UPDATE` (a locking read always sees the latest committed value).
* Triggers run inside the caller's transaction, so total/status/audit changes commit or roll back together with the business operation.

## 6. Part 2 — Recovery mechanisms
Mechanisms, settings and a crash test plus point-in-time recovery procedure are in `docs/recovery_runbook.md`; `13_recovery.sql` inspects the live configuration (`innodb_flush_log_at_trx_commit`, `sync_binlog`, `log_bin`, redo capacity, doublewrite) and demonstrates rollback and the audit trail (the audit row disappears with a rolled-back stock change).

**Failure analysis**
| Failure | Handled by | Outcome |
|---|---|---|
| Error in the middle of a checkout | `EXIT HANDLER` → ROLLBACK (undo log) | nothing persisted |
| Client disconnects mid-transaction | InnoDB rolls back uncommitted work | nothing persisted |
| Server crash / power loss after COMMIT | redo log replay at restart (needs `innodb_flush_log_at_trx_commit=1`) | order kept |
| Server crash before COMMIT | undo at restart | order absent |
| Torn page write | doublewrite buffer | page restored |
| Accidental `DELETE`/`DROP` | backup + binary log replay to just before the mistake | data restored to chosen time |
| Disk lost | logical backup (`mysqldump --single-transaction`) | restored to backup time (+ binlog if kept) |
| Deadlock | detection + application retry | transaction re-runs |

## 7. Part 3 — Evolution and integration
Uses every earlier block: Block 1 constraints reject bad writes inside the transaction, Block 2 triggers/procedures maintain totals, status and the audit log, Block 3's composite FK and warehouse FK supply integrity checks, Block 4 data and indexes make the lock scope narrow (the unique inventory index is what limits `FOR UPDATE` to one row). The CLI (`place-order`, `transfer`) calls the same procedures, so application and SQL behave identically.

## 8. Milestone reflection log
**1. Oversell in the old script** — *Changed:* stock check moved before any write and enforced with `SIGNAL`. *Failed:* committed a paid order with insufficient stock. *Why:* unchecked `UPDATE` row count. *Alternative:* validate under the lock (used) or check `ROW_COUNT()` after the update.
**2. Payment method via dynamic SQL** — *Changed:* explicit `IN (...)` validation plus a plain `INSERT`. *Why:* dynamic SQL hid logic and picked the first enum value blindly. *Alternative:* none needed.
**3. Strict mode dependence** — an invalid ENUM value is stored as `''` when `sql_mode` is not strict. *Alternative:* explicit validation in the procedure (done).
**4. Implicit commit** — `START TRANSACTION` inside a procedure commits the caller's open transaction. *Alternative:* document it (done); a `SAVEPOINT`-based variant could be nested if ever needed.
**5. Application default autocommit** — `mysql-connector-python` starts with autocommit off; leaving a read transaction open pins an old snapshot under REPEATABLE READ. *Alternative:* `autocommit=True` in `app/db.py`.
**6. Lock order assumption** — `p_from < p_to` compares strings with the connection collation; identical to the index collation for codes like `WH-NBO-01`. If warehouse codes ever mix case/accents, compare using the column's collation (`COLLATE utf8mb4_unicode_ci`).

## 9. Run log / evidence — fill in from your run
| Evidence | Where to paste |
|---|---|
| `sp_demo_failed_checkout` result row | |
| `stress_test.py --mode oversell` PASS/FAIL lines | |
| `stress_test.py --mode deadlock` naive vs safe deadlock counts | |
| `12` demo 1 (lost update) and demo 2 (FOR UPDATE) outputs | |
| `SHOW ENGINE INNODB STATUS` deadlock section (excerpt) | |
| Crash test (runbook §3) and point-in-time recovery (§4) results | |

## 10. A1 deliverables — Milestone 5
| Requirement | Status |
|---|---|
| Transaction implementation (ACID) | ✅ `sp_place_order`, `sp_transfer_stock` |
| Concurrency control (locking or timestamping) | ✅ row locking; demos + stress test |
| Deadlock handling strategy | ✅ §4 |
| Recovery mechanisms (logging, rollback) | ✅ §6, runbook |
| Concurrent database system / transaction documentation / failure and recovery analysis | ✅ files, §3–§6 (evidence in §9 from your run) |
