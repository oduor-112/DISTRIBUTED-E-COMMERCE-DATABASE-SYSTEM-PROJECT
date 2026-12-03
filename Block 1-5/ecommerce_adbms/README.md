# ICS 2404 ADBMS — Distributed E-Commerce Database (`ecommerce_adbms`)

One continuous system evolved over six milestones (this package: **Blocks 1–5**; Block 6 — distribution, data warehouse/ETL, analytics, innovation — comes next).
Engine: MySQL 8.0 (InnoDB). Application layer: Python 3 + `mysql-connector-python`.

## Problem definition
An online shop needs a database that stores users, addresses, a category hierarchy, products, per-warehouse stock, orders, order lines and payments; answers reporting queries quickly; never oversells stock under concurrent checkouts; and can be recovered after failures.

## Folder map
| Path | Block | Content |
|---|---|---|
| `sql/01_schema_and_seed.sql`, `02_basic_queries.sql` | 1 | schema, seed data, basic SQL, automated integrity tests |
| `sql/03_advanced_queries.sql`, `04_views_and_procedures.sql`, `05_triggers.sql`, `app/cli.py` | 2 | advanced SQL, views, procedures, triggers, CLI |
| `sql/06_normalization.sql`, `docs/*.png` | 3 | BCNF migration, ER/EER diagrams, data dictionary |
| `sql/07_bulk_data.sql`, `08_workload_explain.sql`, `09_create_indexes.sql`, `10_rewrites_and_hash.sql`, `app/benchmark.py` | 4 | data volume, plans, indexes, rewrites, hash demo, timing |
| `sql/11_transactions.sql`, `12_concurrency_demos.sql`, `13_recovery.sql`, `app/stress_test.py`, `docs/recovery_runbook.md` | 5 | ACID procedures, locking/deadlock demos, recovery |
| `reports/` | all | `block1..5_report.md`, `A1_compliance_checklist.md`, `weekly_schedule_alignment.md` |

## Setup (Windows PowerShell)
```powershell
pip install -r requirements.txt
$env:DB_PASSWORD = "your-mysql-password"      # never commit passwords
mysql -u root -p
```
Inside the mysql prompt, **from the project root** (relative `source` paths):
```sql
source sql/run_all.sql
```
`run_all.sql` rebuilds everything from scratch (it starts with `DROP DATABASE`). Use `tee results/run_all_output.txt` first to keep the output for your reports.
Do not use `mysql < file.sql` in PowerShell (`<` is reserved) — use `source`.

## Block 4 timing procedure (before/after)
```text
mysql> source sql/run_step1_until_baseline.sql
python app/benchmark.py --phase before
mysql> source sql/run_step2_after_baseline.sql
python app/benchmark.py --phase after
python app/benchmark.py --compare            -> results/benchmark_comparison.md
```

## Block 5 tests
```text
python app/stress_test.py --mode oversell --threads 40 --stock 10
python app/stress_test.py --mode deadlock --threads 8 --iterations 40
```
Manual two-session demos: `sql/12_concurrency_demos.sql`. Recovery: `docs/recovery_runbook.md`.

## CLI
```text
python app/cli.py products --limit 10
python app/cli.py orders --user 1
python app/cli.py place-order --user 1 --address 1 --product 2 --qty 1 --warehouse WH-NBO-01 --method card
python app/cli.py stock --health LOW_STOCK
python app/cli.py report
```

## Status of verification
The scripts were written and cross-checked by reading, but **were not executed against a live MySQL server** when this package was produced (Python files were compile-checked only). Run `run_all.sql`, paste any error into the "Run log" of the matching report, and fix forward; sections marked "fill in from your run" in `reports/block4_report.md` and `block5_report.md` need your measured output.
