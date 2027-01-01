from datetime import UTC, datetime

import pytest

from mining_dashboard.service.data_helpers import _merge_direct_stats
from mining_dashboard.service.workers.worker_refresh import preserve_newer_reports
from mining_dashboard.web.views import infra_views
from mining_dashboard.web.views.infra_views import build_energy


def _reply(endpoint, watts, generated_at=None):
    return {
        "api_ok": True,
        "endpoint": endpoint,
        "generated_at": generated_at or datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "rigforge": {"power": {"watts": watts, "hs_per_watt": None}},
    }


def _row(name, ip, connections, hs):
    return {
        "name": name,
        "ip": ip,
        "status": "online",
        "h10": hs,
        "h60": hs,
        "h15": hs,
        "uptime": 0,
        "connections": connections,
    }


def _energy(monkeypatch, workers, estimates=()):
    monkeypatch.setattr(
        infra_views.config,
        "DASHBOARD_ENERGY",
        {
            "cost_per_kwh": 0.0,
            "xmr_price": 0.0,
            "tari_price": 0.0,
            "currency": "USD",
            "price_feed": False,
        },
    )
    monkeypatch.setattr(
        infra_views.config, "DASHBOARD_WORKERS", [{"name": n, "watts": 90} for n in estimates]
    )
    return build_energy(workers)


def _merge(rows, *replies):
    return _merge_direct_stats(rows, list(replies), "3333")


@pytest.mark.parametrize("age", [5, 15, 30, 60, 120])
def test_renamed_rig_counts_measured_power_once(monkeypatch, age):
    gone, back = max(0, 60 - age) / 60, min(60, age) / 60
    merged = _merge(
        [
            _row("old", "10.0.0.1", 0, 1400 * gone),
            _row("new", "10.0.0.1", 1, 1400 * back),
        ],
        _reply("10.0.0.1:8081", 140.0),
        _reply("10.0.0.1:8081", 140.0),
    )
    got = _energy(monkeypatch, merged, estimates=("old",))
    assert got["total_watts"] == 140.0
    assert got["hs_per_watt"] == 10.0
    assert got["incomplete"] is False
    assert [w["name"] for w in got["per_worker"]] == ["new"]
    assert all("rigforge" in w for w in merged)


def test_disconnected_rows_split_the_rate_across_both_names(monkeypatch):
    merged = _merge(
        [_row("old", "10.0.0.1", 0, 0), _row("new", "10.0.0.1", 0, 1400)],
        _reply("10.0.0.1:8081", 140.0),
        _reply("10.0.0.1:8081", 140.0),
    )
    got = _energy(monkeypatch, merged)
    assert got["total_watts"] == 140.0
    assert got["hs_per_watt"] == 10.0


def test_two_connected_rows_behind_one_feed_count_power_once(monkeypatch):
    merged = _merge(
        [_row("a", "10.0.0.1", 1, 700), _row("b", "10.0.0.1", 1, 700)],
        _reply("10.0.0.1:8081", 140.0),
        _reply("10.0.0.1:8081", 140.0),
    )
    got = _energy(monkeypatch, merged)
    assert got["total_watts"] == 140.0
    assert got["hs_per_watt"] == 10.0
    assert got["incomplete"] is False


def test_two_apis_each_count_their_power(monkeypatch):
    merged = _merge(
        [_row("a", "10.0.0.1", 1, 1000), _row("b", "10.0.0.2", 1, 1000)],
        _reply("10.0.0.1:8081", 100.0),
        _reply("10.0.0.2:8081", 50.0),
    )
    assert _energy(monkeypatch, merged)["total_watts"] == 150.0


def test_two_apis_on_one_host_with_different_ports_each_count(monkeypatch):
    merged = _merge(
        [_row("a", "10.0.0.1", 1, 1000), _row("b", "10.0.0.1", 1, 1000)],
        _reply("10.0.0.1:8081", 100.0),
        _reply("10.0.0.1:8082", 50.0),
    )
    assert _energy(monkeypatch, merged)["total_watts"] == 150.0


def test_a_stale_reading_does_not_take_ownership(monkeypatch):
    merged = _merge(
        [_row("a", "10.0.0.1", 1, 1000), _row("b", "10.0.0.1", 0, 1000)],
        _reply("10.0.0.1:8081", 140.0, generated_at="2000-01-01T00:00:00Z"),
        _reply("10.0.0.1:8081", 140.0),
    )
    assert _energy(monkeypatch, merged)["total_watts"] == 140.0


def test_the_reading_stays_when_the_first_offline_row_is_dropped(monkeypatch):
    rows = [_row("old", "10.0.0.1", 0, 0), _row("new", "10.0.0.1", 0, 1400)]
    rows[0]["status"] = "offline"
    merged = _merge(rows, _reply("10.0.0.1:8081", 140.0), _reply("10.0.0.1:8081", 140.0))
    assert _energy(monkeypatch, merged)["total_watts"] == 140.0
    assert [w["name"] for w in _energy(monkeypatch, merged)["per_worker"]] == ["new"]
    assert _energy(monkeypatch, merged[1:])["total_watts"] == 140.0


def test_a_report_carried_over_failed_probes_is_still_counted_once(monkeypatch):
    def rows():
        return [_row("old", "10.0.0.1", 0, 1400), _row("new", "10.0.0.1", 1, 1400)]

    reply = _reply("10.0.0.1:8081", 140.0)
    for replies in (({}, {}), ({}, reply)):
        first = _merge(rows(), reply, reply)
        second = _merge(rows(), *replies)
        preserve_newer_reports(first, second)
        assert _energy(monkeypatch, second)["total_watts"] == 140.0


def test_a_moved_miners_api_keeps_its_power_in_the_total(monkeypatch):
    api = "10.0.0.1:8081"
    away = _reply(api, 140.0) | {"connection": {"pool": "127.0.0.1:1", "uptime": 60}}
    plain = {k: v for k, v in away.items() if k != "rigforge"}
    failed, unprobed = {"api_ok": False, "endpoint": api}, {"endpoint": api}
    last = []
    for replies in (
        (away, away),
        (failed, failed),
        (plain, plain),
        (unprobed, away),
        (unprobed, failed),
        (unprobed, failed),
    ):
        merged = _merge(
            [_row("moved", "10.0.0.1", 0, 0), _row("here", "10.0.0.1", 1, 1400)], *replies
        )
        preserve_newer_reports(last, merged)
        last = merged
        assert not merged[1].get("rigforge")
        got = _energy(monkeypatch, merged, estimates=("here",))
        assert (got["total_watts"], got["hs_per_watt"], got["incomplete"]) == (140.0, 10.0, False)


def test_a_moved_miners_api_power_is_read_from_the_connected_rows_probe(monkeypatch):
    api = "10.0.0.1:8081"
    away = _reply(api, 140.0) | {"connection": {"pool": "127.0.0.1:1", "uptime": 60}}
    rows = [_row("moved", "10.0.0.1", 0, 0), _row("here", "10.0.0.1", 1, 1400)]
    rows[0]["status"] = "offline"
    got = _energy(monkeypatch, _merge(rows, {"endpoint": api}, away), estimates=("here",))
    assert (got["total_watts"], got["hs_per_watt"]) == (140.0, 10.0)
