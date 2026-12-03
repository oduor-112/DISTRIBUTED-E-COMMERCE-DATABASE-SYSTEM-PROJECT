# Block 3 Report — Conceptual Design & Schema Optimisation (Milestone 3, Weeks 6–7; normalisation theory from Week 10)

- **Group members:** Gary Moss, Leon Muuo, Brian Sigei, Gregory Oduor
- **Files:** `sql/06_normalization.sql`, `docs/eer_block3.png`, `docs/er_diagram.md`
- **A1 deliverables:** optimised schema design · normalisation report (this document) · design trade-off analysis (§5)

## 1. Weekly schedule coverage
| Week | Topic | Where |
|---|---|---|
| 6 | ER modelling, enhanced ER (specialisation, inheritance), UML approaches | `docs/er_diagram.md` EER notes, `eer_block3.png` |
| 7 | ER/EER → relational mapping, design methodology, metadata | §3 mapping table, data-dictionary queries at the end of `06_normalization.sql` |
| 10 (pulled forward by A1) | Functional dependencies, normal forms 1NF–BCNF, decomposition | §2, §4 |

## 2. Part 1 — Conceptual notes
* **Functional dependency (FD)** X → Y: equal X-values imply equal Y-values. A closure X⁺ gives all attributes determined by X; a **candidate key** is a minimal X with X⁺ = all attributes.
* **1NF** atomic values, no repeating groups · **2NF** no partial dependency on part of a composite key · **3NF** no transitive dependency (non-prime attribute → non-prime attribute) · **BCNF** every non-trivial FD X → Y has X a superkey · **4NF** no non-trivial multivalued dependency unless on a superkey.
* **Decomposition must be lossless** (the natural join of the parts returns exactly the original: guaranteed when the common attributes form a key of one part) and ideally **dependency-preserving**. BCNF always has a lossless decomposition, but may lose an FD; 3NF always has both.
* **Normalise, then denormalise on purpose:** normalisation removes update/insert/delete anomalies; controlled redundancy is accepted only where reads dominate and the copy is maintained by the DBMS.

## 3. Part 2 — EER → relational mapping (summary)
| EER construct | Mapping used |
|---|---|
| strong entity | table with surrogate PK + natural key as UNIQUE |
| 1:N relationship | FK on the N side (`addresses.user_id`, `orders.user_id`, `products.category_id` …) |
| M:N relationship | associative table (`order_items`: orders↔products; `inventory`: products↔warehouses) |
| recursive 1:N | self FK `categories.parent_category_id` |
| specialisation (customer/seller/admin) | single table + discriminator `users.role` (sub-types have no own attributes) |
| derived attribute | `orders.total_amount`, kept and trigger-maintained (see N6) |
| composite/multivalued attribute | address split into street/city (own table), a user's several addresses = separate rows |

## 4. Part 2 — Functional-dependency analysis and BCNF check (Block 1 schema)
"PK" = primary key, "CK" = other candidate key.

| Table | Candidate keys | Non-trivial FDs | BCNF? |
|---|---|---|---|
| users | PK user_id, CK email | user_id → all; email → all | ✅ both determinants are keys |
| addresses | PK address_id | address_id → user_id, street, city, country; **city → country** (assumed domain rule) | ❌ **3NF violation**: country depends on non-key `city` (transitive) |
| categories | PK category_id, CK name | category_id → name, parent; name → all | ✅ |
| products | PK product_id, CK sku | product_id → all; sku → all | ✅ |
| inventory | PK inventory_id, CK (product_id, warehouse_code) | inventory_id → all; (product_id, warehouse_code) → quantity, reorder | ✅ — but `warehouse_code` has no entity of its own (modelling gap, N2) |
| orders | PK order_id | order_id → all; `total_amount` is *computed* from order_items | ✅ formally, but derived redundancy (N6) and unconstrained `shipping_address_id` (N3) |
| order_items | PK order_item_id | order_item_id → all | ✅ — but (order_id, product_id) was not unique (N5) |
| payments | PK payment_id | payment_id → all | ✅ |

**Not a violation (and why):** `order_items.unit_price` looks like it duplicates `products.base_price`, but the FD product_id → price does **not** hold over time. It is a historical fact about the sale (a snapshot), so removing it would corrupt past orders.
**4NF:** no table stores two independent multivalued facts (a user's addresses and a user's orders live in separate tables), so no MVD problem. 5NF: all join dependencies are implied by keys.

## 5. Part 2 — Changes made (`06_normalization.sql`) and trade-off analysis

| # | Problem found | Change | Trade-off accepted |
|---|---|---|---|
| N1 | city → country transitive dependency; "Nairobi/Kenya" repeated on every address, typo = inconsistent data | `countries`, `cities`, `addresses.city_id`; view `vw_address_full` restores the old shape | +2 joins to show a full address; mitigated by the view. Assumes city names are unique *within* a country (UNIQUE country+name), which is the correct real-world rule |
| N2 | `warehouse_code` is free text — typo creates a phantom warehouse; no place for warehouse name/location | `warehouses` table + FK from `inventory` | one more join in the stock view |
| N3 | an order could ship to *another user's* address | UNIQUE (address_id, user_id) on addresses and composite FK `(shipping_address_id, user_id)` on orders | wider FK/index; far stronger integrity than application checks |
| N4 | several default addresses per user possible | VIRTUAL generated column `default_owner_id = IF(is_default, user_id, NULL)` + UNIQUE | MySQL has no partial unique index; NULLs are ignored by UNIQUE, which is exactly what is needed. VIRTUAL (not STORED) because a STORED column may not sit on a base column with a CASCADE FK |
| N5 | same product could appear on two lines of one order | UNIQUE (order_id, product_id) | the application must add quantity instead of a second line |
| N6 | `orders.total_amount` is derived data | **kept** (controlled denormalisation), maintained by triggers (Block 2) and checked by a query | redundancy + trigger cost on writes, in exchange for O(1) order totals on the hottest read path |

Other design decisions considered and **not** taken:
* `ENUM` vs lookup tables for status/role/method — ENUM kept: tiny stable domain, no join, readable; a lookup table wins only if values must change at runtime without DDL.
* Closure table / nested sets vs adjacency list for categories — adjacency list kept: writes are trivial and depth is small; recursive CTE handles reads.
* Separate `sellers` table for the seller specialisation — not yet: no seller-only attributes exist.
* BCNF vs dependency preservation: every table is in BCNF **and** all FDs are preserved here (each FD lives inside one table), so no compromise was needed.

**Lossless-join evidence:** before the split the script snapshots `addresses`; after it, a query joins the decomposed tables back and counts mismatching rows (expected `0`).

## 6. Part 3 — System evolution and integration
Only ALTERs/new tables: nothing from Blocks 1–2 is dropped. Views that exposed `addresses.city/country` are replaced by `vw_address_full`; `vw_warehouse_stock_status` gains warehouse name/city. Block 4's bulk loader and Block 5's `sp_place_order` are written against this normalised schema; the composite FK is what makes the Block 5 failure-injection test (wrong user's address → error 1452 *after* the stock was decremented) possible.

## 7. Milestone reflection log
**1. Generated-column unique index** — *Changed:* chose VIRTUAL + UNIQUE for "one default address". *Could fail:* a STORED column on `user_id` raises error 3104 because `addresses.user_id` has `ON UPDATE CASCADE`. *Why:* MySQL forbids CASCADE/SET NULL actions on base columns of STORED generated columns. *Alternative:* VIRTUAL column (used), or a BEFORE INSERT/UPDATE trigger that rejects a second default (heavier, race-prone without locking).
**2. Replacing a foreign key** — *Changed:* `fk_orders_address` is dropped and replaced by the composite `fk_orders_user_address`. *Why:* keeping both would be harmless but redundant (the single-column FK adds nothing once the composite one exists) and doubles the checking work on every insert. *Alternative:* one `ALTER TABLE` doing both steps.
**3. Existing data must satisfy new constraints** — seed orders 1 and 2 ship to their own user's address, so the composite FK can be added without cleaning. On a database with bad rows, the `ALTER` would fail with error 1452 — find offenders first with the "cross_user_shipments" query.
**4. (group review) the Block 1 report never analysed normal forms** — added §4.

## 8. A1 deliverables — Milestone 3
| Requirement | Status |
|---|---|
| ER/EER refinement and mapping | ✅ §3, `eer_block3.png` |
| Normalisation to BCNF or higher | ✅ §4, all tables BCNF after N1–N5 |
| Functional dependency analysis | ✅ §4 |
| Schema decomposition and redesign | ✅ N1, N2 (`06_normalization.sql`) |
| Optimised schema design / normalisation report / trade-off analysis | ✅ files, §4, §5 |

## 9. Run log (fill in after you run it)
Expected: FD test returns no rows; `mismatched_rows_expect_0 = 0`; cross-user shipments = 0; the four commented "must fail" statements raise 1062 / 1452 / 1062 / 1452. Paste actual output here.
