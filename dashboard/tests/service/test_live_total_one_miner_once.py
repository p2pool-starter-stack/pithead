import asyncio
from unittest.mock import MagicMock

import pytest

from mining_dashboard.client import xmrig_client as xc
from mining_dashboard.config.config import STRATUM_PORT, TIER_DEFAULTS
from mining_dashboard.service import data_helpers as dh
from mining_dashboard.service.live_total import live_total
from mining_dashboard.service.metrics import build_metrics
from mining_dashboard.service.worker_probe import WorkerProber
from mining_dashboard.web.views.infra_views import build_workers
from mining_dashboard.web.views.series_views import build_hashrate
from tests.client.test_xmrig_client import FakeGet, FakeResponse, FakeSession

NOW = 1_800_000_000
HOST = "192.0.2.10"
API = f"{HOST}:8080"


class RigApis(FakeSession):
    def __init__(self, rates, pool=f"localhost:{STRATUM_PORT}", token=None):
        super().__init__()
        self.rates, self.pool, self.token = rates, pool, token

    def get(self, url, headers=None, **kwargs):
        netloc = url.split("/")[2]
        refused = self.token and (headers or {}).get("Authorization") != f"Bearer {self.token}"
        if netloc not in self.rates or refused:
            return FakeGet(FakeResponse(401), None)
        summary = {
            "kind": "miner",
            "uptime": 300,
            "hashrate": {"total": [self.rates[netloc]] * 3},
            "connection": {"uptime": 120, "pool": self.pool},
        }
        return FakeGet(FakeResponse(200, summary), None)


@pytest.fixture(autouse=True)
def open_apis(monkeypatch):
    monkeypatch.setattr(xc, "WORKER_ENDPOINTS", [])
    monkeypatch.setattr(xc, "XMRIG_API_AUTH", "none")
    monkeypatch.setattr(xc, "XMRIG_API_PORT", 8080)


def _row(name, connections, share_age, minute, ten, ip=HOST):
    return [name, ip, connections, 10, 0, 0, 0, (NOW - share_age) * 1000, minute, ten, 0, 0, 0]


def _header(rows, apis):
    workers = dh._normalize_proxy_workers({"workers": rows}, now=NOW)
    results = asyncio.run(WorkerProber().probe(xc.XMRigWorkerClient(apis), workers))
    merged = dh._merge_direct_stats(workers, results, "3333")
    assert any(w["api_ok"] for w in merged) == bool(apis.rates)
    sm = MagicMock()
    sm.get_history.return_value = []
    sm.get_xvb_stats.return_value = {"current_mode": "P2POOL"}
    sm.get_tiers.return_value = TIER_DEFAULTS
    metrics = build_metrics({"shares": [], "workers": merged}, sm)
    return build_hashrate(metrics, "", "", "")["total"], merged


def _renamed(age):
    gone, back = max(0, 60 - age) / 60, min(60, age) / 60
    return [
        _row("old", 0, age, 15 * gone, 15 * (600 - age) / 600),
        _row("new", 1, 1, 15 * back, 15 * age / 600),
    ]


@pytest.mark.parametrize("age", [5, 30, 60, 120, 300])
def test_renamed_rig_counts_its_own_reading_once(age):
    total, merged = _header(_renamed(age), RigApis({API: 15000}))
    assert [w["status"] for w in merged] == ["online", "online"]
    assert [w.get("telemetry_live") for w in merged] == [None, 15000]
    assert total == "15.00 kH/s"


@pytest.mark.parametrize("age", [30, 120, 300])
def test_renamed_rig_without_an_api_counts_once(age):
    total, merged = _header(_renamed(age), RigApis({}))
    assert [w["status"] for w in merged] == ["online", "online"]
    assert total == "15.00 kH/s"


def test_renamed_rig_whose_api_still_expects_the_old_name_counts_once(monkeypatch):
    monkeypatch.setattr(xc, "XMRIG_API_AUTH", "name")
    total, merged = _header(_renamed(120), RigApis({API: 15000}, token="old"))
    assert [w["api_ok"] for w in merged] == [True, False]
    assert total == "15.00 kH/s"


@pytest.mark.parametrize(("reading", "expected"), [(15000, "18.00 kH/s"), (2000, "14.00 kH/s")])
def test_two_miners_behind_one_api_both_count(reading, expected):
    rows = [_row("big", 1, 5, 12, 15), _row("small", 1, 5, 3, 2)]
    for order in (rows, rows[::-1]):
        total, merged = _header(order, RigApis({API: reading}))
        assert [w.get("telemetry_live") for w in merged].count(reading) == 1
        assert total == expected


def test_a_burst_of_shares_does_not_move_the_reading_to_the_other_miner():
    rows = [_row("big", 1, 5, 30, 15), _row("small", 1, 5, 2, 2)]
    assert _header(rows, RigApis({API: 15000}))[0] == "17.00 kH/s"


def test_two_rigs_sharing_one_worker_name_both_count():
    assert _header([_row("rig", 2, 5, 17, 17)], RigApis({API: 15000}))[0] == "17.00 kH/s"


def test_a_shared_name_beside_a_single_rig_keeps_every_contribution():
    rows = [_row("shared", 2, 5, 17, 17), _row("single", 1, 5, 3, 2)]
    assert _header(rows, RigApis({API: 15000}))[0] == "20.00 kH/s"
    assert _header(rows, RigApis({API: 2000}))[0] == "19.00 kH/s"


def test_two_miners_with_their_own_apis_on_one_host_both_use_their_readings(monkeypatch):
    entries = [{"name": n, "host": HOST, "port": p} for n, p in (("a", 8081), ("b", 8082))]
    monkeypatch.setattr(xc, "WORKER_ENDPOINTS", entries)
    apis = RigApis({f"{HOST}:8081": 15000, f"{HOST}:8082": 2000})
    assert _header([_row("a", 1, 5, 1, 1), _row("b", 1, 5, 1, 1)], apis)[0] == "17.00 kH/s"


@pytest.mark.parametrize(
    ("age", "minute", "expected"), [(20, 10, "10.00 kH/s"), (120, 0, "0.00 H/s")]
)
def test_rig_gone_to_a_pool_the_dashboard_cannot_place_stops_counting(age, minute, expected):
    apis = RigApis({API: 15000}, pool="pool.example:3333")
    total, merged = _header([_row("rig", 0, age, minute, 12)], apis)
    assert (merged[0]["status"], merged[0]["mining"]["state"]) == ("online", "unknown")
    assert total == expected


def test_a_row_that_lost_its_connection_keeps_counting_beside_a_different_rig():
    rows = [_row("rig", 0, 5, 4, 5), _row("other", 1, 5, 9, 9, ip="192.0.2.11")]
    assert _header(rows, RigApis({"192.0.2.11:8080": 15000}))[0] == "19.00 kH/s"


def test_state_rows_carry_the_inputs_of_the_total():
    rows = {r["name"]: r for r in build_workers(_header(_renamed(30), RigApis({API: 15000}))[1])}
    inputs = ("proxy_connections", "telemetry_live", "proxy_h60", "proxy_h15")
    assert [rows["old"][k] for k in inputs] == [0, None, 7500, 14250]
    assert [rows["new"][k] for k in inputs] == [1, 15000, 7500, 750]


def test_a_connected_rig_between_shares_counts_its_ten_minute_rate():
    assert _header([_row("slow", 1, 90, 0, 0.7)], RigApis({}))[0] == "700.00 H/s"


def test_a_proxy_row_without_a_connection_count_keeps_its_reading():
    legacy = {"id": "old", "ip": HOST, "hashrate": [100, 200, 300]}
    assert _header([legacy], RigApis({API: 15000}))[0] == "15.00 kH/s"


@pytest.mark.parametrize("restart", [False, True])
def test_connected_row_ignores_a_moved_miners_feed_after_a_failed_probe(restart):
    rows = [_row("a", 0, 400, 0, 0), _row("b", 1, 1, 2, 2)]
    elsewhere = RigApis({API: 9000}, pool="203.0.113.9:3333")
    prober = WorkerProber()
    for apis in (elsewhere, RigApis({}), elsewhere, elsewhere):
        workers = dh._normalize_proxy_workers({"workers": rows}, now=NOW)
        if restart:
            prober = WorkerProber()
        results = asyncio.run(prober.probe(xc.XMRigWorkerClient(apis), workers))
        merged = dh._merge_direct_stats(workers, results, "3333")
    assert [(w["name"], w["status"], w.get("api_ok")) for w in merged] == [
        ("a", "offline", None),
        ("b", "online", True),
    ]
    assert merged[1]["mining"]["state"] == "mining_here"
    shown = {w["name"]: w for w in build_workers(merged)}["b"]
    assert (shown["h60"], shown["telemetry_h60"]) == (2000, None)
    assert live_total(merged) == 2000
