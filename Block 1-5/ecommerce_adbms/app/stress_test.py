"""Block 5 concurrency tests (run after sql/11_transactions.sql has been executed).

MODE 1  --mode oversell   (default)
    N threads try to buy the LAST few units of one product at the same moment
    through sp_place_order. Checks (printed as PASS/FAIL):
      * successful orders == initial stock (never more: no overselling)
      * final stock == initial stock - units sold, and is never negative
      * every order has exactly one payment and a total equal to its lines
      * failed attempts failed with 'Insufficient stock', not with a crash

MODE 2  --mode deadlock
    Threads move stock between two warehouses in OPPOSITE directions many times.
      naive  : locks the source row first, then the destination (classic deadlock)
      safe   : CALL sp_transfer_stock (locks in a fixed global order)
    Prints how many deadlocks (error 1213) each variant caused. Expected: many
    for naive, 0 for safe. Totals must also be conserved in both cases.

Usage (project root):
    python app/stress_test.py --mode oversell --threads 40 --stock 10
    python app/stress_test.py --mode deadlock --threads 8 --iterations 40
"""
import argparse
import threading
import time

import mysql.connector

from db import connect, run_with_retry, ERR_DEADLOCK

PRODUCT = 2             # Wireless Optical Mouse (seed data)
WAREHOUSE = "WH-NBO-01"
USER, ADDRESS = 1, 1    # Gary Moss and his default address (seed data)


# --------------------------------------------------------------------------
# MODE 1: oversell
# --------------------------------------------------------------------------
def oversell(threads, stock):
    admin = connect()
    cur = admin.cursor()
    cur.execute("UPDATE inventory SET quantity_available = %s WHERE product_id = %s AND warehouse_code = %s",
                (stock, PRODUCT, WAREHOUSE))
    cur.execute("SELECT COALESCE(MAX(order_id), 0) FROM orders")
    first_new_order = cur.fetchone()[0] + 1

    results = {"ok": 0, "insufficient": 0, "other": 0}
    other_errors = []
    lock = threading.Lock()
    barrier = threading.Barrier(threads)
    retry_stats = {}

    def worker():
        conn = connect()
        c = conn.cursor()
        barrier.wait()                      # release all threads at the same instant

        def attempt():
            c.execute("CALL sp_place_order(%s,%s,%s,%s,%s,%s,@oid)",
                      (USER, ADDRESS, PRODUCT, WAREHOUSE, 1, "card"))

        try:
            run_with_retry(attempt, max_attempts=8, stats=retry_stats)
            with lock:
                results["ok"] += 1
        except mysql.connector.Error as exc:
            with lock:
                if "Insufficient stock" in (exc.msg or ""):
                    results["insufficient"] += 1
                else:
                    results["other"] += 1
                    other_errors.append(f"{exc.errno}: {exc.msg}")
        finally:
            conn.close()

    t0 = time.perf_counter()
    pool = [threading.Thread(target=worker) for _ in range(threads)]
    for t in pool:
        t.start()
    for t in pool:
        t.join()
    elapsed = time.perf_counter() - t0

    cur.execute("SELECT quantity_available FROM inventory WHERE product_id = %s AND warehouse_code = %s",
                (PRODUCT, WAREHOUSE))
    final_stock = cur.fetchone()[0]
    cur.execute("""SELECT COUNT(*) FROM orders o
                   JOIN order_items oi ON oi.order_id = o.order_id AND oi.product_id = %s
                   WHERE o.order_id >= %s""", (PRODUCT, first_new_order))
    new_orders = cur.fetchone()[0]
    cur.execute("""SELECT COUNT(*) FROM orders o
                   WHERE o.order_id >= %s
                     AND (SELECT COUNT(*) FROM payments p WHERE p.order_id = o.order_id) <> 1""",
                (first_new_order,))
    bad_payment_links = cur.fetchone()[0]
    cur.execute("""SELECT COUNT(*) FROM orders o
                   WHERE o.order_id >= %s
                     AND o.total_amount <> (SELECT SUM(quantity * unit_price) FROM order_items WHERE order_id = o.order_id)""",
                (first_new_order,))
    bad_totals = cur.fetchone()[0]

    expected_sold = min(threads, stock)
    print(f"\n{threads} threads competed for {stock} units in {elapsed:.2f}s")
    print(f"successful checkouts : {results['ok']}   insufficient-stock rejections : {results['insufficient']}"
          f"   other errors : {results['other']}")
    print(f"deadlock/timeout retries handled by the application: {retry_stats or 'none'}")
    for e in other_errors[:5]:
        print("  unexpected error:", e)

    checks = [
        ("units sold == min(threads, stock)", results["ok"] == expected_sold),
        ("orders created == successful checkouts", new_orders == results["ok"]),
        ("final stock == initial - sold", final_stock == stock - results["ok"]),
        ("stock never negative", final_stock >= 0),
        ("exactly one payment per new order", bad_payment_links == 0),
        ("order totals equal sum of lines", bad_totals == 0),
        ("no unexpected errors", results["other"] == 0),
    ]
    print()
    for label, ok in checks:
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}")
    return all(ok for _, ok in checks)


# --------------------------------------------------------------------------
# MODE 2: deadlock
# --------------------------------------------------------------------------
def prepare_transfer_rows(cur):
    cur.execute("""INSERT INTO inventory (product_id, warehouse_code, quantity_available, reorder_level)
                   VALUES (1, 'WH-NBO-01', 25, 5), (1, 'WH-MBA-01', 25, 5)
                   ON DUPLICATE KEY UPDATE quantity_available = 25""")


def transfer_naive(conn, src, dst, qty):
    """Locks the SOURCE row first. Two opposite transfers create a lock cycle."""
    cur = conn.cursor()
    conn.start_transaction()
    try:
        cur.execute("SELECT quantity_available FROM inventory WHERE product_id=1 AND warehouse_code=%s FOR UPDATE", (src,))
        cur.fetchall()
        time.sleep(0.005)                  # widen the window so the cycle is easy to hit
        cur.execute("SELECT quantity_available FROM inventory WHERE product_id=1 AND warehouse_code=%s FOR UPDATE", (dst,))
        cur.fetchall()
        cur.execute("UPDATE inventory SET quantity_available = quantity_available - %s WHERE product_id=1 AND warehouse_code=%s", (qty, src))
        cur.execute("UPDATE inventory SET quantity_available = quantity_available + %s WHERE product_id=1 AND warehouse_code=%s", (qty, dst))
        conn.commit()
    except mysql.connector.Error:
        conn.rollback()
        raise


def transfer_safe(conn, src, dst, qty):
    cur = conn.cursor()
    cur.execute("CALL sp_transfer_stock(%s,%s,%s,%s)", (1, src, dst, qty))


def deadlock_variant(name, fn, threads, iterations):
    stats = {}
    barrier = threading.Barrier(threads)

    def worker(idx):
        conn = connect()
        src, dst = ("WH-NBO-01", "WH-MBA-01") if idx % 2 == 0 else ("WH-MBA-01", "WH-NBO-01")
        barrier.wait()
        for _ in range(iterations):
            run_with_retry(lambda: fn(conn, src, dst, 1), max_attempts=20, stats=stats)
        conn.close()

    t0 = time.perf_counter()
    pool = [threading.Thread(target=worker, args=(i,)) for i in range(threads)]
    for t in pool:
        t.start()
    for t in pool:
        t.join()
    print(f"  {name:6} {time.perf_counter() - t0:6.2f}s   deadlocks (1213): {stats.get('deadlocks', 0):4d}"
          f"   lock timeouts (1205): {stats.get('timeouts', 0)}")
    return stats.get("deadlocks", 0)


def deadlock(threads, iterations):
    admin = connect()
    cur = admin.cursor()
    prepare_transfer_rows(cur)
    cur.execute("SELECT SUM(quantity_available) FROM inventory WHERE product_id = 1")
    total_before = cur.fetchone()[0]
    print(f"\n{threads} threads x {iterations} opposite transfers of 1 unit between two warehouses")
    d_naive = deadlock_variant("naive", transfer_naive, threads, iterations)
    d_safe = deadlock_variant("safe", transfer_safe, threads, iterations)
    cur.execute("SELECT SUM(quantity_available) FROM inventory WHERE product_id = 1")
    total_after = cur.fetchone()[0]
    checks = [
        ("stock conserved (total unchanged)", total_before == total_after),
        ("safe (ordered locking) caused 0 deadlocks", d_safe == 0),
    ]
    print()
    for label, ok in checks:
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}")
    print(f"  (info) the naive variant caused {d_naive} deadlocks - InnoDB resolved each by rolling "
          f"one transaction back and the application retried it)")
    return all(ok for _, ok in checks)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", choices=["oversell", "deadlock"], default="oversell")
    ap.add_argument("--threads", type=int, default=40)
    ap.add_argument("--stock", type=int, default=10, help="oversell mode: units available")
    ap.add_argument("--iterations", type=int, default=30, help="deadlock mode: transfers per thread")
    args = ap.parse_args()
    ok = oversell(args.threads, args.stock) if args.mode == "oversell" else deadlock(args.threads, args.iterations)
    raise SystemExit(0 if ok else 1)


if __name__ == "__main__":
    main()
