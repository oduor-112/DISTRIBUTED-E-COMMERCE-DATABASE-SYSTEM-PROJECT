# Block 4 Report — Storage, Indexing & Query Optimisation (Milestone 4, Weeks 11–12)

- **Group members:** Gary Moss, Leon Muuo, Brian Sigei, Gregory Oduor
- **Files:** `sql/07_bulk_data.sql`, `08_workload_explain.sql`, `09_create_indexes.sql`, `10_rewrites_and_hash.sql`, `app/benchmark.py`, `results/`
- **A1 deliverables:** optimised database system · performance comparison (before vs after) · query optimisation report

> **Honesty note.** Section 6 (measured results) must be filled with the output of *your* run (`python app/benchmark.py --compare` produces the table). Nothing in this report is a measured number unless it is pasted from your machine. Sections 3–5 describe what the plans are *expected* to show and why; confirm each against your `EXPLAIN` output.

## 1. Weekly schedule coverage
| Week | Topic | Where |
|---|---|---|
| 11 | Disk storage and file structures; hashing and indexing (B-trees, B+ trees); tuning and monitoring | §2 notes, `09_create_indexes.sql`, `10_rewrites_and_hash.sql` (hash demo), storage query in `08` §0b |
| 12 | Query execution strategies; join algorithms and cost models; heuristic and cost-based optimisation | `08_workload_explain.sql` (`EXPLAIN`, `EXPLAIN ANALYZE`), §4 |

## 2. Part 1 — Conceptual notes
* **Storage:** InnoDB stores each table as a **clustered B+ tree on the primary key** — leaf pages hold the whole row (16 KB pages). A **secondary index** is another B+ tree whose leaves hold the indexed columns **plus the primary key**; a lookup is "search secondary tree → get PK → search clustered tree" (a *bookmark lookup*). A **covering index** contains every column the query needs, so the second step disappears (`Extra: Using index`).
* **B+ tree:** balanced, high fan-out (hundreds of keys per page) so 100k–millions of rows need only 3–4 page reads; leaves are linked, giving fast **range scans** and **ordered output**. Equality, range, prefix `LIKE 'x%'`, `ORDER BY` all benefit.
* **Hash index:** O(1) equality only; no range, no ordering, no prefix. MySQL offers it only in the MEMORY engine; InnoDB builds an *adaptive hash index* internally on hot pages and `USING HASH` on an InnoDB table silently creates a B-tree.
* **Composite index / leftmost-prefix rule:** index (a, b, c) serves filters on a; a,b; a,b,c; and `ORDER BY` in the same order — **equality columns first, range/sort column last**. A column after a range column cannot narrow the scan.
* **Selectivity:** distinct values / rows. Low-selectivity columns (`order_status`: 5 values) are weak alone but useful as the *leading equality* column of a composite index.
* **Optimiser:** cost-based — estimates rows from statistics (`ANALYZE TABLE`), compares access paths (table scan, index lookup, range, covering scan), chooses join order and algorithm (nested-loop; hash join for un-indexed equi-joins in 8.0.18+). Heuristics: push selections down, use indexes for joins, avoid sorts when an index delivers order.
* **Costs of indexes:** extra disk/buffer pool, slower `INSERT/UPDATE/DELETE` (each index updated), optimiser choice overhead. Index only measured hot paths.

## 3. Part 2 — Implementation
**Step 0 — data volume.** With 4 users the optimiser always scans (cheapest), so before/after plans would look identical. `07_bulk_data.sql` generates a deterministic data set: 10,000 users, 1,000 products, 2,000 inventory rows, 100,000 orders, ≈166,000 order lines, 100,000 payments. Order triggers are dropped during the load and set-based `UPDATE` computes totals (a per-row trigger would run ≈270,000 times).

**Step 1 — baseline.** Baseline = only PK, UNIQUE and FK-created indexes. `08_workload_explain.sql` records plans for six workload queries:

| Query | Pattern | Index added (`09_create_indexes.sql`) | Expected change |
|---|---|---|---|
| Q1 order history | `user_id = ?` + `ORDER BY order_date DESC LIMIT 20` | `orders(user_id, order_date DESC)` | FK index gave `ref` on user_id but a **filesort** of the user's ~10 orders; new index returns rows pre-sorted, filesort disappears |
| Q2 monthly paid orders | equality + date range | `orders(order_status, order_date)` | full scan of 100k rows → `range` on one status/month slice |
| Q3 catalogue browse | 2 equalities + `ORDER BY base_price LIMIT` | `products(category_id, is_active, base_price)` | filesort removed, stops after 20 index entries |
| Q4 out of stock | equality + equality, selects `product_id` | `inventory(warehouse_code, quantity_available, product_id)` | covering index (`Using index`); gain is small because the table has only 2,000 rows — honest "limited benefit" example |
| Q5 payments report | equality + date range + group | `payments(payment_status, paid_at)` | full scan → range |
| Q6 top products | 3-table join, range on orders | same `orders(order_status, order_date)` | fewer orders enter the join; join order and `Using temporary; Using filesort` for the final aggregation remain (inherent: sorting by an aggregate) |

**Step 2 — measurement.** `app/benchmark.py` runs each query 5 warm-up + 30 timed times and records median/p95 latency plus **handler reads** (rows touched in the storage engine) and **sort rows**. The latter two are deterministic and explain *why* a plan is cheaper, independent of machine noise.

**Step 3 — rewrites and hashing (`10_rewrites_and_hash.sql`).**
| Rewrite | Bad form | Good form | Reason |
|---|---|---|---|
| R1 | `WHERE YEAR(order_date)=2026 AND MONTH(order_date)=3` | `order_date >= '2026-03-01' AND order_date < '2026-04-01'` | function on the column makes the predicate non-sargable → no index range |
| R2 | `LIKE '%Laptop%'` | `LIKE '14-inch%'` or `MATCH() AGAINST()` with FULLTEXT | a B-tree is sorted from the first character |
| R3 | IN / EXISTS / JOIN+DISTINCT | compare three plans | semi-join conversion usually makes them equal |
| R4 | select a column outside the index | select only indexed columns | covering index avoids row lookups |
| H | MEMORY table with HASH vs BTREE index | equality uses both; **range and ORDER BY only the B-tree** | hash destroys key order |

## 4. Query-execution reading guide (what to look at in your output)
`type`: ALL → full scan; ref/range → index. `key`: chosen index. `rows`: estimate. `Extra`: `Using filesort`, `Using temporary`, `Using index` (covering), `Using where`. `EXPLAIN ANALYZE` adds actual time and actual rows per node — compare actual vs estimated rows to spot stale statistics.

## 5. Decisions and trade-offs
* **Dropped** `idx_payments_order_status (order_id, payment_status, paid_at)` from the earlier proposal: `payments.order_id` already has the FK index and an order has only a few payments, so the wider index would cost writes for no read gain.
* **Dropped** the "low stock" index on `(warehouse_code, quantity_available, reorder_level)`: `quantity_available <= reorder_level` compares two columns, which a B-tree cannot turn into a range. The correct fix, if low-stock queries get slow, is a **generated column** `stock_gap = quantity_available - reorder_level` with an index on it.
* Creating `orders(user_id, order_date)` makes the implicit FK index on `user_id` redundant; MySQL may drop the implicit one itself — verify with `SHOW INDEX FROM orders`.
* Test an index before dropping it with `ALTER INDEX … INVISIBLE` (reversible, no rebuild).
* **Storage design:** `08` §0b prints data vs index size per table; record the growth of `index_mb` after `09` — that is the price of the speed-up. Page size 16 KB; narrow keys (BIGINT, DECIMAL) keep secondary indexes small because every secondary leaf entry repeats the PK. `ENUM` columns are 1 byte each, which keeps `orders` rows narrow.
* Write cost: `07_bulk_data.sql` loads *before* the indexes exist on purpose (bulk-load then index is faster than maintaining indexes during the load).

## 6. Measured results — fill in from your run
`python app/benchmark.py --compare` writes `results/benchmark_comparison.md`. Paste it here:

| Query | before ms | after ms | speed-up | handler reads before | after | sort rows before | after |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q1 order history | | | | | | | |
| Q2 monthly paid orders | | | | | | | |
| Q3 catalogue browse | | | | | | | |
| Q4 out of stock | | | | | | | |
| Q5 payments report | | | | | | | |
| Q6 top products | | | | | | | |

Storage (from `08` §0b): `orders` index_mb before ___ → after ___; `products` ___ → ___; `payments` ___ → ___.

## 7. Part 3 — Evolution and integration
Same database and tables as Blocks 1–3; the bulk data respects all Block 3 constraints (composite FK, one default address, unique order lines) and the Block 2 triggers are restored afterwards, so Block 5's `sp_place_order` runs on a realistically sized database and the CLI/`benchmark.py` share `app/db.py`.

## 8. Milestone reflection log
**1. The old tuning script could not run** — *Changed:* rewritten as `08`/`09`. *Failed:* it referenced `orders.status` and `orders.ordered_at` → ERROR 1054 on `EXPLAIN` and ERROR 1072 on `CREATE INDEX`. *Why:* column names from an earlier design were not updated when Block 2 fixed `04`/`05` (the report said so, but `03_indexes_and_tuning.sql` was missed). *Alternative:* script generated from the real schema; verify with `information_schema`.
**2. Tuning a 4-row database proves nothing** — *Failed:* before/after `EXPLAIN` would look the same (scan is cheapest). *Why:* cost-based optimiser. *Alternative:* deterministic bulk data (`07`).
**3. Per-row triggers during bulk load** — *Problem:* ≈270,000 trigger executions. *Alternative:* drop triggers, set-based totals, re-create triggers (and verify totals with a consistency query).
**4. Recursive CTE depth** — *Failed without a fix:* `cte_max_recursion_depth` defaults to 1000, so generating 100,000 numbers would stop with an error. *Alternative:* `SET SESSION cte_max_recursion_depth = 200000`.
**5. Unsargable low-stock comparison** — see §5.

## 9. A1 deliverables — Milestone 4
| Requirement | Status |
|---|---|
| Indexing strategies (B-trees, hashing) | ✅ `09`, `10` (hash demo on MEMORY engine) |
| Query execution plan analysis | ✅ `08` (`EXPLAIN`, `EXPLAIN ANALYZE`) |
| Performance tuning: query rewriting, indexing | ✅ `10`, `09` |
| Storage design considerations | ✅ §2, §5, storage query |
| Performance comparison before vs after | ⏳ tooling ready; **numbers come from your run (§6)** |
