# ruff: noqa: F403, F405
import re
import time

import pytest

from mining_dashboard.collector import host_facts
from mining_dashboard.config import config
from tests.web._server_support import *  # noqa: F403

SAMPLE = re.compile(r'^(pithead_[a-z0-9_]+)(\{[a-z]+="[^"\\]*"\})? (-?[0-9][0-9.e+-]*)$')
NOT_PUBLIC = re.compile(
    r"\b(?:\d{1,3}\.){3}\d{1,3}\b|(?:[0-9a-f]{2}[:_-]){5}[0-9a-f]{2}|[0-9a-f]{12}", re.I
)


def samples():
    now = time.time()
    values = {
        "cpu": 12.5,
        "load": [0.1, 0.2, 0.3],
        "memory": {"total": 100, "used": 40, "available": 60},
        "swap": {"total": 0, "used": 0},
        "temperature": {"coretemp Core 0": 41.0},
    }
    return {name: {"sampled_at": now, "value": v, "reason": None} for name, v in values.items()}


@pytest.fixture
def readers(monkeypatch):
    monkeypatch.setattr(
        host_facts, "filesystems", lambda: {"data": (1000, 400), "p2pool-stats": (2000, 900)}
    )
    monkeypatch.setattr(host_facts, "network", lambda: {"eth0": (11, 22)})
    monkeypatch.setattr(host_facts, "uptime_seconds", lambda: 77)
    monkeypatch.setattr(host_facts, "system_info", lambda: {"kernel": "6.1", "gpus": []})


@pytest.fixture
def serve(aiohttp_client, monkeypatch, app_data, readers):
    managers = []

    async def start(mode, host_samples=None):
        monkeypatch.setattr(config, "DASHBOARD_MODE", mode)
        app_data.setdefault("system", {})["host_resources"] = (
            samples() if host_samples is None else host_samples
        )
        managers.append(StateManager(db_path=":memory:"))
        return await aiohttp_client(create_app(managers[-1], app_data))

    yield start
    for manager in managers:
        manager.close()


def parse(body):
    types, series = {}, {}
    for line in body.strip().splitlines():
        if line.startswith("# TYPE "):
            _, _, name, kind = line.split()
            assert name not in types, f"{name} is typed twice"
            types[name] = kind
            continue
        match = SAMPLE.match(line)
        assert match, line
        name, labels = match[1], match[2] or ""
        assert name == list(types)[-1], f"{name} is not grouped under its TYPE line"
        assert (name, labels) not in series, line
        series[(name, labels)] = float(match[3])
    return types, series


def host_series(series):
    return {key: value for key, value in series.items() if key[0].startswith("pithead_host_")}


@pytest.mark.parametrize("mode", ["dashboard", "", "nonsense"])
async def test_dashboard_mode_serves_no_host_facts(serve, mode):
    client = await serve(mode)
    assert (await client.get("/api/system")).status == 404
    resp = await client.get("/metrics")
    assert resp.status == 200
    body = await resp.text()
    assert "pithead_workers_total" in body
    assert "pithead_host_" not in body


def test_fresh_install_default_is_dashboard_only():
    assert config.DASHBOARD_MODE == "dashboard"


@pytest.mark.parametrize("mode", ["api", "both"])
async def test_system_api_is_read_only_json(serve, mode):
    client = await serve(mode)
    resp = await client.get("/api/system")
    assert resp.status == 200
    assert resp.headers["Cache-Control"] == "no-store"
    assert await resp.json() == {"kernel": "6.1", "gpus": []}
    assert (await client.head("/api/system")).status == 200
    assert (await client.post("/api/system")).status == 405


async def test_the_onion_service_gets_no_host_facts_whatever_host_name_it_sends(serve, monkeypatch):
    monkeypatch.setattr(config, "MINING_NET_CIDR", "172.28.0.0/24")
    client = await serve("both")
    tor = {"X-Forwarded-For": "172.28.0.25", "Host": "pithead.local"}
    assert (await client.get("/api/system", headers=tor)).status == 404
    resp = await client.get("/metrics", headers=tor)
    assert resp.status == 200
    assert "pithead_host_" not in await resp.text()
    lan = {"X-Forwarded-For": "192.168.9.20"}
    assert (await client.get("/api/system", headers=lan)).status == 200


async def test_host_families_are_added_and_the_others_are_unchanged(serve):
    closed = await serve("dashboard")
    _, before = parse(await (await closed.get("/metrics")).text())
    client = await serve("api")
    types, series = parse(await (await client.get("/metrics")).text())
    assert set(series) - set(host_series(series)) == set(before)
    host = host_series(series)
    assert host[("pithead_host_cpu_used_percent", "")] == 12.5
    assert host[("pithead_host_load15", "")] == 0.3
    assert host[("pithead_host_memory_available_bytes", "")] == 60
    assert host[("pithead_host_swap_total_bytes", "")] == 0
    assert host[("pithead_host_filesystem_size_bytes", '{mount="data"}')] == 1000
    assert host[("pithead_host_filesystem_avail_bytes", '{mount="p2pool-stats"}')] == 900
    assert host[("pithead_host_temperature_celsius", '{sensor="coretemp Core 0"}')] == 41
    assert host[("pithead_host_network_receive_bytes_total", '{interface="eth0"}')] == 11
    assert host[("pithead_host_network_transmit_bytes_total", '{interface="eth0"}')] == 22
    assert host[("pithead_host_uptime_seconds", "")] == 77
    assert types["pithead_host_network_receive_bytes_total"] == "counter"
    assert types["pithead_host_cpu_used_percent"] == "gauge"
    assert all(v == 1 for k, v in host.items() if k[0] == "pithead_host_collector_up")
    assert not [labels for _, labels in series if NOT_PUBLIC.search(labels)]


async def test_an_unavailable_source_is_omitted_not_zero(serve, monkeypatch):
    client = await serve("api", host_samples={})
    for name, empty in (("filesystems", {}), ("network", {}), ("uptime_seconds", None)):
        monkeypatch.setattr(host_facts, name, lambda empty=empty: empty)
    _, series = parse(await (await client.get("/metrics")).text())
    host = host_series(series)
    assert {name for name, _ in host} == {"pithead_host_collector_up"}
    assert len(host) == 8
    assert set(host.values()) == {0}
