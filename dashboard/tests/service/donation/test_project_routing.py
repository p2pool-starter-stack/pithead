import asyncio
import json
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from mining_dashboard.config import config as config_module
from mining_dashboard.service.donation import executor as executor_module
from mining_dashboard.service.donation import pools as pools_module
from mining_dashboard.service.donation.pools import build_pools

DEST = {
    "available": True,
    "recipient": "Pithead project",
    "project_address": "4" + "A" * 94,
    "endpoint": "a" * 56 + ".onion:4247",
    "kind": "onion",
    "tls_fingerprint": "",
}

WALLET = "4" + "W" * 94
DONOR = "donor-id-123"


def _enable(monkeypatch, percent=1.0, tor=True):
    monkeypatch.setattr(config_module, "DONATION_ENABLED", True)
    monkeypatch.setattr(config_module, "DONATION_PERCENT", percent)
    monkeypatch.setattr(config_module, "DONATION_TOR_ENABLED", tor)
    monkeypatch.setattr(pools_module, "DONATION_TOR_ENABLED", tor)


def _fake_algo(algo, *, debt_seconds=54.0, max_fraction=0.85):
    algo.switch_miners = AsyncMock()
    algo._smart_sleep = AsyncMock()
    algo._max_donation_fraction = MagicMock(return_value=max_fraction)
    saved = []
    algo.state_manager.get_kv.return_value = (
        json.dumps({"debt_seconds": debt_seconds}) if debt_seconds else None
    )
    algo.state_manager.set_kv.side_effect = lambda key, value: saved.append(json.loads(value))
    algo.state_manager.add_donation_history.reset_mock()
    return saved


async def _cycle(algo, decision="SPLIT", xvb_ms=120_000, clock_value=5000.0):
    with patch.object(executor_module, "load_destination", return_value=DEST):
        return await executor_module.run_donation_cycle(
            algo,
            current_hr=10_000.0,
            stable_hr=10_000.0,
            p2pool_stats={},
            p2p_stats={},
            xvb_stats={},
            shares=[],
            decision=decision,
            xvb_ms=xvb_ms,
            clock=lambda: clock_value,
        )


class TestPools:
    def test_disabled_payloads_are_two_pools(self):
        with (
            patch.object(pools_module, "XVB_TOR_ENABLED", True),
            patch.object(pools_module, "XVB_TOR_SOCKS5", "127.0.0.1:9050"),
        ):
            p2pool = build_pools(
                "P2POOL",
                {"available": False},
                donation_enabled=False,
                donation_percent=0.0,
                p2pool_url="127.0.0.1:3333",
                p2pool_user=WALLET,
                xvb_url="eu.xmrvsbeast.com:4247",
                xvb_user=DONOR,
            )
            xvb = build_pools(
                "XVB",
                {"available": False},
                donation_enabled=False,
                donation_percent=0.0,
                p2pool_url="127.0.0.1:3333",
                p2pool_user=WALLET,
                xvb_url="eu.xmrvsbeast.com:4247",
                xvb_user=DONOR,
            )
        assert p2pool == [
            {
                "url": "127.0.0.1:3333",
                "user": WALLET,
                "pass": "x",
                "coin": "monero",
                "enabled": True,
            },
            {
                "url": "eu.xmrvsbeast.com:4247",
                "user": DONOR,
                "pass": "x",
                "coin": "monero",
                "socks5": "127.0.0.1:9050",
                "enabled": False,
            },
        ]
        assert xvb == [p2pool[1] | {"enabled": True}, p2pool[0] | {"enabled": False}]

    def test_enabled_project_pool_shape(self, monkeypatch):
        _enable(monkeypatch)
        with patch.object(pools_module, "XVB_TOR_SOCKS5", "127.0.0.1:9050"):
            pools = build_pools(
                "PROJECT",
                DEST,
                donation_enabled=True,
                donation_percent=1.0,
                p2pool_url="127.0.0.1:3333",
                p2pool_user=WALLET,
                xvb_url="eu.xmrvsbeast.com:4247",
                xvb_user=DONOR,
            )
        assert len(pools) == 3
        assert sum(p["enabled"] for p in pools) == 1
        project = pools[0]
        assert project["enabled"] is True
        assert project["url"] == DEST["endpoint"]
        assert project["user"] == "pithead-project"
        assert "." not in project["user"] and "+" not in project["user"]
        assert project["pass"] == "x" and project["coin"] == "monero"
        assert project["socks5"] == "127.0.0.1:9050"
        assert WALLET not in json.dumps(project) and DONOR not in json.dumps(project)
        assert pools[1]["enabled"] is False and "socks5" not in pools[1]
        assert pools[2]["socks5"] == "127.0.0.1:9050"

    def test_project_tor_opt_out_drops_only_project_socks5(self, monkeypatch):
        _enable(monkeypatch, tor=False)
        with patch.object(pools_module, "XVB_TOR_ENABLED", True):
            pools = build_pools("PROJECT", DEST, donation_enabled=True, donation_percent=1.0)
        assert "socks5" not in pools[0]
        assert "socks5" in pools[2]


class TestSwitchMinersParity:
    async def test_switch_miners_two_pools_when_destination_empty(self, algo):
        algo.proxy_client.get_config.return_value = {"pools": [], "other": "keep"}
        with (
            patch(
                "mining_dashboard.service.xvb.algo_service.load_destination",
                return_value={"available": False},
            ),
            patch("mining_dashboard.service.xvb.algo_service.DONATION_ENABLED", False),
            patch("mining_dashboard.service.xvb.algo_service.XVB_TOR_ENABLED", False),
        ):
            await algo.switch_miners("P2POOL")
        pools = algo.proxy_client.update_config.call_args[0][0]["pools"]
        assert len(pools) == 2
        assert pools[0]["enabled"] is True and pools[1]["enabled"] is False
        assert all("socks5" not in p for p in pools)


class TestExecutor:
    async def test_split_cycle_executes_planner_segments(self, algo, monkeypatch):
        _enable(monkeypatch)
        saved = _fake_algo(algo)
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await _cycle(algo) is True
        assert [c.args[0] for c in sleeps.await_args_list] == [120.0, 60.0]
        algo._smart_sleep.assert_awaited_once_with(420.0, held_decision="SPLIT")
        modes = [
            (c.args[0], c.kwargs.get("state_label")) for c in algo.switch_miners.await_args_list
        ]
        assert modes == [
            ("XVB", "XVB (Split)"),
            ("P2POOL", "P2POOL (Split)"),
            ("PROJECT", "PROJECT"),
        ]
        assert saved[-1]["debt_seconds"] == 0.0
        assert saved[-1]["status"] == "idle"
        assert saved[-1]["slice_ends_at"] is None
        started = [r for r in saved if r.get("slice_ends_at") is not None]
        assert started and started[0]["slice_ends_at"] == 5060.0
        algo.state_manager.add_donation_history.assert_called_once()
        assert algo.state_manager.add_donation_history.call_args[0][1] == pytest.approx(0.1)

    async def test_xvb_off_cycle_is_p2pool_then_project(self, algo, monkeypatch):
        _enable(monkeypatch)
        _fake_algo(algo)
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await _cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert [c.args[0] for c in sleeps.await_args_list] == [60.0]
        algo._smart_sleep.assert_awaited_once_with(540.0, held_decision="P2POOL")
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL", "PROJECT"]

    async def test_trim_sets_reduced_record(self, algo, monkeypatch):
        _enable(monkeypatch)
        saved = _fake_algo(algo, debt_seconds=60.0)
        with patch.object(asyncio, "sleep", AsyncMock()):
            assert await _cycle(algo, xvb_ms=480_000) is True
        assert saved[-1]["status"] == "reduced"
        assert saved[-1]["reduced_percent"] == pytest.approx(5.0)
        assert saved[-1]["debt_seconds"] == pytest.approx(36.0)

    async def test_unavailable_destination_falls_back(self, algo, monkeypatch):
        _enable(monkeypatch)
        saved = _fake_algo(algo)
        with patch.object(
            executor_module,
            "load_destination",
            return_value={"available": False, "reason": "empty"},
        ):
            handled = await executor_module.run_donation_cycle(
                algo,
                current_hr=1.0,
                stable_hr=1.0,
                p2pool_stats={},
                p2p_stats={},
                xvb_stats={},
                shares=[],
                decision="P2POOL",
                xvb_ms=0,
                clock=lambda: 42.0,
            )
        assert handled is False
        assert saved[-1]["status"] == "fallback"
        assert saved[-1]["endpoint_down_since"] == 42.0
        algo.switch_miners.assert_not_awaited()

    async def test_disabled_feature_is_inert(self, algo, monkeypatch):
        monkeypatch.setattr(config_module, "DONATION_ENABLED", False)
        with patch.object(executor_module, "load_destination", return_value=DEST) as load:
            handled = await executor_module.run_donation_cycle(
                algo,
                current_hr=1.0,
                stable_hr=1.0,
                p2pool_stats={},
                p2p_stats={},
                xvb_stats={},
                shares=[],
                decision="P2POOL",
                xvb_ms=0,
                clock=lambda: 1.0,
            )
        assert handled is False
        load.assert_not_called()


class TestRunDonationBranch:
    async def test_run_delegates_to_donation_cycle(self, algo):
        algo.data_service.latest_data = {
            "total_live_h10": 10_000,
            "total_live_h15": 10_000,
            "pool": {},
            "shares": [],
        }
        algo.state_manager.get_xvb_stats.return_value = {"avg_24h": 0, "avg_1h": 0, "fail_count": 0}
        algo.get_decision = MagicMock(return_value=("P2POOL", 0))
        with (
            patch(
                "mining_dashboard.service.xvb.algo_service.run_donation_cycle",
                new=AsyncMock(side_effect=[True, RuntimeError("stop")]),
            ) as cycle,
            patch.object(asyncio, "sleep", AsyncMock(side_effect=[None, RuntimeError("stop")])),
        ):
            with pytest.raises(RuntimeError):
                await algo.run()
        assert cycle.await_count == 2
        assert cycle.call_args.kwargs["xvb_ms"] == 0
