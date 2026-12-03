# A1 compliance check — Blocks 1–5 (against `A1__ICS_2404_ADBMS_TASKS.pdf` and `A2__ICS2404_Blocks.pdf`)

Legend: ✅ present in this package · ⏳ tooling present, result must come from your run · ➖ not in scope yet (Block 6)

## Milestone 1 (Block 1)
| A1 requirement | Status | Where |
|---|---|---|
| Entity identification, relational schema design | ✅ | `01_schema_and_seed.sql`, `block1_report.md` §3 |
| Primary and foreign key constraints | ✅ | `01` |
| Basic SQL (DDL + simple queries) | ✅ | `01`, `02` |
| Data integrity enforcement | ✅ | CHECK/UNIQUE/ENUM/FK + automated tests in `02` |
| Working schema | ✅ | `01` |
| **ER/EER diagram** | ✅ *(was missing)* | `docs/er_block1.png` |
| Schema justification + constraint analysis | ✅ | `block1_report.md` |

## Milestone 2 (Block 2)
| A1 requirement | Status | Where |
|---|---|---|
| Advanced SQL (joins, nested queries, aggregation) | ✅ *(was missing)* | `03_advanced_queries.sql` |
| Views | ✅ (fixed: wrong totals) | `04` |
| **Triggers** | ✅ *(was missing)* | `05_triggers.sql` |
| Stored procedures | ✅ | `04`, `11` |
| **Embedded SQL / API interaction; application interface (CLI)** | ✅ *(was missing)* | `app/cli.py` |
| Query correctness and efficiency; **performance discussion** | ✅ *(was missing)* | `03` §D, `block2_report.md` §3.3 |

## Milestone 3 (Block 3)
| A1 requirement | Status | Where |
|---|---|---|
| ER/EER refinement and mapping | ✅ | `eer_block3.png`, `block3_report.md` §3 |
| Normalisation to BCNF or higher | ✅ | `block3_report.md` §4, `06_normalization.sql` |
| Functional dependency analysis | ✅ | `block3_report.md` §4 |
| Schema decomposition and redesign | ✅ | `06_normalization.sql` (N1–N5) |
| Optimised schema, normalisation report, trade-off analysis | ✅ | `block3_report.md` §5 |

## Milestone 4 (Block 4)
| A1 requirement | Status | Where |
|---|---|---|
| Indexing strategies (B-trees, hashing) | ✅ | `09`, `10` |
| Query execution plan analysis | ✅ | `08` |
| Performance tuning (rewriting, indexing) | ✅ | `10`, `09` |
| Storage design considerations | ✅ | `block4_report.md` §2/§5, `08` §0b |
| Performance comparison before vs after | ⏳ | `app/benchmark.py`, fill `block4_report.md` §6 |

## Milestone 5 (Block 5)
| A1 requirement | Status | Where |
|---|---|---|
| Transaction implementation (ACID) | ✅ | `11` |
| Concurrency control | ✅ | `11`, `12`, `stress_test.py` |
| Deadlock handling strategy | ✅ | `block5_report.md` §4, `sp_transfer_stock` |
| Recovery mechanisms (logging, rollback) | ✅ | `13`, `docs/recovery_runbook.md` |
| Failure and recovery analysis | ✅ (evidence ⏳ from your run) | `block5_report.md` §6, §9 |

## Non-negotiable rules (A1 §5)
| Rule | Status |
|---|---|
| One topic, one continuous evolving system | ✅ same schema altered, never restarted (Block 3 uses ALTER; scripts re-run from `01` only for rebuilds) |
| No black-box use of DBMS features without explanation | ✅ explanations in every report; the dynamic-SQL "adapting" code was removed |
| Each milestone: what changed / failed / why / alternative | ✅ reflection log in every report. **Honest limit:** entries for Blocks 3–5 marked "found in review" are design-level problems, not errors you ran into — add your real run errors to the Run log |

## A2 submission rules (check manually)
* **Group size:** A1 says groups of **3**; your reports list **4** members. Confirm with the lecturer.
* Each member needs an individual GitHub repo, regularly updated; the group leader pushes the consolidated project to the class repository.
* **No student registration numbers anywhere in the repository** (none are in these files; also check commit history, screenshots, PDFs).
* Each member submits `StudentName_RegistrationNumber.pdf` (group name, individual name, reg. no., repo link) to Google Classroom — registration number goes in the PDF only, never in Git.
* Each block presentation: Part 1 conceptual notes, Part 2 implementation demo, Part 3 evolution/integration. All members must be able to explain the whole system. Each report's sections follow that order.
* Block 6 (distribution/replication/partitioning, ETL + data warehouse, analytics, an innovation) is **not** included.
