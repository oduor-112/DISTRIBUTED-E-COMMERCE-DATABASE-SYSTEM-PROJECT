# Block 2 Report — Query Systems & Application Integration (Milestone 2, Weeks 4–5)

- **Group members:** Gary Moss, Leon Muuo, Brian Sigei, Gregory Oduor
- **Engine:** MySQL 8.0 / InnoDB, schema `ecommerce_adbms`
- **Files:** `sql/03_advanced_queries.sql`, `sql/04_views_and_procedures.sql`, `sql/05_triggers.sql`, `app/cli.py`, `app/db.py`
- **Revision note:** the first Block 2 report mixed in indexing (Block 4) and transactions (Block 5) and was missing items A1 requires for Milestone 2: nested queries/aggregation, **triggers**, an **application interface**, and a **query performance discussion**. Those are added; the indexing and transaction material moved to Blocks 4 and 5.

## 1. Weekly schedule coverage

| Week | Topic | Where covered |
|---|---|---|
| 4 | Complex and nested queries; views, triggers, schema modification; embedded SQL and application integration | `03_advanced_queries.sql` (A, B, C), `04_…`, `05_triggers.sql`, `app/cli.py` |
| 5 | Relational algebra/calculus, query equivalence and optimisation foundations | relational-algebra comments in `03`, §3.3 below, equivalent-form `EXPLAIN`s in `03` §D |

## 2. Part 1 — Conceptual notes
* **Joins:** inner, left (preserve unmatched left rows), self-join, anti-join (`LEFT JOIN … IS NULL` / `NOT EXISTS`).
* **Subqueries:** scalar, `IN`, `EXISTS`, correlated, derived tables. `NOT IN` is unsafe with NULLs (three-valued logic) → prefer `NOT EXISTS`.
* **Aggregation:** `GROUP BY`/`HAVING` (HAVING filters groups, WHERE filters rows), `WITH ROLLUP`, window functions (`SUM() OVER`, `RANK()`), recursive CTE for hierarchies.
* **Views:** stored named queries = external schema level; give logical data independence and a place to hide join logic. **Triggers:** event-condition-action rules run by the DBMS. **Stored procedures:** server-side parameterised programs.
* **Relational algebra (Week 5):** σ selection, π projection, ⋈ join, γ grouping. Example: Q "units sold per product" = γ_{product_id; SUM(quantity)}(order_items ⋈ products). The optimiser rewrites SQL into such trees and applies equivalences (push σ below ⋈, reorder joins) — see §3.3.

## 3. Part 2 — System implementation

### 3.1 Queries (`03_advanced_queries.sql`)
A joins (4-table inner, left, self, anti-join) · B nested (scalar, IN, NOT EXISTS, correlated, derived table) · C aggregation (GROUP BY/HAVING, ROLLUP, window functions, recursive category tree) · D correctness/efficiency notes.

### 3.2 Views, procedures, triggers
| Object | Purpose |
|---|---|
| `vw_customer_order_summary` | one row per order with line count, units, amount paid |
| `vw_warehouse_stock_status` | `OUT_OF_STOCK / LOW_STOCK / HEALTHY` per warehouse row |
| `vw_product_sales` | units and revenue per product, cancelled orders excluded |
| `sp_get_user_order_history(user)`, `sp_get_order_details(order)`, `sp_restock_product(...)` | encapsulated access paths used by the CLI |
| `trg_order_items_bi` | refuses lines for inactive products |
| `trg_order_items_ai/au/ad` | keep derived `orders.total_amount` equal to the sum of its lines |
| `trg_payments_ai/au` | pending order becomes `paid` once completed payments cover the total |
| `trg_inventory_au` | writes every stock change to `inventory_audit` |

**Application interface (`app/cli.py`):** Python + `mysql-connector-python`; sub-commands `products`, `orders`, `order`, `stock`, `report`, `place-order`, `transfer`. All values are bound parameters (no string concatenation → no SQL injection). Connection settings come from environment variables (no password in Git). `autocommit` is switched on explicitly because the connector defaults to off, which would keep a read snapshot open.

### 3.3 Query performance discussion
* `IN (subquery)`, `EXISTS` and `JOIN … DISTINCT` return the same rows; MySQL 8 converts the first two to a semi-join, so plans are normally equivalent (compare the three `EXPLAIN`s in `03` §D1). Choice matters more for readability and NULL-safety than speed.
* **Fan-out trap (correctness *and* performance):** joining two child tables of the same parent multiplies rows (2 lines × 1 payment = 2 payment rows). Fix: aggregate each child separately in a derived table, then join (how the view is built now). This is also cheaper — fewer rows are joined.
* Views are not materialised: the view query is merged into the outer query, so a view is as fast as the SQL inside it; slow views are fixed with indexes (Block 4), not by the view.
* Correlated subqueries run once per outer row in the naïve model; the optimiser unnests many of them. Prefer window functions or a grouped derived table when it reads cleanly.

## 4. Part 3 — System evolution and integration
Extends Block 1 without altering tables. Triggers introduce a rule that later blocks rely on: `orders.total_amount` is **derived** (Block 3 keeps it deliberately), `trg_payments_ai` is what makes `sp_place_order` (Block 5) end with a `paid` order, and `inventory_audit` is the application-level log used in Block 5 recovery. `05_triggers.sql` is idempotent because the Block 4 bulk loader drops/recreates the order triggers.

## 5. Milestone reflection log

**1. Wrong column names (`o.status`, `o.ordered_at`)** — *Changed:* views/procedures use `order_status` and `order_date` (confirmed with `SHOW COLUMNS FROM orders`). *Failed:* ERROR 1054 unknown column. *Why:* scripts were written from memory of an earlier design. *Alternative:* the first fix used run-time column discovery (`PREPARE`/`EXECUTE`); this was **replaced with plain SQL** because the schema is fixed and dynamic SQL hides logic (A1: no black-box use).

**2. Payment method ENUM (ERROR 1265)** — *Changed:* use an allowed value (`card`). *Failed:* insert rejected with "Data truncated". *Why:* ENUM allows only the listed values. *Alternative:* validate in the procedure (Block 5 `sp_place_order`) instead of parsing `COLUMN_TYPE`.

**3. (group review) `vw_customer_order_summary` returned wrong numbers** — *Changed:* each child table is pre-aggregated. *Failed:* order 1 showed `amount_paid = 153600.00` (should be 76800.00) and `total_units = 1` (should be 2). *Why:* join fan-out (two lines × one payment) and `SUM(DISTINCT quantity)` collapsing equal quantities. *Alternative:* derived tables per child; expected values are written next to the verification query in `04`.

**4. (group review) triggers and application interface were missing** — A1 lists both for Milestone 2. Added `05_triggers.sql` and `app/cli.py`.

## 6. A1 deliverables — Milestone 2
| Deliverable / requirement | Status |
|---|---|
| Advanced SQL: joins, nested queries, aggregation | ✅ `03_advanced_queries.sql` |
| Views, triggers, stored procedures | ✅ `04_…`, `05_triggers.sql` |
| Embedded SQL / API-based interaction; CLI | ✅ `app/cli.py` |
| Query correctness and efficiency; performance discussion | ✅ §3.3, `03` §D |
| Functional query subsystem | ✅ |

## 7. Run log (fill in after you run it)
Expected checks: `vw_customer_order_summary` order 1 → 2 lines / 2 units / 76800.00 paid; trigger demo totals 6300.00 then `paid`; `audit_rows_after_rollback = 0`. Paste actual output and any errors here.
