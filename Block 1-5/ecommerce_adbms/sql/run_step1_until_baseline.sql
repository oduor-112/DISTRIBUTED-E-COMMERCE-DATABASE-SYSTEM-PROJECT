-- ============================================================
-- Two-step procedure for the Block 4 BEFORE/AFTER timing comparison.
-- STEP 1 (this file): build everything up to the baseline (no new indexes yet).
--   mysql> source sql/run_step1_until_baseline.sql
-- Then, in the OS shell:
--   python app/benchmark.py --phase before
-- STEP 2:
--   mysql> source sql/run_step2_after_baseline.sql
--   python app/benchmark.py --phase after
--   python app/benchmark.py --compare
-- ============================================================
SOURCE sql/01_schema_and_seed.sql;
SOURCE sql/02_basic_queries.sql;
SOURCE sql/03_advanced_queries.sql;
SOURCE sql/04_views_and_procedures.sql;
SOURCE sql/05_triggers.sql;
SOURCE sql/06_normalization.sql;
SOURCE sql/07_bulk_data.sql;
SELECT '>>> WORKLOAD PLANS: BEFORE INDEXES' AS phase;
SOURCE sql/08_workload_explain.sql;
SELECT 'STEP 1 DONE: now run  python app/benchmark.py --phase before' AS next_step;
