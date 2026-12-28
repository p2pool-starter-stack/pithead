import contextlib
import importlib.util
import io
import json
import sqlite3
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location(
    "readiness", Path(__file__).with_name("migration-readiness.py")
)
readiness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(readiness)


def require(value):
    if not value:
        raise AssertionError("mining recovery contract failed")


snapshot = {
    "timestamp": 11,
    "miner_released": True,
    "stratum": {"connections": 1, "total_hashes": 3},
}
node = {"status": "OK", "synchronized": True, "height": 10}
options = {"marker": False, "since": 10}
require(readiness.mining_readiness(snapshot, node, **options) == (10, 3))
require(readiness.mining_readiness(snapshot, node, marker=True, since=10) is None)
for key, value in [
    ("miner_released", False),
    ("miner_released", 1),
    ("timestamp", 10),
    ("timestamp", True),
    ("timestamp", float("nan")),
    ("timestamp", float("inf")),
    ("timestamp", "11"),
    ("stratum", None),
    ("stratum", {"connections": 0, "total_hashes": 3}),
    ("stratum", {"connections": 1, "total_hashes": 0}),
    ("stratum", {"connections": 1, "total_hashes": True}),
]:
    require(readiness.mining_readiness(snapshot | {key: value}, node, **options) is None)
for key, value in [("status", "BUSY"), ("synchronized", False), ("height", 0), ("height", True)]:
    require(readiness.mining_readiness(snapshot, node | {key: value}, **options) is None)
require(readiness.mining_readiness(None, node, **options) is None)
require(readiness.mining_readiness(snapshot, None, **options) is None)
with tempfile.TemporaryDirectory() as scratch:
    database = Path(scratch) / "state.db"
    with contextlib.closing(sqlite3.connect(database)) as db, db:
        db.execute("CREATE TABLE kv_store (key TEXT, value TEXT)")
        db.execute(
            "INSERT INTO kv_store VALUES (?, ?)", ("snapshot_latest_data", json.dumps(snapshot))
        )
    client = SimpleNamespace(get_info=lambda: None)
    for name, stub in [
        ("client.monero.monero_client", SimpleNamespace(MoneroClient=lambda: client)),
        ("config.config", SimpleNamespace(DB_FILE_PATH=str(database))),
        (
            "service.data_gates",
            SimpleNamespace(SYNC_GATE_RESET_PATH=str(Path(scratch) / "marker")),
        ),
    ]:
        sys.modules["mining_dashboard." + name] = stub
    sys.argv = ["migration-readiness.py", "10"]
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        require(readiness.main() == 1)
    verdict, state = output.getvalue().split(" ", 1)
    require(verdict == "not-ready")
    require(
        json.loads(state)
        == {
            "marker": False,
            "miner_released": True,
            "snapshot_age_from_commit": 1,
            "workers": 1,
            "hashes": 3,
            "node_answered": False,
            "synchronized": None,
            "height": None,
        }
    )
    client.get_info = lambda: node
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        require(readiness.main() == 0)
    require(output.getvalue() == "ready 10 3\n")
print("selftest-migration-readiness: PASS")
