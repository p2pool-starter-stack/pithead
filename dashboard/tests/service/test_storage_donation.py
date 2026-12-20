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


CORRUPT = [
    "{not json",
    "[1]",
    '"s"',
    '{"a": ' + "[" * 1100 + "]" * 1100 + "}",
    '{"debt_seconds": -1}',
    '{"debt_seconds": null}',
    '{"debt_seconds": 1e999}',
    '{"reduced_percent": -0.5}',
    '{"reduced_percent": 10.5}',
    '{"slice_ends_at": -3}',
    '{"last_slice_ts": true}',
    '{"status": "bogus"}',
]


@pytest.mark.parametrize("raw", CORRUPT)
def test_corrupt_record_reads_default_and_logs_once(state_manager, raw, caplog):
    donation_record._last_warned = None
    state_manager.set_kv(donation_record.KEY, raw)
    with caplog.at_level(logging.WARNING):
        reads = [donation_record.load_record(state_manager) for _ in range(3)]
    assert reads == [donation_record.default_record()] * 3
    assert len([r for r in caplog.records if r.message.startswith("donation:")]) == 1


def test_warning_state_stays_bounded_and_resets_on_repair(state_manager, caplog):
    donation_record._last_warned = None
    with caplog.at_level(logging.WARNING):
        for i in range(100):
            state_manager.set_kv(donation_record.KEY, "{" + "x" * 4000 + str(i))
            donation_record.load_record(state_manager)
        assert len(donation_record._last_warned) == 32
        donation_record.save_record(state_manager, {"status": "donating"})
        assert donation_record.load_record(state_manager)["status"] == "donating"
        assert donation_record._last_warned is None
        state_manager.set_kv(donation_record.KEY, "{x99")
        donation_record.load_record(state_manager)
    assert len([r for r in caplog.records if r.message.startswith("donation:")]) == 101


@pytest.mark.parametrize(
    "bad",
    [
        {"debt_seconds": -1.0},
        {"debt_seconds": float("nan")},
        {"reduced_percent": -2.0},
        {"slice_ends_at": float("inf")},
        {"status": "bogus"},
    ],
)
def test_save_refuses_an_invalid_record(state_manager, bad):
    donation_record.save_record(state_manager, {"debt_seconds": 5.0})
    with pytest.raises(ValueError):
        donation_record.save_record(state_manager, bad)
    assert donation_record.load_record(state_manager)["debt_seconds"] == 5.0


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


BAD_NUMBERS = [float("inf"), float("-inf"), float("nan"), None, "x", True, 10**400]


@pytest.mark.parametrize("ts", [*BAD_NUMBERS, 0, -5.0])
def test_invalid_timestamps_are_refused_and_prune_nothing(state_manager, monkeypatch, caplog, ts):
    monkeypatch.setattr("random.random", lambda: 0.0)
    now = time.time()
    state_manager.add_donation_history(now - 60, 0.1, "m", True)
    with caplog.at_level(logging.WARNING):
        state_manager.add_donation_history(ts, 0.2, "m", True)
    assert [r["routed_fraction"] for r in state_manager.get_donation_history()] == [0.1]
    assert any(r.getMessage().startswith("donation: history row refused") for r in caplog.records)


@pytest.mark.parametrize("fraction", [*BAD_NUMBERS, -0.1, 1.1])
def test_invalid_fractions_are_refused(state_manager, fraction):
    state_manager.add_donation_history(time.time() - 60, fraction, "m", True)
    assert state_manager.get_donation_history() == []


def test_a_future_timestamp_prunes_nothing_and_is_not_read(state_manager, monkeypatch):
    monkeypatch.setattr("random.random", lambda: 0.0)
    now = time.time()
    state_manager.add_donation_history(now - 60, 0.1, "m", True)
    state_manager.add_donation_history(now + 40 * 86400, 0.2, "m", True)
    assert [r["routed_fraction"] for r in state_manager.get_donation_history()] == [0.1]
    assert len(state_manager.get_donation_history(until=now + 41 * 86400)) == 2


def test_unusable_persisted_rows_are_excluded_after_a_reopen(tmp_path):
    path = str(tmp_path / "bad.db")
    now = time.time()
    StateManager(db_path=path).close()
    conn = sqlite3.connect(path)
    conn.executemany(
        "INSERT INTO donation_history (ts, routed_fraction, mode, ok) VALUES (?, ?, ?, ?)",
        [
            (now - 50, 0.25, "m", 1),
            (float("inf"), 0.1, "m", 1),
            (None, 0.1, "m", 1),
            ("soon", 0.1, "m", 1),
            (-4.0, 0.1, "m", 1),
            (now - 40, float("inf"), "m", 1),
            (now - 30, -0.5, "m", 1),
            (now - 20, "lots", "m", 1),
            (now - 10, 0.5, None, float("inf")),
        ],
    )
    conn.commit()
    conn.close()
    sm = StateManager(db_path=path)
    try:
        rows = sm.get_donation_history()
    finally:
        sm.close()
    assert [(r["routed_fraction"], r["mode"], r["ok"]) for r in rows] == [
        (0.25, "m", 1),
        (0.5, "", 0),
    ]
    json.dumps(rows, allow_nan=False)


def test_minutes_today_is_bounded_by_the_utc_day_and_the_current_time():
    midnight = 3 * 86400.0
    now = midnight + 3600

    def minutes(ts):
        return donation_record.minutes_today(
            [{"ts": ts, "routed_fraction": 0.5, "ok": 1}], 600, now
        )

    assert minutes(midnight - 0.001) == 0.0
    assert minutes(midnight) == 5.0
    assert minutes(now) == 5.0
    assert minutes(now + 1) == 0.0
    assert minutes(midnight + 86400) == 0.0
    assert minutes(float("inf")) == 0.0


def test_an_undecodable_mode_does_not_hide_the_history(state_manager):
    now = time.time()
    state_manager.add_donation_history(now - 60, 0.25, "m", True)
    state_manager._conn.execute(
        "INSERT INTO donation_history VALUES (?, 0.5, CAST(X'FF' AS TEXT), 1)", (now - 30,)
    )
    state_manager._conn.execute("INSERT INTO donation_history VALUES (?, 0.75, 7, 1)", (now - 20,))
    state_manager.add_donation_history(now - 10, 1.0, "\ud800" + "x" * 100, True)
    rows = state_manager.get_donation_history()
    assert [r["routed_fraction"] for r in rows] == [0.25, 0.5, 0.75, 1.0]
    assert [r["mode"] for r in rows] == ["m", "\ufffd", "7", "?" + "x" * 63]
    json.dumps(rows, allow_nan=False).encode("utf-8")
