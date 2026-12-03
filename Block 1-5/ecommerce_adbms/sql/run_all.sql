-- ============================================================
-- run_all.sql : rebuild the whole ecommerce_adbms project, blocks 1-5
--
-- HOW TO RUN (Windows PowerShell / any shell) from the PROJECT ROOT folder
-- (the folder that contains sql/ and app/):
--
--     mysql -u root -p --local-infile=0
--     mysql> source sql/run_all.sql
--
-- Do NOT use  mysql -u root -p < sql/run_all.sql  in PowerShell: the '<'
-- operator is reserved there. Inside the mysql prompt SOURCE works everywhere.
-- Optional: capture the full output for your report with   tee results/run_all_output.txt
--
-- The script stops at the first error. Copy the error text into the
-- "Run log" section of the matching report.
-- ============================================================

SELECT '### BLOCK 1  schema + seed + basic queries + integrity tests' AS stage;
SOURCE sql/01_schema_and_seed.sql;
SOURCE sql/02_basic_queries.sql;

SELECT '### BLOCK 2  advanced SQL, views, procedures, triggers' AS stage;
SOURCE sql/03_advanced_queries.sql;
SOURCE sql/04_views_and_procedures.sql;
SOURCE sql/05_triggers.sql;

SELECT '### BLOCK 3  normalisation migration' AS stage;
SOURCE sql/06_normalization.sql;

SELECT '### BLOCK 4  bulk data, baseline plans, indexes, plans after indexing, rewrites' AS stage;
SOURCE sql/07_bulk_data.sql;
SELECT '>>> WORKLOAD PLANS: BEFORE INDEXES' AS phase;
SOURCE sql/08_workload_explain.sql;
SOURCE sql/09_create_indexes.sql;
SELECT '>>> WORKLOAD PLANS: AFTER INDEXES' AS phase;
SOURCE sql/08_workload_explain.sql;
SOURCE sql/10_rewrites_and_hash.sql;

SELECT '### BLOCK 5  transactions, recovery' AS stage;
SOURCE sql/11_transactions.sql;
SOURCE sql/13_recovery.sql;

SELECT 'DONE. For BEFORE/AFTER timings use run_step1_until_baseline.sql and run_step2_after_baseline.sql instead of this file.' AS next_step;
