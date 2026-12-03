"""Block 4 benchmark: measures the six workload queries of sql/08_workload_explain.sql.

Procedure (see README):
    1. build the baseline            mysql> source sql/run_step1_until_baseline.sql
    2. python app/benchmark.py --phase before
    3. create the indexes            mysql> source sql/run_step2_after_baseline.sql
    4. python app/benchmark.py --phase after
    5. python app/benchmark.py --compare     -> results/benchmark_comparison.md

For every query it records, over N timed runs after warm-up runs:
    median / p95 latency in milliseconds,
    handler_reads  = rows touched in the storage engine for ONE execution
                     (sum of the Handler_read_* status counters),
    sort_rows      = rows sorted by a filesort for ONE execution (Sort_rows).
Latency depends on the machine and on the buffer pool; handler_reads and
sort_rows are far more stable and show WHY a plan is cheaper.
"""
import argparse
import csv
import os
import statistics
import time

from db import connect

QUERIES = {
    "Q1 order history": (
        "SELECT order_id, order_status, total_amount, order_date FROM orders "
        "WHERE user_id = %s ORDER BY order_date DESC LIMIT 20", (1500,)),
    "Q2 monthly paid orders": (
        "SELECT COUNT(*), SUM(total_amount) FROM orders "
        "WHERE order_status = 'paid' AND order_date >= '2026-01-01' AND order_date < '2026-02-01'", None),
    "Q3 catalogue browse": (
        "SELECT product_id, sku, name, base_price FROM products "
        "WHERE category_id = 3 AND is_active = TRUE ORDER BY base_price LIMIT 20", None),
    "Q4 out of stock": (
        "SELECT product_id, quantity_available FROM inventory "
        "WHERE warehouse_code = 'WH-NBO-01' AND quantity_available = 0", None),
    "Q5 payments report": (
        "SELECT payment_method, COUNT(*), SUM(amount) FROM payments "
        "WHERE payment_status = 'completed' AND paid_at >= '2026-03-01' AND paid_at < '2026-04-01' "
        "GROUP BY payment_method", None),
    "Q6 top products": (
        "SELECT p.product_id, p.name, SUM(oi.quantity * oi.unit_price) AS revenue "
        "FROM orders o JOIN order_items oi ON oi.order_id = o.order_id "
        "JOIN products p ON p.product_id = oi.product_id "
        "WHERE o.order_status IN ('paid','shipped','delivered') "
        "AND o.order_date >= '2026-03-01' AND o.order_date < '2026-04-01' "
        "GROUP BY p.product_id, p.name ORDER BY revenue DESC LIMIT 10", None),
}

HANDLER_COUNTERS = ("Handler_read_first", "Handler_read_key", "Handler_read_last",
                    "Handler_read_next", "Handler_read_prev", "Handler_read_rnd",
                    "Handler_read_rnd_next")


def session_status(cur):
    cur.execute("SHOW SESSION STATUS WHERE Variable_name LIKE 'Handler_read%' "
                "OR Variable_name = 'Sort_rows'")
    return {k: int(v) for k, v in cur.fetchall()}


def run_once(cur, sql, params):
    cur.execute(sql, params) if params else cur.execute(sql)
    return cur.fetchall()


def measure(cur, sql, params, runs, warmup):
    for _ in range(warmup):
        run_once(cur, sql, params)
    times = []
    for _ in range(runs):
        t0 = time.perf_counter()
        run_once(cur, sql, params)
        times.append((time.perf_counter() - t0) * 1000.0)
    # Calibrate: two back-to-back SHOW STATUS calls with no query in between show
    # how many handler reads / sorted rows the measuring itself causes.
    c1 = session_status(cur)
    c2 = session_status(cur)
    overhead_handler = sum(c2[c] - c1[c] for c in HANDLER_COUNTERS if c in c2)
    overhead_sort = c2.get("Sort_rows", 0) - c1.get("Sort_rows", 0)
    before = session_status(cur)
    run_once(cur, sql, params)
    after = session_status(cur)
    handler = max(0, sum(after[c] - before[c] for c in HANDLER_COUNTERS if c in after) - overhead_handler)
    sort_rows = max(0, after.get("Sort_rows", 0) - before.get("Sort_rows", 0) - overhead_sort)
    times.sort()
    p95 = times[min(len(times) - 1, int(round(0.95 * (len(times) - 1))))]
    return statistics.median(times), p95, handler, sort_rows


def do_phase(phase, runs, warmup):
    os.makedirs("results", exist_ok=True)
    conn = connect()
    cur = conn.cursor()
    path = os.path.join("results", f"benchmark_{phase}.csv")
    with open(path, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["query", "median_ms", "p95_ms", "handler_reads", "sort_rows"])
        for name, (sql, params) in QUERIES.items():
            med, p95, handler, sort_rows = measure(cur, sql, params, runs, warmup)
            w.writerow([name, f"{med:.3f}", f"{p95:.3f}", handler, sort_rows])
            print(f"{phase:6} {name:24} median {med:9.3f} ms  p95 {p95:9.3f} ms  "
                  f"handler_reads {handler:8d}  sort_rows {sort_rows:6d}")
    print(f"saved {path}")


def read_csv(path):
    with open(path, newline="") as fh:
        return {r["query"]: r for r in csv.DictReader(fh)}


def do_compare():
    before = read_csv("results/benchmark_before.csv")
    after = read_csv("results/benchmark_after.csv")
    lines = ["| Query | before ms | after ms | speed-up | handler reads before | after | sort rows before | after |",
             "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for name in QUERIES:
        b, a = before[name], after[name]
        bm, am = float(b["median_ms"]), float(a["median_ms"])
        speed = f"{bm / am:.1f}x" if am > 0 else "n/a"
        lines.append(f"| {name} | {bm:.3f} | {am:.3f} | {speed} | {b['handler_reads']} | "
                     f"{a['handler_reads']} | {b['sort_rows']} | {a['sort_rows']} |")
    table = "\n".join(lines)
    print(table)
    with open("results/benchmark_comparison.md", "w") as fh:
        fh.write("# Block 4 benchmark comparison (generated by app/benchmark.py)\n\n" + table + "\n")
    print("\nsaved results/benchmark_comparison.md  (paste this table into reports/block4_report.md)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--phase", choices=["before", "after"])
    ap.add_argument("--compare", action="store_true")
    ap.add_argument("--runs", type=int, default=30, help="timed runs per query (default 30)")
    ap.add_argument("--warmup", type=int, default=5, help="untimed warm-up runs (default 5)")
    args = ap.parse_args()
    if args.compare:
        do_compare()
    elif args.phase:
        do_phase(args.phase, args.runs, args.warmup)
    else:
        ap.error("give --phase before|after or --compare")


if __name__ == "__main__":
    main()
