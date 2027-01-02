import time
from contextlib import ExitStack
from datetime import UTC, datetime, timedelta
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

import mining_dashboard.service.data_service as ds_mod
from mining_dashboard.service import mining_verdict
from mining_dashboard.service.workers import worker_refresh
from tests.service._data_service_support import _FakeClientSession, _make_service

LOCAL_POOL = "192.168.1.5:3333"
API = "10.0.0.1:8081"


@pytest.fixture(autouse=True)
def local_pithead(monkeypatch):
    monkeypatch.setattr(mining_verdict.config, "HOST_IP", "192.168.1.5")
    monkeypatch.setattr(mining_verdict.config, "STRATUM_PORT", 3333)


def _proxy(**connections):
    now_ms = int(time.time() * 1000)
    return {
        "workers": [
            [name, "10.0.0.1", count, 5, 0, 0, 0, now_ms, 2, 2, 2, 2, 2]
            for name, count in connections.items()
        ]
    }


def _reply(pool, version="1.9.0", age=0):
    stamp = datetime.now(UTC) - timedelta(seconds=age)
    return {
        "api_ok": True,
        "endpoint": API,
        "connection": {"pool": pool, "uptime": 60},
        "generated_at": stamp.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "rigforge": {"version": version, "power": {"watts": 140}},
    }


async def _passes(polls, replies):
    svc, sm, proxy = _make_service()
    sm.is_db_healthy.return_value = True
    proxy.get_workers.side_effect = polls
    svc._apply_worker_rejection = AsyncMock()
    seen = []
    worker_client = MagicMock()
    worker_client.get_stats = AsyncMock(side_effect=lambda ip, name: dict(replies[len(seen)]))
    worker_client.is_local_miner = MagicMock(return_value=False)
    tari_client = MagicMock()
    tari_client.get_sync_status = AsyncMock(return_value={"is_syncing": False, "reachable": True})
    tari_client.close = AsyncMock()

    async def end_of_pass(_):
        workers = {w["name"]: w for w in svc.latest_data["workers"]}
        seen.append((workers, svc.latest_data["total_live_h15"]))
        if len(seen) == len(polls):
            raise StopAsyncIteration

    stubs = {
        "ClientSession": _FakeClientSession,
        "XMRigWorkerClient": MagicMock(return_value=worker_client),
        "TariClient": MagicMock(return_value=tari_client),
        "get_stratum_stats": lambda: {},
        "get_network_stats": lambda: {"height": 100},
        "get_tari_stats": lambda *_: {"active": True, "height": 3},
        "get_p2pool_stats": lambda: {"pool": {"last_share_time": 0, "difficulty": 0}},
        "get_monero_sync_status": AsyncMock(return_value={"is_syncing": False, "reachable": True}),
        "get_disk_usage": lambda: {},
        "get_hugepages_status": lambda: ("Enabled", "ok", "1/2"),
        "get_memory_usage": lambda: {},
        "get_load_average": lambda: "0",
        "get_cpu_usage": lambda: "0%",
        "get_cpu_avx2": lambda: True,
    }
    with ExitStack() as stack:
        for name, stub in stubs.items():
            stack.enter_context(patch.object(ds_mod, name, stub))
        stack.enter_context(patch("asyncio.sleep", end_of_pass))
        with pytest.raises(StopAsyncIteration):
            await svc.run()
    return seen


async def test_failed_proxy_poll_keeps_the_backup_verdict_of_a_moved_rig():
    seen = await _passes(
        [_proxy(solo=1), OSError("proxy stopped")], [_reply("192.168.1.5:3344")] * 2
    )
    assert [(rows["solo"]["mining"]["state"], total) for rows, total in seen] == [
        ("mining_here", 2000),
        ("on_backup", 0),
    ]


async def test_row_drops_the_report_it_took_while_both_miners_were_here():
    seen = await _passes(
        [_proxy(a=1, b=1), _proxy(a=0, b=1), _proxy(a=0, b=1)],
        [
            _reply(LOCAL_POOL, age=20),
            _reply("10.9.9.9:3333", "1.9.1", age=10),
            _reply("10.9.9.9:3333", "1.9.2"),
        ],
    )
    first, *moved = [rows for rows, _ in seen]
    assert [first[n]["mining"]["state"] for n in "ab"] == ["mining_here", "mining_here"]
    assert first["b"]["rigforge"]["version"] == "1.9.0"
    for rows, version in zip(moved, ("1.9.1", "1.9.2"), strict=True):
        assert [rows[n]["mining"]["state"] for n in "ab"] == ["on_backup", "mining_here"]
        assert rows["a"]["rigforge"]["version"] == version
        assert rows["b"]["rigforge"] is None


@pytest.mark.parametrize("refresh", ["upgrade", "donation"])
async def test_targeted_refresh_keeps_a_moved_miners_report_off_the_row(refresh):
    reply = _reply("10.9.9.9:3333", "1.9.1")
    reply["rigforge"] |= {
        "config": {"DONATION": 1},
        "control": {"change_id": "abc", "status": "applied"},
    }
    client = MagicMock()
    client.get_stats = AsyncMock(return_value=reply)
    row = {"name": "b", "ip": "10.0.0.1", "rigforge": None, "shared_report": None}
    once = {"worker_client": client, "attempts": 1, "sleep": AsyncMock()}
    if refresh == "upgrade":
        done = worker_refresh.refresh_worker_after_upgrade({"workers": [row]}, "b", "1.9.1", **once)
    else:
        done = worker_refresh.refresh_donation_after_apply(
            {"workers": [row]}, MagicMock(), "b", "abc", 1, **once
        )
    assert await done is True
    assert row["rigforge"] is None
    assert row["shared_report"]["version"] == "1.9.1"
