import json
import time
from functools import partial

import pytest

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.donation import record as donation_record
from mining_dashboard.web.views import donation_views, views
from mining_dashboard.web.views.donation_views import build_donation, build_donation_history

DEST = {
    "available": True,
    "recipient": "Project",
    "project_address": "4" + "A" * 94,
    "endpoint": "h:1",
    "kind": "onion",
    "tls_fingerprint": "",
}
NOW = 10 * 86400 + 1000.0


class _Mgr:
    def __init__(self, record=None, rows=()):
        self.record = record
        self.rows = list(rows)

    def get_kv(self, key):
        return None if self.record is None else json.dumps(self.record)

    def get_donation_history(self, since=0.0, until=None):
        self.bounds = (since, until)
        return [r for r in self.rows if since <= r["ts"] and (until is None or r["ts"] <= until)]


@pytest.fixture
def enabled(monkeypatch):
    monkeypatch.setattr(config, "DONATION_ENABLED", True)
    monkeypatch.setattr(config, "DONATION_PERCENT", 2.0)


def test_unavailable_gives_only_the_flag():
    assert build_donation(_Mgr(), NOW, {"available": False, "reason": "x"}) == {"available": False}


def test_disabled_is_off_even_with_a_stored_status(monkeypatch):
    monkeypatch.setattr(config, "DONATION_ENABLED", False)
    block = build_donation(_Mgr({"status": "donating", "slice_ends_at": 5.0}), NOW, DEST)
    assert block["status"] == "off"
    assert block["enabled"] is False
    assert block["slice_ends_at"] is None


@pytest.mark.parametrize(
    ("record", "status", "ends", "reduced", "down"),
    [
        (None, "idle", None, None, None),
        (
            {"status": "idle", "slice_ends_at": 1.0, "reduced_percent": 1.0},
            "idle",
            None,
            None,
            None,
        ),
        ({"status": "donating", "slice_ends_at": NOW + 60}, "donating", NOW + 60, None, None),
        ({"status": "fallback", "endpoint_down_since": 7.0}, "fallback", None, None, 7.0),
        ({"status": "reduced", "reduced_percent": 1.5}, "reduced", None, 1.5, None),
        ({"status": "bogus"}, "idle", None, None, None),
    ],
)
def test_status_from_record(enabled, record, status, ends, reduced, down):
    block = build_donation(_Mgr(record), NOW, DEST)
    assert block["status"] == status
    assert block["slice_ends_at"] == ends
    assert block["reduced_percent"] == reduced
    assert block["endpoint_down_since"] == down
    assert block["estimate"]["basis"] == "unknown"
    assert block["percent"] == 2.0


def test_recipient_and_address_come_from_constants(enabled):
    block = build_donation(_Mgr(), NOW, DEST)
    assert block["recipient"] == "Project"
    assert block["address"] == DEST["project_address"]


@pytest.mark.parametrize(
    ("kind", "tor", "route"),
    [("onion", False, "tor"), ("clearnet", True, "tor"), ("clearnet", False, "direct")],
)
def test_route(enabled, monkeypatch, kind, tor, route):
    monkeypatch.setattr(config, "DONATION_TOR_ENABLED", tor)
    assert build_donation(_Mgr(), NOW, {**DEST, "kind": kind})["route"] == route


def test_minutes_today_reads_the_history(enabled):
    rows = [{"ts": NOW - 100, "routed_fraction": 0.5, "ok": 1}]
    assert build_donation(_Mgr(rows=rows), NOW, DEST)["minutes_today"] == 5.0


def test_history_series_shape():
    rows = [{"ts": 100.0, "routed_fraction": 0.25, "mode": "m", "ok": 1}]
    assert build_donation_history(_Mgr(rows=rows), "all", now=200.0) == [
        {"x": 100000, "routed_fraction": 0.25, "ok": 1}
    ]


@pytest.mark.parametrize(
    ("range_arg", "window", "bounds"),
    [
        ("all", None, (0.0, NOW)),
        ("1h", None, (NOW - 3600, NOW)),
        ("1m", None, (NOW - 2592000, NOW)),
        ("bogus", None, (0.0, NOW)),
        ("1h", (NOW - 50, NOW - 10), (NOW - 50, NOW - 10)),
        ("all", (NOW - 50, NOW + 500), (NOW - 50, NOW)),
    ],
)
def test_range_and_window_bounds_reach_the_query(range_arg, window, bounds):
    mgr = _Mgr()
    build_donation_history(mgr, range_arg, window, now=NOW)
    assert mgr.bounds == bounds


@pytest.mark.parametrize("count", [701, 1399, 1401, 4320])
def test_downsampling_covers_the_newest_row(count):
    rows = [{"ts": float(i + 1), "routed_fraction": 0.0, "ok": 1} for i in range(count)]
    rows[-1]["routed_fraction"] = 0.5
    series = build_donation_history(_Mgr(rows=rows), "all", now=float(count + 1))
    assert len(series) == 700
    assert series[-1]["routed_fraction"] > 0
    assert sum(1 for point in series if point["routed_fraction"] > 0) == 1


def test_downsampling_keeps_a_small_fraction():
    rows = [{"ts": float(i + 1), "routed_fraction": 0.001, "ok": 1} for i in range(1400)]
    series = build_donation_history(_Mgr(rows=rows), "all", now=2000.0)
    assert {point["routed_fraction"] for point in series} == {0.001}


@pytest.fixture
def constants(tmp_path, monkeypatch):
    path = tmp_path / "donation.json"
    path.write_text(
        json.dumps(
            {
                "recipient": "Pithead project",
                "project_address": DEST["project_address"],
                "endpoint": "a" * 56 + ".onion:3333",
                "kind": "onion",
                "tls_fingerprint": "",
            }
        ),
        encoding="utf-8",
    )
    monkeypatch.setattr(donation_views, "load_destination", partial(load_destination, path))


def test_build_state_serves_the_block_and_the_windowed_series(
    constants, enabled, state_manager, _data
):
    now = time.time()
    midnight = now - now % 86400
    inside = [midnight + (now - midnight) * 0.5, midnight + (now - midnight) * 0.75]
    for ts, fraction in ((now - 40 * 3600, 0.125), (inside[0], 0.25), (inside[1], 0.5)):
        state_manager.add_donation_history(ts, fraction, "P2POOL", True)
    state_manager._conn.executemany(
        "INSERT INTO donation_history (ts, routed_fraction, mode, ok) VALUES (?, ?, ?, ?)",
        [
            (float("inf"), 0.5, "m", 1),
            (inside[0], float("inf"), "m", 1),
            (inside[1], 0.5, "m", 9e999),
        ],
    )
    donation_record.save_record(state_manager, {"status": "donating", "slice_ends_at": now + 60})

    state = views.build_state(_data(), state_manager, "all")
    assert state["donation"]["available"] is True
    assert state["donation"]["recipient"] == "Pithead project"
    assert state["donation"]["address"] == DEST["project_address"]
    assert state["donation"]["status"] == "donating"
    assert state["donation"]["minutes_today"] == 7.5
    assert [p["routed_fraction"] for p in state["donation_history"]] == [0.125, 0.25, 0.5, 0.5]
    assert [p["ok"] for p in state["donation_history"]] == [1, 1, 1, 0]

    window = (inside[0] - 1, inside[1] + 1)
    zoomed = views.build_state(_data(), state_manager, "all", window)
    assert [p["routed_fraction"] for p in zoomed["donation_history"]] == [0.25, 0.5, 0.5]
    assert (
        views.build_state(_data(), state_manager, "all", (now - 86400 * 20, now - 86400 * 10))[
            "donation_history"
        ]
        == []
    )
    for payload in (state, zoomed):
        json.dumps(payload, allow_nan=False)


def test_build_state_reports_unavailable_for_the_shipped_constants(state_manager, _data):
    state_manager.add_donation_history(time.time() - 60, 0.25, "P2POOL", True)
    state = views.build_state(_data(), state_manager, "all")
    assert state["donation"] == {"available": False}
    assert [p["routed_fraction"] for p in state["donation_history"]] == [0.25]


def test_build_state_feeds_the_estimate_its_inputs(monkeypatch, _data, _state_mgr):
    monkeypatch.setattr(donation_views, "load_destination", lambda: DEST)
    stamp = time.time()
    data = _data()
    data["timestamp"] = stamp
    data["network"] = {"difficulty": 3e11, "reward": 6e11, "timestamp": stamp - 10}
    history = [{"timestamp": stamp, "v_p2pool": 10_000}]
    estimate = views.build_state(data, _state_mgr(history=history), "all")["donation"]["estimate"]
    assert estimate["basis"] == "model"
    assert estimate["as_of"] == stamp
