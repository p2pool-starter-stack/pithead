import asyncio
import json
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from mining_dashboard.service.donation import pools as pools_module
from mining_dashboard.service.donation.pools import build_pools
from tests.service.donation.project_fakes import DEST, DONOR, WALLET, enable_donation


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
        enable_donation(monkeypatch)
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
        enable_donation(monkeypatch, tor=False)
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

    @pytest.mark.parametrize(
        ("decision", "duration", "expected"),
        [("XVB", 600_000, 600_000), ("SPLIT", 120_000, 120_000)],
    )
    async def test_run_passes_the_decided_xvb_slice(self, algo, decision, duration, expected):
        algo.data_service.latest_data = {
            "total_live_h10": 10_000,
            "total_live_h15": 10_000,
            "pool": {},
            "shares": [],
        }
        algo.state_manager.get_xvb_stats.return_value = {"avg_24h": 0, "avg_1h": 0, "fail_count": 0}
        algo.get_decision = MagicMock(return_value=(decision, duration))
        with (
            patch(
                "mining_dashboard.service.xvb.algo_service.run_donation_cycle",
                new=AsyncMock(side_effect=[True, RuntimeError("stop")]),
            ) as cycle,
            patch.object(asyncio, "sleep", AsyncMock(side_effect=[None, RuntimeError("stop")])),
        ):
            with pytest.raises(RuntimeError):
                await algo.run()
        assert cycle.call_args.kwargs["xvb_ms"] == expected


class TestProjectPoolShape:
    def test_clearnet_project_pool_pins_the_tls_fingerprint(self, monkeypatch):
        enable_donation(monkeypatch)
        clearnet = {
            **DEST,
            "kind": "clearnet",
            "endpoint": "pool.example:4247",
            "tls_fingerprint": "AB" * 32,
        }
        project = build_pools(
            "PROJECT",
            clearnet,
            donation_enabled=True,
            donation_percent=1.0,
            xvb_tor_enabled=False,
        )[0]
        assert project["tls"] is True
        assert project["tls-fingerprint"] == "ab" * 32
        assert project["url"] == "pool.example:4247"

    def test_onion_project_pool_carries_no_tls_fields(self, monkeypatch):
        enable_donation(monkeypatch)
        project = build_pools(
            "PROJECT",
            DEST,
            donation_enabled=True,
            donation_percent=1.0,
            xvb_tor_enabled=False,
        )[0]
        assert "tls" not in project and "tls-fingerprint" not in project

    @pytest.mark.parametrize(
        ("mode", "expected_url"),
        [("P2POOL", "127.0.0.1:3333"), ("XVB", "eu.xmrvsbeast.com:4247")],
    )
    def test_project_pool_is_listed_disabled_in_p2pool_and_xvb_modes(
        self, monkeypatch, mode, expected_url
    ):
        enable_donation(monkeypatch, tor=False)
        pools = build_pools(
            mode,
            DEST,
            donation_enabled=True,
            donation_percent=1.0,
            xvb_tor_enabled=False,
            p2pool_url="127.0.0.1:3333",
            p2pool_user=WALLET,
            xvb_url="eu.xmrvsbeast.com:4247",
            xvb_user=DONOR,
        )
        assert len(pools) == 3
        assert sum(p["enabled"] for p in pools) == 1
        assert pools[0]["enabled"] is True and pools[0]["url"] == expected_url
        assert pools[2]["enabled"] is False and pools[2]["url"] == DEST["endpoint"]

    def test_project_mode_without_a_destination_is_the_p2pool_payload(self):
        pools = build_pools(
            "PROJECT",
            {"available": False},
            donation_enabled=True,
            donation_percent=1.0,
            xvb_tor_enabled=False,
            p2pool_url="127.0.0.1:3333",
            p2pool_user=WALLET,
            xvb_url="eu.xmrvsbeast.com:4247",
            xvb_user=DONOR,
        )
        assert [p["url"] for p in pools] == ["127.0.0.1:3333", "eu.xmrvsbeast.com:4247"]
        assert [p["enabled"] for p in pools] == [True, False]


class TestSwitchMinersResult:
    async def test_missing_proxy_config_reports_failure(self, algo):
        algo.proxy_client.get_config.return_value = None
        with patch(
            "mining_dashboard.service.xvb.algo_service.load_destination",
            return_value={"available": False},
        ):
            assert await algo.switch_miners("PROJECT") is False
        algo.proxy_client.update_config.assert_not_called()

    async def test_rejected_write_reports_failure(self, algo):
        algo.proxy_client.get_config.return_value = {"pools": []}
        algo.proxy_client.update_config.side_effect = RuntimeError("proxy down")
        with patch(
            "mining_dashboard.service.xvb.algo_service.load_destination",
            return_value={"available": False},
        ):
            assert await algo.switch_miners("PROJECT") is False

    async def test_written_config_reports_success(self, algo):
        algo.proxy_client.get_config.return_value = {"pools": []}
        with patch(
            "mining_dashboard.service.xvb.algo_service.load_destination",
            return_value={"available": False},
        ):
            assert await algo.switch_miners("P2POOL") is True
        algo.proxy_client.update_config.assert_called_once()
