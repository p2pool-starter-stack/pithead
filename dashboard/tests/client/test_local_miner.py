import json
from unittest.mock import MagicMock

import pytest

from mining_dashboard.client import xmrig_client as xc
from mining_dashboard.client.xmrig_client import XMRigWorkerClient
from mining_dashboard.config import config as cfg
from mining_dashboard.config.worker_endpoints import load_local_miner
from mining_dashboard.service.data_helpers import _merge_direct_stats
from mining_dashboard.service.worker_probe import WorkerProber
from tests.client.test_xmrig_client import FakeResponse, FakeSession

GATEWAY = "172.28.0.1"
TOKEN = "b" * 64
LOCAL = {
    "name": "pithead",
    "host": "127.0.0.1",
    "port": 8081,
    "read_token": TOKEN,
    "local_miner": True,
}


@pytest.fixture
def local_endpoints(monkeypatch):
    monkeypatch.setattr(xc, "WORKER_ENDPOINTS", [LOCAL])


@pytest.mark.asyncio
async def test_a_non_gateway_row_is_never_tagged_as_the_local_miner(local_endpoints):
    row = {"name": "pithead", "ip": "10.0.0.7", "status": "online"}
    session = FakeSession(response=FakeResponse(200, {"uptime": 5}))
    [result] = await WorkerProber().probe(XMRigWorkerClient(session), [row])
    assert "local_miner" not in result
    assert [url for url, _ in session.calls] == ["http://10.0.0.7:8080/1/summary"]


@pytest.mark.asyncio
async def test_a_reply_cannot_claim_to_be_the_local_miner(local_endpoints):
    row = {"name": "rig9", "ip": "10.0.0.7", "status": "online", "uptime": 5}
    session = FakeSession(response=FakeResponse(200, {"uptime": 9, "local_miner": True}))
    [result] = await WorkerProber().probe(XMRigWorkerClient(session), [row])
    assert "local_miner" not in result
    [w] = _merge_direct_stats([row], [result], "3333")
    assert w["ip"] == "10.0.0.7" and "local_miner" not in w


@pytest.mark.asyncio
async def test_own_miner_is_probed_at_the_rendered_host_and_port(local_endpoints):
    session = FakeSession(response=FakeResponse(200, {"uptime": 5}))
    result = await XMRigWorkerClient(session).get_stats(GATEWAY, "pithead")
    assert result["api_ok"] is True
    [(url, headers)] = session.calls
    assert url == "http://127.0.0.1:8081/1/summary"
    assert headers == {"Authorization": f"Bearer {TOKEN}"}


@pytest.mark.asyncio
@pytest.mark.parametrize("source", ["172.28.0.30", "172.28.0.1:5000x", "10.0.0.7", "127.0.0.1"])
async def test_same_name_from_anywhere_but_the_gateway_is_not_probed(local_endpoints, source):
    session = FakeSession(response=FakeResponse(200, {"uptime": 5}))
    await XMRigWorkerClient(session).get_stats(source, "pithead")
    assert session.calls == [] or "127.0.0.1" not in session.calls[0][0]
    assert not XMRigWorkerClient(session).is_local_miner(source, "pithead")


@pytest.mark.asyncio
async def test_other_bridge_clients_are_still_not_probed(local_endpoints):
    session = FakeSession(response=FakeResponse(200, {"uptime": 5}))
    assert await XMRigWorkerClient(session).get_stats("172.28.0.30", "rig9") == {}
    assert await XMRigWorkerClient(session).get_stats(GATEWAY, "rig9") == {}
    assert session.calls == []


@pytest.mark.asyncio
async def test_unreachable_api_is_reported_as_such(local_endpoints):
    session = FakeSession(exc=OSError("refused"))
    row = {"name": "pithead", "ip": GATEWAY, "status": "online", "uptime": 5}
    [result] = await WorkerProber().probe(XMRigWorkerClient(session), [row])
    assert result == {
        "api_ok": False,
        "adopted": False,
        "local_miner": True,
        "endpoint": "127.0.0.1:8081",
    }
    [w] = _merge_direct_stats([row], [result], "3333")
    assert w["mining"]["state"] == "api_unreachable"
    assert w["local_miner"] is True and GATEWAY not in w["ip"]


def test_merge_hides_the_bridge_address_on_a_healthy_row():
    extra = {"api_ok": True, "adopted": False, "local_miner": True, "uptime": 9}
    [w] = _merge_direct_stats(
        [{"name": "pithead", "ip": GATEWAY, "status": "online", "uptime": 5}], [extra], "3333"
    )
    assert w["ip"] == "this machine" and w["local_miner"] is True


def test_loader_accepts_only_loopback_and_a_valid_read_token(tmp_path):
    path = tmp_path / "local-miner.json"
    good = {"name": "pithead", "host": "127.0.0.1", "port": 8081, "read_token": TOKEN}
    path.write_text(json.dumps(good))
    assert load_local_miner(str(path)) == LOCAL
    for bad in ({"host": "10.0.0.5"}, {"read_token": "x"}, {"port": 0}, {"name": ""}):
        path.write_text(json.dumps({**good, **bad}))
        assert load_local_miner(str(path)) is None
    path.write_text("nope")
    assert load_local_miner(str(path)) is None
    assert load_local_miner(str(tmp_path / "missing.json")) is None


def test_endpoints_include_the_local_miner_unless_a_named_entry_exists(tmp_path, monkeypatch):
    config_path, local_path = tmp_path / "config.json", tmp_path / "local-miner.json"
    config_path.write_text(json.dumps({}))
    local_path.write_text(
        json.dumps({"name": "pithead", "host": "127.0.0.1", "port": 8081, "read_token": TOKEN})
    )
    monkeypatch.setattr(cfg, "HOST_CONFIG_PATH", str(config_path))
    monkeypatch.setattr(cfg, "WORKER_READ_TOKENS_PATH", str(tmp_path / "worker-read-tokens.json"))
    monkeypatch.setattr(cfg, "DASHBOARD_WORKERS", None)
    assert cfg.current_worker_endpoints() == [LOCAL]
    config_path.write_text(json.dumps({"workers": {"list": [{"name": "pithead"}]}}))
    assert cfg.current_worker_endpoints() == [{"name": "pithead"}]


@pytest.mark.asyncio
async def test_an_unprobed_offline_row_is_still_tagged_and_hides_the_gateway(local_endpoints):
    row = {"name": "pithead", "ip": GATEWAY, "status": "offline", "uptime": 0}
    session = FakeSession(response=FakeResponse(200, {}))
    [result] = await WorkerProber().probe(XMRigWorkerClient(session), [row])
    assert result == {"local_miner": True, "endpoint": "127.0.0.1:8081"}
    assert session.calls == []
    [w] = _merge_direct_stats([row], [result], "3333")
    assert w["ip"] == "this machine" and w["mining"]["state"] == "unknown"


def test_worker_inspect_never_treats_the_local_miner_as_an_editable_descriptor(monkeypatch):
    from mining_dashboard.web.views import worker_detail

    monkeypatch.setattr(worker_detail.config, "current_worker_endpoints", lambda: [LOCAL])
    detail = worker_detail.build_worker_detail(
        "pithead", {"workers": [{"name": "pithead"}]}, MagicMock()
    )
    assert detail["editable"] is False


@pytest.mark.asyncio
@pytest.mark.parametrize("name", [None, ""])
async def test_a_row_without_a_name_is_probed_without_raising(local_endpoints, name):
    session = FakeSession(response=FakeResponse(200, {"uptime": 5}))
    row = {"name": name, "ip": "8.8.8.8", "status": "offline"}
    assert XMRigWorkerClient(session).is_local_miner(GATEWAY, name) is False
    [result] = await WorkerProber().probe(XMRigWorkerClient(session), [row])
    assert result == {"endpoint": "8.8.8.8:8080"}
    assert session.calls == []


@pytest.mark.parametrize(
    "source", ["172.28.0.30", "10.0.0.7", "not-an-address", "172.28.0.1:5000x"]
)
def test_a_non_gateway_source_never_reloads_the_endpoints(monkeypatch, source):
    def boom():
        raise AssertionError("endpoints reloaded")

    monkeypatch.setattr(xc, "WORKER_ENDPOINTS", None)
    monkeypatch.setattr(xc, "current_worker_endpoints", boom)
    assert XMRigWorkerClient(MagicMock()).is_local_miner(source, "pithead") is False
