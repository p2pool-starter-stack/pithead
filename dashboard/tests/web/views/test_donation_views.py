import json

import pytest

from mining_dashboard.config import config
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

    def get_donation_history(self, since=0.0):
        return [r for r in self.rows if r["ts"] >= since]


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
    assert block["estimate"] is None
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


def test_defaults_when_destination_loaded_from_the_shipped_file(monkeypatch):
    assert build_donation(_Mgr(), NOW) == {"available": False}


def test_history_series_shape():
    rows = [{"ts": 100.0, "routed_fraction": 0.25, "mode": "m", "ok": 1}]
    assert build_donation_history(rows, "all") == [{"x": 100000, "routed_fraction": 0.25, "ok": 1}]
