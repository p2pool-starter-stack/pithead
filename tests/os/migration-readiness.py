"""Post-commit recovery verdict from fresh persisted state and reserved-node RPC."""

import json
import math
import os
import sqlite3
import sys


def mining_readiness(snapshot, node, *, marker, since):
    """Return height and live hash counter, or None; no UI sync override is accepted."""
    if not isinstance(snapshot, dict) or not isinstance(node, dict):
        return None
    if marker or snapshot.get("miner_released") is not True:
        return None
    timestamp = snapshot.get("timestamp")
    if (
        not isinstance(timestamp, (int, float))
        or isinstance(timestamp, bool)
        or not math.isfinite(timestamp)
        or timestamp <= since
    ):
        return None
    height = node.get("height")
    stratum = snapshot.get("stratum")
    if not isinstance(stratum, dict):
        return None
    workers = stratum.get("connections")
    hashes = stratum.get("total_hashes")
    if any(type(value) is not int or value <= 0 for value in (height, workers, hashes)):
        return None
    if node.get("status") != "OK" or node.get("synchronized") is not True:
        return None
    return height, hashes


def readiness_state(snapshot, node, *, marker, since):
    snapshot = snapshot if isinstance(snapshot, dict) else {}
    stratum = snapshot.get("stratum")
    stratum = stratum if isinstance(stratum, dict) else {}
    timestamp = snapshot.get("timestamp")
    state = {
        "marker": marker,
        "miner_released": snapshot.get("miner_released"),
        "snapshot_age_from_commit": timestamp - since
        if isinstance(timestamp, (int, float))
        else None,
        "workers": stratum.get("connections"),
        "hashes": stratum.get("total_hashes"),
        "node_answered": isinstance(node, dict),
        "synchronized": node.get("synchronized") if isinstance(node, dict) else None,
        "height": node.get("height") if isinstance(node, dict) else None,
    }
    return json.dumps(state, separators=(",", ":"))


def main():
    from mining_dashboard.client.monero.monero_client import MoneroClient
    from mining_dashboard.config.config import DB_FILE_PATH
    from mining_dashboard.service.data_gates import SYNC_GATE_RESET_PATH

    with sqlite3.connect("file:" + DB_FILE_PATH + "?mode=ro", uri=True, timeout=1) as db:
        row = db.execute(
            "SELECT value FROM kv_store WHERE key = ?", ("snapshot_latest_data",)
        ).fetchone()
    snapshot = json.loads(row[0]) if row else None
    node = MoneroClient().get_info()
    options = {"marker": os.path.lexists(SYNC_GATE_RESET_PATH), "since": int(sys.argv[1])}
    result = mining_readiness(snapshot, node, **options)
    if result is None:
        print("not-ready", readiness_state(snapshot, node, **options))
        return 1
    print("ready", *result)
    return 0


if __name__ == "__main__":
    sys.exit(main())
