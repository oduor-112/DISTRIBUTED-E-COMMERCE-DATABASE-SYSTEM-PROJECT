"""Shared database helpers for the ecommerce_adbms application layer.

Connection settings come from environment variables, never from the source
code, so no password is ever committed to GitHub:

    DB_HOST (default 127.0.0.1)   DB_PORT (3306)   DB_USER (root)
    DB_PASSWORD (empty)           DB_NAME (ecommerce_adbms)

PowerShell example:
    $env:DB_PASSWORD = "your-password"
"""
import os
import random
import time

import mysql.connector
from mysql.connector import errorcode

# MySQL error numbers that mean "the transaction was rolled back / timed out,
# it is safe to run it again from the start".
ERR_DEADLOCK = errorcode.ER_LOCK_DEADLOCK            # 1213
ERR_LOCK_TIMEOUT = errorcode.ER_LOCK_WAIT_TIMEOUT    # 1205
RETRYABLE = (ERR_DEADLOCK, ERR_LOCK_TIMEOUT)


def connect(autocommit=True):
    """Open a connection.

    autocommit=True matters: mysql-connector-python defaults to autocommit OFF,
    which silently keeps a read transaction open and (under REPEATABLE READ)
    makes later SELECTs keep seeing an old snapshot.
    """
    conn = mysql.connector.connect(
        host=os.getenv("DB_HOST", "127.0.0.1"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER", "root"),
        password=os.getenv("DB_PASSWORD", ""),
        database=os.getenv("DB_NAME", "ecommerce_adbms"),
    )
    conn.autocommit = autocommit
    return conn


def run_with_retry(func, max_attempts=5, base_delay=0.05, stats=None):
    """Run func() and retry it when InnoDB reports a deadlock (1213) or a lock
    wait timeout (1205). Waiting grows exponentially with random jitter so the
    competing transactions do not collide again in lock-step.

    func must contain the WHOLE transaction (it is restarted from the top).
    stats, if given, is a dict that collects 'deadlocks' and 'timeouts' counters.
    """
    attempt = 0
    while True:
        attempt += 1
        try:
            return func()
        except mysql.connector.Error as exc:
            if exc.errno not in RETRYABLE or attempt >= max_attempts:
                raise
            if stats is not None:
                key = "deadlocks" if exc.errno == ERR_DEADLOCK else "timeouts"
                stats[key] = stats.get(key, 0) + 1
            time.sleep(base_delay * (2 ** (attempt - 1)) * (0.5 + random.random()))


def print_table(rows, headers):
    """Plain-text table, no third-party dependency."""
    if not rows:
        print("(no rows)")
        return
    text = [[("" if v is None else str(v)) for v in row] for row in rows]
    widths = [max(len(str(h)), *(len(r[i]) for r in text)) for i, h in enumerate(headers)]
    line = "+-" + "-+-".join("-" * w for w in widths) + "-+"
    print(line)
    print("| " + " | ".join(str(h).ljust(w) for h, w in zip(headers, widths)) + " |")
    print(line)
    for r in text:
        print("| " + " | ".join(v.ljust(w) for v, w in zip(r, widths)) + " |")
    print(line)
