import time
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

import mining_dashboard.service.data_service as ds_mod
from mining_dashboard.service.data_service import DataService
from mining_dashboard.service.metrics import build_metrics
from mining_dashboard.service.notify.alert_service import AlertService
from mining_dashboard.service.notify.telegram_formatters import format_luck, format_pool
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.web.views.prometheus import render_prometheus
from tests.service.test_data_loop_counter import _driven_loop

NORMAL = 330e6
RESTART = 2.5e6


def _pool(shares_found, difficulty, chain="Main", height=15_601_739):
    return {
        "p2p": {"type": chain},
        "pool": {
            "difficulty": difficulty,
            "shares_found": shares_found,
            "last_share_time": time.time(),
            "blocks_found": 0,
            "sidechain_height": height,
            "pplns_window": 2160,
        },
    }


def _service(sm):
    proxy = MagicMock()
    proxy.get_workers.return_value = {"workers": []}
    proxy.get_summary.return_value = {
        "results": {"accepted": 0, "rejected": 0, "invalid": 0, "expired": 0, "best": [0]}
    }
    svc = DataService(sm, proxy, MagicMock())
    svc.docker_control = MagicMock()
    svc.docker_control.stop = AsyncMock(return_value=True)
    svc.docker_control.start = AsyncMock(return_value=True)
    svc.wallet_client = None
    svc.tari_wallet_client = None
    svc._sync_prices = AsyncMock()
    svc.update_checker = MagicMock(enabled=False)
    svc.rigforge_update_checker = MagicMock()
    svc.rigforge_update_checker.latest_release_cached.return_value = None
    return svc


async def _poll(sm, stats):
    svc = _service(sm)
    sleep = AsyncMock(side_effect=[None] * (len(stats) - 1) + [StopAsyncIteration])
    with _driven_loop(sleep), patch.object(ds_mod, "get_p2pool_stats", side_effect=stats):
        with pytest.raises(StopAsyncIteration):
            await svc.run()
    assert sleep.await_count == len(stats)


def _history():
    now = time.time()
    return [
        {"timestamp": now - 60 * i, "v": 10_000.0, "v_p2pool": 10_000.0, "v_xvb": 0.0}
        for i in range(120)
    ]


def _readings(sm):
    data = {
        "shares": sm.get_shares(),
        "pool": _pool(0, NORMAL),
        "monero_sync": {"percent": 100, "current": 10, "target": 10},
        "tari_sync": {"percent": 100, "current": 5, "target": 5},
    }
    metrics = build_metrics(data, sm, history=_history())
    alerts = AlertService(sinks=[])
    alerts._block_edges(10, 3_000_000, metrics.shares_in_window)
    payout = alerts._block_edges(11, 3_000_001, metrics.shares_in_window)
    prom = render_prometheus(metrics, 0.0, True)
    return {
        "count": metrics.shares_in_window,
        "luck": metrics.luck_pct,
        "pool_line": format_pool(metrics, data),
        "luck_line": format_luck(metrics),
        "payout": payout[-1][1],
        "prom_count": next(
            line for line in prom.splitlines() if line.startswith("pithead_shares_in_window ")
        ),
        "prom_luck": next(
            line for line in prom.splitlines() if line.startswith("pithead_luck_pct ")
        ),
    }


def _seed_history(sm):
    start = time.time() - 5.5 * 3600
    for i in range(10):
        sm.add_shares(1, start + i * 540, NORMAL)


def _within(after, before):
    return after <= before + 2 or abs(after - before) <= 0.1 * before


async def test_outage_restart_burst_leaves_every_reading_at_its_pre_burst_value(tmp_path):
    path = str(tmp_path / "state.db")
    sm = StateManager(db_path=path)
    _seed_history(sm)
    await _poll(sm, [_pool(100, NORMAL), _pool(101, NORMAL)])
    before = _readings(sm)
    assert before["count"] == 11
    assert before["luck"] > 0
    sm.close()

    sm = StateManager(db_path=path)
    await _poll(sm, [_pool(0, RESTART), _pool(75, RESTART), _pool(75, NORMAL)])
    after = _readings(sm)

    assert _within(after["count"], before["count"])
    assert _within(after["luck"], before["luck"])
    assert after["pool_line"] == before["pool_line"]
    assert after["luck_line"] == before["luck_line"]
    assert after["payout"] == before["payout"]
    assert f"you held {before['count']} PPLNS" in after["payout"]
    assert after["prom_count"] == before["prom_count"]
    assert after["prom_luck"] == before["prom_luck"]


async def test_first_run_with_no_history_records_shares(tmp_path):
    sm = StateManager(db_path=str(tmp_path / "state.db"))
    await _poll(sm, [_pool(0, RESTART), _pool(3, RESTART)])
    assert len(sm.get_shares()) == 3


async def test_normal_difficulty_batch_recorded_through_the_loop(tmp_path):
    sm = StateManager(db_path=str(tmp_path / "state.db"))
    _seed_history(sm)
    await _poll(sm, [_pool(40, NORMAL), _pool(42, NORMAL * 0.9)])
    assert len(sm.get_shares()) == 12


def _bootstrap_then_join():
    return [
        _pool(0, NORMAL),
        _pool(2, 100_000, height=1),
        _pool(47, 809_521, height=46),
        _pool(53, NORMAL),
        _pool(53, NORMAL),
        _pool(54, NORMAL),
    ]


@pytest.mark.parametrize("old_burst_rows", [0, 400])
async def test_private_bootstrap_chain_and_its_join_poll_record_nothing(tmp_path, old_burst_rows):
    sm = StateManager(db_path=str(tmp_path / "state.db"))
    if old_burst_rows:
        sm.add_shares(old_burst_rows, time.time() - 8 * 3600, 400_000)
    await _poll(sm, _bootstrap_then_join())
    recorded = [s["difficulty"] for s in sm.get_shares()][old_burst_rows:]
    assert recorded == [NORMAL]


async def test_burst_skipped_when_older_bursts_outnumber_real_shares(tmp_path):
    sm = StateManager(db_path=str(tmp_path / "state.db"))
    _seed_history(sm)
    sm.add_shares(75, time.time() - 3 * 3600, RESTART)
    await _poll(sm, [_pool(0, RESTART), _pool(75, RESTART)])
    assert len(sm.get_shares()) == 85
