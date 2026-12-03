-- STEP 2 of the Block 4 timing procedure (see run_step1_until_baseline.sql).
SOURCE sql/09_create_indexes.sql;
SELECT '>>> WORKLOAD PLANS: AFTER INDEXES' AS phase;
SOURCE sql/08_workload_explain.sql;
SOURCE sql/10_rewrites_and_hash.sql;
SOURCE sql/11_transactions.sql;
SOURCE sql/13_recovery.sql;
SELECT 'STEP 2 DONE: now run  python app/benchmark.py --phase after   then   --compare' AS next_step;
