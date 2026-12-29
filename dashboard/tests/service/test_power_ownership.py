from datetime import UTC, datetime

from mining_dashboard.service.data_helpers import _merge_direct_stats
from mining_dashboard.web.views import infra_views
from mining_dashboard.web.views.infra_views import build_energy


def _fresh(report):
    return {"generated_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"), **report}


def _reply(endpoint, watts):
    return {
        "api_ok": True,
        "endpoint": endpoint,
        **_fresh({}),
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


def _energy(monkeypatch, workers):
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
    monkeypatch.setattr(infra_views.config, "DASHBOARD_WORKERS", [])
    return build_energy(workers)


def test_renamed_rig_counts_measured_power_once(monkeypatch):
    rows = [
        _row("old", "10.0.0.1", connections=0, hs=1400),
        _row("new", "10.0.0.1", connections=1, hs=1400),
    ]
    merged = _merge_direct_stats(
        rows, [_reply("10.0.0.1:8081", 140.0), _reply("10.0.0.1:8081", 140.0)], "3333"
    )
    assert sum("rigforge" in w for w in merged) == 1
    assert merged[1]["rigforge"]["power"]["watts"] == 140.0
    got = _energy(monkeypatch, merged)
    assert got["total_watts"] == 140.0
    assert got["hs_per_watt"] == 10.0


def test_two_connected_rows_behind_one_feed_count_power_once(monkeypatch):
    rows = [
        _row("a", "10.0.0.1", connections=1, hs=1400),
        _row("b", "10.0.0.1", connections=1, hs=1400),
    ]
    merged = _merge_direct_stats(
        rows, [_reply("10.0.0.1:8081", 140.0), _reply("10.0.0.1:8081", 140.0)], "3333"
    )
    assert sum("rigforge" in w for w in merged) == 1
    got = _energy(monkeypatch, merged)
    assert got["total_watts"] == 140.0


def test_two_apis_each_count_their_power(monkeypatch):
    rows = [
        _row("a", "10.0.0.1", connections=1, hs=1000),
        _row("b", "10.0.0.2", connections=1, hs=1000),
    ]
    merged = _merge_direct_stats(
        rows, [_reply("10.0.0.1:8081", 100.0), _reply("10.0.0.2:8081", 50.0)], "3333"
    )
    assert all("rigforge" in w for w in merged)
    got = _energy(monkeypatch, merged)
    assert got["total_watts"] == 150.0
