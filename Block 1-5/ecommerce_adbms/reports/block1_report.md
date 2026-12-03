# Block 1 Report — Data Modeling & Relational Foundations (Milestone 1, Weeks 1–3)

- **Group members:** Gary Moss, Leon Muuo, Brian Sigei, Gregory Oduor
- **System (fixed for all six blocks):** Distributed E-Commerce Database System — schema `ecommerce_adbms`, MySQL 8.0 / InnoDB
- **Files:** `sql/01_schema_and_seed.sql`, `sql/02_basic_queries.sql`, `docs/er_block1.png`, `docs/er_diagram.md`
- **Revision note:** this replaces the earlier Block 1 report. Added: ER diagram (an A1 deliverable that was missing), constraint analysis table, automated integrity tests, weekly-schedule mapping, and the corrected duplicate-email test.

## 1. Weekly schedule coverage

| Week | Topic (schedule) | Where it is covered |
|---|---|---|
| 1 | Databases, DBMS architecture, data models, schemas, data independence | §2 notes; three-schema view: tables = logical level, views (Block 2) = external level, InnoDB files = internal level |
| 2 | Relational model, integrity constraints, constraint enforcement | §2, §4; `02_basic_queries.sql` §3 (automated tests) |
| 3 | SQL: DDL, data types, constraint specification, basic queries | `01_schema_and_seed.sql`, `02_basic_queries.sql` |

## 2. Part 1 — Conceptual notes
* **Relational model:** a relation is a set of tuples over named, typed attributes; a table is its SQL implementation. Keys: superkey → candidate key → primary key; foreign keys give referential integrity.
* **Integrity classes:** entity (PK not NULL/unique), referential (FK must match a parent row), domain (types, ENUM, CHECK), user-defined (CHECK, triggers).
* **Referential actions:** `RESTRICT` (refuse), `CASCADE` (propagate), `SET NULL`. Choice depends on whether the child has meaning without the parent.
* **Data independence:** logical (add columns/tables without breaking apps — exploited in Block 3 with `vw_address_full`) and physical (indexes/storage change without touching queries — Block 4).

## 3. Part 2 — System implementation
Eight tables (Block 1 baseline; see ER diagram): `users`, `addresses`, `categories` (self-referencing), `products`, `inventory`, `orders`, `order_items`, `payments`.

**Design decisions**
* Addresses separated from users (1:N) — several addresses per user, one default.
* `categories.parent_category_id` self-FK — arbitrary-depth hierarchy (adjacency list; cheap writes, recursive CTE for reads).
* `inventory` is a separate table keyed by `(product_id, warehouse_code)` — stock per warehouse, not per product.
* `order_items.unit_price` **snapshots** the price at purchase time, so changing `products.base_price` never rewrites history.
* Surrogate `BIGINT UNSIGNED AUTO_INCREMENT` keys; natural keys (`email`, `sku`) kept as `UNIQUE`.

**Constraint analysis**

| Table | PK | Other keys | CHECK / domain | FK actions |
|---|---|---|---|---|
| users | user_id | UNIQUE email | role ENUM(customer, seller, admin) | — |
| addresses | address_id | — | — | user → CASCADE/CASCADE |
| categories | category_id | UNIQUE name | — | parent → SET NULL |
| products | product_id | UNIQUE sku | base_price ≥ 0 | category → RESTRICT |
| inventory | inventory_id | UNIQUE (product_id, warehouse_code) | quantity ≥ 0, reorder ≥ 0 | product → RESTRICT |
| orders | order_id | — | total ≥ 0; status ENUM | user, address → RESTRICT |
| order_items | order_item_id | — | quantity > 0, unit_price ≥ 0 | order → CASCADE, product → RESTRICT |
| payments | payment_id | — | amount ≥ 0; method/status ENUM | order → RESTRICT |

**Integrity enforcement is tested, not only declared:** `02_basic_queries.sql` runs nine statements that must be rejected (negative price, duplicate email, duplicate SKU, duplicate stock row, negative stock, zero quantity, orphan order, invalid role, delete of a referenced product) and prints one result table (`REJECTED (OK)` / `NOT REJECTED (BUG)` with the MySQL error number).

## 4. Part 3 — System evolution and integration
Block 1 is the base layer: Block 2 adds views/triggers/procedures on these tables, Block 3 normalises them (`addresses`, `inventory`, `orders`, `order_items` are altered, nothing is dropped), Blocks 4–5 add volume, indexes and transactions on the same schema. `01_schema_and_seed.sql` is unchanged since the first delivery apart from being re-run from a clean `DROP DATABASE`.

## 5. Milestone reflection log (A1: what changed / failed / why / alternative)

**1. `git` and `mysql` not recognised in PowerShell**
* *What changed:* added Git `cmd` and MySQL `bin` folders to the Windows `PATH`, restarted VS Code.
* *What failed:* `git --version` / `mysql --version` → `CommandNotFoundException`.
* *Why:* both were installed, but their folders were not on `PATH`.
* *Alternative:* located the executables with `Get-ChildItem`, then fixed `PATH` permanently (instead of typing full paths each time).

**2. Re-running the schema script failed with ERROR 1050**
* *What changed:* `DROP DATABASE IF EXISTS ecommerce_adbms;` added at the top of `01_schema_and_seed.sql`.
* *What failed:* `Table 'users' already exists`; also `>>` redirection in PowerShell produced extra prompts.
* *Why:* `CREATE DATABASE IF NOT EXISTS` keeps the old database and its tables.
* *Alternative:* explicit reset at the top of the script, and running scripts with `source` from inside the mysql client (PowerShell reserves `<`).

**3. (found in the group review) the duplicate-email test could not fail**
* *What changed:* test now uses a real seeded address (`gary.moss@gmail.com`); all nine tests are automated.
* *What failed:* the old test inserted `amina.ochieng@example.com`, which is not in the seed data, so the INSERT would have *succeeded* and silently proved nothing.
* *Why:* the test data was written for an earlier seed set.
* *Alternative:* a self-checking test table whose outcome column flags `NOT REJECTED (BUG)`.

## 6. A1 deliverables — Milestone 1
| Deliverable | Status |
|---|---|
| Working relational schema | ✅ `01_schema_and_seed.sql` |
| ER/EER diagram | ✅ `docs/er_block1.png` (was missing) |
| Schema justification and constraint analysis | ✅ §3 |
| Entity identification, PK/FK, DDL + simple queries, integrity | ✅ |

## 7. Run log (fill in after you run it)
Paste the `constraint_test_results` table and any error you hit here.
