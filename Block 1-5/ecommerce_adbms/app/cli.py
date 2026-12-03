"""Command-line interface for the ecommerce_adbms database.

This is the 'application interface (CLI)' deliverable of Milestone 2, extended
in Block 5 with transactional order placement and stock transfer.

Every value goes to the server as a bound parameter (%s), never concatenated
into the SQL text, so the application is not open to SQL injection.

Examples (run from the project root):
    python app/cli.py products --limit 10
    python app/cli.py orders --user 1
    python app/cli.py order --id 1
    python app/cli.py stock --health LOW_STOCK --limit 15
    python app/cli.py report
    python app/cli.py place-order --user 1 --address 1 --product 2 --qty 1 --warehouse WH-NBO-01 --method card
    python app/cli.py transfer --product 1 --from WH-NBO-01 --to WH-MBA-01 --qty 2
"""
import argparse
import sys

import mysql.connector

from db import connect, print_table, run_with_retry


def _fetch(cur, sql, params=None):
    # when there are no parameters, do not pass any: the report SQL contains
    # literal '%Y-%m' which must not be treated as a placeholder
    if params:
        cur.execute(sql, params)
    else:
        cur.execute(sql)
    return cur.fetchall(), [d[0] for d in cur.description]


def cmd_products(args):
    conn = connect()
    cur = conn.cursor()
    rows, cols = _fetch(cur, """
        SELECT p.product_id, p.sku, p.name, p.base_price,
               COALESCE(SUM(i.quantity_available), 0) AS total_stock
        FROM products p
        LEFT JOIN inventory i ON i.product_id = p.product_id
        WHERE p.is_active = TRUE
        GROUP BY p.product_id, p.sku, p.name, p.base_price
        ORDER BY p.product_id
        LIMIT %s""", (args.limit,))
    print_table(rows, cols)


def cmd_orders(args):
    """Order history via the stored procedure from Block 2."""
    conn = connect()
    cur = conn.cursor()
    cur.callproc("sp_get_user_order_history", (args.user,))
    for result in cur.stored_results():
        print_table(result.fetchall(), result.column_names)


def cmd_order(args):
    """One order: header + lines (stored procedure returning two result sets)."""
    conn = connect()
    cur = conn.cursor()
    cur.callproc("sp_get_order_details", (args.id,))
    for result in cur.stored_results():
        print_table(result.fetchall(), result.column_names)
        print()


def cmd_stock(args):
    conn = connect()
    cur = conn.cursor()
    sql = """SELECT inventory_id, warehouse_code, sku, product_name,
                    quantity_available, reorder_level, stock_health
             FROM vw_warehouse_stock_status"""
    params = []
    if args.health:
        sql += " WHERE stock_health = %s"
        params.append(args.health)
    sql += " ORDER BY warehouse_code, quantity_available, inventory_id LIMIT %s"
    params.append(args.limit)
    rows, cols = _fetch(cur, sql, params)
    print_table(rows, cols)


def cmd_report(args):
    """Monthly revenue (aggregation) and the top 5 products (view)."""
    conn = connect()
    cur = conn.cursor()
    rows, cols = _fetch(cur, """
        SELECT DATE_FORMAT(order_date, '%Y-%m') AS month,
               COUNT(*) AS orders, SUM(total_amount) AS revenue
        FROM orders
        WHERE order_status IN ('paid', 'shipped', 'delivered')
        GROUP BY DATE_FORMAT(order_date, '%Y-%m')
        ORDER BY month DESC
        LIMIT 12""")
    print("Revenue per month (paid / shipped / delivered orders)")
    print_table(rows, cols)
    rows, cols = _fetch(cur, """
        SELECT product_id, sku, product_name, units_sold, revenue
        FROM vw_product_sales ORDER BY revenue DESC LIMIT 5""")
    print("\nTop 5 products by revenue")
    print_table(rows, cols)


def cmd_place_order(args):
    """Atomic checkout. The whole transaction lives in sp_place_order; the
    application only supplies parameters and retries on deadlock/timeout."""
    conn = connect()
    cur = conn.cursor()
    stats = {}

    def attempt():
        cur.execute("CALL sp_place_order(%s, %s, %s, %s, %s, %s, @new_order_id)",
                    (args.user, args.address, args.product, args.warehouse, args.qty, args.method))
        cur.execute("SELECT @new_order_id")
        return cur.fetchone()[0]

    order_id = run_with_retry(attempt, stats=stats)
    print(f"Order {order_id} created." + (f" (retries after {stats})" if stats else ""))
    cmd_order(argparse.Namespace(id=order_id))


def cmd_transfer(args):
    conn = connect()
    cur = conn.cursor()
    stats = {}

    def attempt():
        cur.execute("CALL sp_transfer_stock(%s, %s, %s, %s)",
                    (args.product, args.from_wh, args.to_wh, args.qty))

    run_with_retry(attempt, stats=stats)
    rows, cols = _fetch(cur, """SELECT warehouse_code, quantity_available FROM inventory
                                WHERE product_id = %s ORDER BY warehouse_code""", (args.product,))
    print("Transfer done." + (f" (retries after {stats})" if stats else ""))
    print_table(rows, cols)


def build_parser():
    p = argparse.ArgumentParser(description="ecommerce_adbms command-line interface")
    sub = p.add_subparsers(dest="command", required=True)

    s = sub.add_parser("products", help="active products with total stock")
    s.add_argument("--limit", type=int, default=20)
    s.set_defaults(func=cmd_products)

    s = sub.add_parser("orders", help="order history of one user (stored procedure)")
    s.add_argument("--user", type=int, required=True)
    s.set_defaults(func=cmd_orders)

    s = sub.add_parser("order", help="details of one order")
    s.add_argument("--id", type=int, required=True)
    s.set_defaults(func=cmd_order)

    s = sub.add_parser("stock", help="stock per warehouse (view)")
    s.add_argument("--health", choices=["OUT_OF_STOCK", "LOW_STOCK", "HEALTHY"])
    s.add_argument("--limit", type=int, default=20)
    s.set_defaults(func=cmd_stock)

    s = sub.add_parser("report", help="revenue per month + top products")
    s.set_defaults(func=cmd_report)

    s = sub.add_parser("place-order", help="atomic checkout (sp_place_order)")
    s.add_argument("--user", type=int, required=True)
    s.add_argument("--address", type=int, required=True)
    s.add_argument("--product", type=int, required=True)
    s.add_argument("--qty", type=int, default=1)
    s.add_argument("--warehouse", default="WH-NBO-01")
    s.add_argument("--method", default="card",
                   choices=["card", "mobile_money", "bank_transfer", "cash_on_delivery"])
    s.set_defaults(func=cmd_place_order)

    s = sub.add_parser("transfer", help="move stock between warehouses (sp_transfer_stock)")
    s.add_argument("--product", type=int, required=True)
    s.add_argument("--from", dest="from_wh", required=True)
    s.add_argument("--to", dest="to_wh", required=True)
    s.add_argument("--qty", type=int, default=1)
    s.set_defaults(func=cmd_transfer)
    return p


def main():
    args = build_parser().parse_args()
    try:
        args.func(args)
    except mysql.connector.Error as exc:
        print(f"Database error {exc.errno}: {exc.msg}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
