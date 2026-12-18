import json
import logging
import sqlite3
import time

import pytest

from mining_dashboard.config.config import HISTORY_RETENTION_SEC
from mining_dashboard.service.donation import record as donation_record
from mining_dashboard.service.storage_service import StateManager


def test_rows_round_trip(state_manager):
    now = time.time()
    state_manager.add_donation_history(now - 600, 0.1, "P2POOL", True)
    state_manager.add_donation_history(now, 0.0, "P2POOL", False)
    rows = state_manager.get_donation_history()
    assert [(r["routed_fraction"], r["mode"], r["ok"]) for r in rows] == [
        (0.1, "P2POOL", 1),
        (0.0, "P2POOL", 0),
    ]
    assert state_manager.get_donation_history(since=now - 1) == [rows[1]]


def test_old_rows_are_pruned(state_manager, monkeypatch):
    monkeypatch.setattr("random.random", lambda: 0.0)
    now = time.time()
    state_manager.add_donation_history(now - HISTORY_RETENTION_SEC - 10, 0.1, "x", True)
    state_manager.add_donation_history(now, 0.2, "x", True)
    assert [r["routed_fraction"] for r in state_manager.get_donation_history()] == [0.2]


def _tables(path):
    conn = sqlite3.connect(path)
    try:
        return {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    finally:
        conn.close()


@pytest.mark.parametrize("existing", [False, True])
def test_database_opens_with_the_table_and_no_migration_noise(tmp_path, caplog, existing):
    path = str(tmp_path / "db.db")
    if existing:
        StateManager(db_path=path).close()
        conn = sqlite3.connect(path)
        conn.execute("DROP TABLE donation_history")
        conn.commit()
        conn.close()
    with caplog.at_level(logging.INFO):
        sm = StateManager(db_path=path)
    try:
        assert "donation_history" in _tables(path)
        sm.add_donation_history(1.0, 0.5, "m", True)
        assert sm.get_donation_history()[0]["routed_fraction"] == 0.5
    finally:
        sm.close()
    noisy = [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]
    noisy += [r.getMessage() for r in caplog.records if "migrat" in r.getMessage().lower()]
    assert noisy == []


def test_closed_handle_reads_empty(tmp_path):
    sm = StateManager(db_path=str(tmp_path / "c.db"))
    sm.close()
    sm.add_donation_history(1.0)
    assert sm.get_donation_history() == []


def test_record_defaults_when_unset(state_manager):
    assert donation_record.load_record(state_manager) == donation_record.default_record()


def test_record_round_trips_and_survives_restart(tmp_path):
    path = str(tmp_path / "r.db")
    sm = StateManager(db_path=path)
    saved = {
        "debt_seconds": 90.0,
        "last_slice_ts": 100.0,
        "status": "fallback",
        "endpoint_down_since": 50.0,
    }
    donation_record.save_record(sm, saved)
    sm.close()
    sm2 = StateManager(db_path=path)
    try:
        loaded = donation_record.load_record(sm2)
        assert json.loads(sm2.get_kv(donation_record.KEY))["status"] == "fallback"
        assert loaded["debt_seconds"] == 90.0
        assert loaded["endpoint_down_since"] == 50.0
        assert loaded["status"] == "fallback"
    finally:
        sm2.close()


@pytest.mark.parametrize("raw", ["{not json", "[1]", '"s"'])
def test_corrupt_record_reads_default_and_logs_once(state_manager, raw, caplog):
    donation_record._warned.clear()
    state_manager.set_kv(donation_record.KEY, raw)
    with caplog.at_level(logging.WARNING):
        first = donation_record.load_record(state_manager)
        second = donation_record.load_record(state_manager)
    assert first == second == donation_record.default_record()
    assert len([r for r in caplog.records if r.message.startswith("donation:")]) == 1


def test_record_drops_invalid_fields(state_manager):
    state_manager.set_kv(
        donation_record.KEY,
        json.dumps({"debt_seconds": "x", "status": "bogus", "last_slice_ts": True}),
    )
    assert donation_record.load_record(state_manager) == donation_record.default_record()


def test_record_rejects_non_finite_numbers(state_manager):
    state_manager.set_kv(donation_record.KEY, '{"status": "donating", "slice_ends_at": NaN}')
    assert donation_record.load_record(state_manager)["slice_ends_at"] is None


def test_record_rejects_integers_too_large_for_a_float(state_manager):
    state_manager.set_kv(donation_record.KEY, '{"debt_seconds": 1' + "0" * 400 + "}")
    assert donation_record.load_record(state_manager)["debt_seconds"] == 0.0


def test_minutes_today_ignores_fractions_outside_zero_to_one():
    rows = [
        {"ts": 10.0, "routed_fraction": value, "ok": 1}
        for value in (float("inf"), float("nan"), -0.5, 1.5, None, "x", 0.5)
    ]
    assert donation_record.minutes_today(rows, 600, 100.0) == 5.0


def test_minutes_today_counts_only_ok_rows_of_the_current_day():
    now = 3 * 86400 + 3600.0
    rows = [
        {"ts": 3 * 86400 - 5, "routed_fraction": 1.0, "ok": 1},
        {"ts": 3 * 86400 + 10, "routed_fraction": 0.1, "ok": 1},
        {"ts": 3 * 86400 + 700, "routed_fraction": 0.1, "ok": 0},
        {"ts": 3 * 86400 + 1400, "routed_fraction": 0.2, "ok": 1},
    ]
    assert donation_record.minutes_today(rows, 600, now) == 3.0


def test_sqlite_errors_read_empty_and_do_not_raise(state_manager, caplog):
    state_manager._conn.execute("DROP TABLE donation_history")
    with caplog.at_level(logging.ERROR):
        state_manager.add_donation_history(1.0, 0.5, "m", True)
        assert state_manager.get_donation_history() == []
    messages = [r.getMessage() for r in caplog.records]
    assert any("Donation History Insert Error" in m for m in messages)
    assert any("Donation History Read Error" in m for m in messages)


def test_history_reads_use_the_ts_index(state_manager):
    plan = state_manager._conn.execute(
        "EXPLAIN QUERY PLAN SELECT * FROM donation_history WHERE ts >= ? ORDER BY ts", (0.0,)
    ).fetchall()
    assert any("idx_donation_history_ts" in str(tuple(row)) for row in plan)
