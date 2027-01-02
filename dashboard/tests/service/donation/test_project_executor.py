import asyncio
import json
import logging
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from mining_dashboard.config import config as config_module
from mining_dashboard.service.donation import executor as executor_module
from tests.service.donation.project_fakes import (
    DEST,
    clock_sleep,
    dwell_algo,
    enable_donation,
    fake_algo,
    run_cycle,
)


class TestExecutor:
    async def test_split_cycle_executes_planner_segments(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo)
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await run_cycle(algo) is True
        assert [c.args[0] for c in sleeps.await_args_list] == [120.0, 30, 30]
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
        enable_donation(monkeypatch)
        fake_algo(algo)
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert [c.args[0] for c in sleeps.await_args_list] == [30, 30]
        algo._smart_sleep.assert_awaited_once_with(540.0, held_decision="P2POOL")
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL", "PROJECT"]

    async def test_trim_sets_reduced_record(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=60.0)
        with patch.object(asyncio, "sleep", AsyncMock()):
            assert await run_cycle(algo, xvb_ms=480_000) is True
        assert saved[-1]["status"] == "reduced"
        assert saved[-1]["reduced_percent"] == pytest.approx(1.0 * 30 / 66)
        assert saved[-1]["debt_seconds"] == pytest.approx(36.0)

    async def test_unavailable_destination_falls_back(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo)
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


class TestDwellAndSwitchOutcomes:
    async def test_early_dwell_credits_elapsed_time_and_skips_the_slice(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = dwell_algo(algo, debt_seconds=120.0)
        now = [5000.0]
        with (
            patch.object(asyncio, "sleep", clock_sleep(now)),
            patch.object(executor_module, "load_destination", return_value=DEST),
        ):
            handled = await executor_module.run_donation_cycle(
                algo,
                current_hr=10_000.0,
                stable_hr=10_000.0,
                p2pool_stats={},
                p2p_stats={},
                xvb_stats={},
                shares=[],
                decision="P2POOL",
                xvb_ms=0,
                clock=lambda: now[0],
            )
        assert handled is True
        assert now[0] == 5030.0
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL"]
        assert saved[-1]["debt_seconds"] == pytest.approx(120.3)
        assert saved[-1]["status"] == "idle"
        assert all(r["status"] != "donating" for r in saved)
        assert algo.state_manager.add_donation_history.call_args[0][1:] == (0.0, "P2POOL", True)

    async def test_a_hundred_early_dwells_accrue_debt_from_wall_time_only(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        dwell_algo(algo, debt_seconds=0.0)
        state = {"raw": None}
        algo.state_manager.get_kv.side_effect = lambda key: state["raw"]
        algo.state_manager.set_kv.side_effect = lambda key, value: state.update(raw=value)
        now = [5000.0]
        with (
            patch.object(asyncio, "sleep", clock_sleep(now)),
            patch.object(executor_module, "load_destination", return_value=DEST),
        ):
            for _ in range(100):
                assert (
                    await executor_module.run_donation_cycle(
                        algo,
                        current_hr=10_000.0,
                        stable_hr=10_000.0,
                        p2pool_stats={},
                        p2p_stats={},
                        xvb_stats={},
                        shares=[],
                        decision="P2POOL",
                        xvb_ms=0,
                        clock=lambda: now[0],
                    )
                    is True
                )
        assert {c.args[0] for c in algo.switch_miners.await_args_list} == {"P2POOL"}
        assert now[0] == 5000.0 + 100 * 30
        assert json.loads(state["raw"])["debt_seconds"] == pytest.approx(0.01 * 3000)

    async def test_trim_beyond_the_configured_range_is_recorded_as_effective_percent(
        self, algo, monkeypatch
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=180.0)
        with patch.object(asyncio, "sleep", AsyncMock()):
            assert await run_cycle(algo, xvb_ms=420_000) is True
        assert saved[-1]["status"] == "reduced"
        assert saved[-1]["debt_seconds"] == pytest.approx(96.0)
        assert saved[-1]["reduced_percent"] == pytest.approx(90 / 186)
        assert algo.state_manager.add_donation_history.call_args[0][1] == pytest.approx(0.15)

    async def test_workers_rejected_during_the_dwell_switches_nothing_and_keeps_debt(
        self, algo, monkeypatch
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=120.0)

        async def reject_during_dwell(*args, **kwargs):
            algo.data_service.workers_rejected = True
            return True

        algo._smart_sleep = AsyncMock(side_effect=reject_during_dwell)
        assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL"]
        assert saved == []
        algo.state_manager.add_donation_history.assert_not_called()

    async def test_failed_project_switch_keeps_debt_and_records_the_failure(
        self, algo, monkeypatch, caplog
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=120.0)
        algo.switch_miners = AsyncMock(side_effect=lambda mode, state_label=None: mode != "PROJECT")
        sleeps = AsyncMock()
        with (
            caplog.at_level(logging.INFO, logger="AlgoService"),
            patch.object(asyncio, "sleep", sleeps),
        ):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert saved == []
        assert algo.state_manager.add_donation_history.call_args[0][1:] == (0.0, "PROJECT", False)
        assert [c.args[0] for c in sleeps.await_args_list] == [30]
        assert any(
            r.levelno == logging.WARNING
            and r.getMessage().startswith("donation: switch to the project pool failed")
            for r in caplog.records
        )

    async def test_every_cycle_decision_is_logged_with_the_donation_prefix(
        self, algo, monkeypatch, caplog
    ):
        enable_donation(monkeypatch)
        fake_algo(algo, debt_seconds=54.0)
        with (
            caplog.at_level(logging.INFO, logger="AlgoService"),
            patch.object(asyncio, "sleep", AsyncMock()),
        ):
            assert await run_cycle(algo, decision="SPLIT", xvb_ms=120_000) is True
        messages = [r.getMessage() for r in caplog.records]
        for prefix in ("donation: cycle", "donation: slice start", "donation: slice end"):
            assert any(m.startswith(prefix) for m in messages), prefix

    async def test_unavailable_destination_runs_the_decision_that_was_made(
        self, algo, monkeypatch, caplog
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo)
        with caplog.at_level(logging.INFO, logger="AlgoService"):
            handled = await run_cycle(
                algo,
                destination={"available": False, "reason": "empty"},
                decision="SPLIT",
                xvb_ms=120_000,
            )
        assert handled is False
        assert saved[-1]["status"] == "fallback"
        assert algo.state_manager.add_donation_history.call_args[0][1:] == (0.0, "SPLIT", False)
        algo.switch_miners.assert_not_awaited()
        assert any(
            r.getMessage().startswith("donation: endpoint unavailable (empty)")
            for r in caplog.records
        )

    async def test_onion_endpoint_without_tor_falls_back_without_switching(
        self, algo, monkeypatch, caplog
    ):
        enable_donation(monkeypatch, tor=False)
        saved = fake_algo(algo)
        with caplog.at_level(logging.INFO, logger="AlgoService"):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is False
        assert saved[-1]["status"] == "fallback"
        algo.switch_miners.assert_not_awaited()
        assert any(
            r.getMessage().startswith("donation: onion endpoint unreachable")
            for r in caplog.records
        )

    async def test_planner_refusal_falls_back_and_logs_the_reason(self, algo, monkeypatch, caplog):
        enable_donation(monkeypatch)
        saved = fake_algo(algo)
        with caplog.at_level(logging.INFO, logger="AlgoService"):
            assert await run_cycle(algo, decision="XVB", xvb_ms=10_000) is False
        assert saved[-1]["status"] == "fallback"
        algo.switch_miners.assert_not_awaited()
        assert any(
            r.getMessage().startswith("donation: planner refused cycle") for r in caplog.records
        )

    async def test_completed_dwell_runs_the_project_slice(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = dwell_algo(algo, debt_seconds=120.0)
        algo._dwell_should_end = MagicMock(return_value=False)
        now = [5000.0]
        with patch.object(asyncio, "sleep", clock_sleep(now)):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0, clock=lambda: now[0]) is True
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL", "PROJECT"]
        assert now[0] == 5600.0
        assert saved[-1]["debt_seconds"] == pytest.approx(0.0)
        assert saved[-1]["status"] == "idle"
        history = algo.state_manager.add_donation_history.call_args[0]
        assert history[1] == pytest.approx(0.21)
        assert history[2:] == ("PROJECT", True)

    async def test_rejection_after_a_dwell_without_a_slice_keeps_debt(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=0.0)

        async def reject_during_dwell(*args, **kwargs):
            algo.data_service.workers_rejected = True
            return True

        algo._smart_sleep = AsyncMock(side_effect=reject_during_dwell)
        assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        algo.switch_miners.assert_awaited_once()
        assert saved == []
        algo.state_manager.add_donation_history.assert_not_called()

    async def test_early_dwell_debt_is_capped_at_three_cycles(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = dwell_algo(algo, debt_seconds=1799.9)
        now = [5000.0]
        with patch.object(asyncio, "sleep", clock_sleep(now)):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0, clock=lambda: now[0]) is True
        assert saved[-1]["debt_seconds"] == pytest.approx(1800.0)

    async def test_early_dwell_after_an_xvb_slice_credits_the_xvb_time(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = dwell_algo(algo, debt_seconds=0.0)
        now = [5000.0]
        with patch.object(asyncio, "sleep", clock_sleep(now)):
            handled = await run_cycle(algo, decision="SPLIT", xvb_ms=120_000, clock=lambda: now[0])
        assert handled is True
        assert now[0] == 5150.0
        assert saved[-1]["debt_seconds"] == pytest.approx(1.5)

    async def test_rejection_during_the_project_slice_credits_only_the_time_delivered(
        self, algo, monkeypatch
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=120.0)
        sleeps = []

        async def reject_after_first_tick(seconds, *args, **kwargs):
            sleeps.append(seconds)
            algo.data_service.workers_rejected = True

        with patch.object(asyncio, "sleep", reject_after_first_tick):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert sleeps == [30]
        assert saved[-1]["debt_seconds"] == pytest.approx(96.0)
        assert saved[-1]["status"] == "reduced"
        assert saved[-1]["reduced_percent"] == pytest.approx(30 / 126)
        history = algo.state_manager.add_donation_history.call_args[0]
        assert history[1] == pytest.approx(0.05)
        assert history[2:] == ("PROJECT", True)

    async def test_failed_p2pool_switch_abandons_without_dwelling(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=120.0)
        algo.switch_miners = AsyncMock(side_effect=lambda mode, state_label=None: mode != "P2POOL")
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL"]
        algo._smart_sleep.assert_not_awaited()
        assert [c.args[0] for c in sleeps.await_args_list] == [30]
        assert saved == []
        assert algo.state_manager.add_donation_history.call_args[0][1:] == (0.0, "P2POOL", False)

    async def test_failed_xvb_switch_abandons_the_cycle_before_the_xvb_slice(
        self, algo, monkeypatch
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo)
        algo.switch_miners = AsyncMock(side_effect=lambda mode, state_label=None: mode != "XVB")
        sleeps = AsyncMock()
        with patch.object(asyncio, "sleep", sleeps):
            assert await run_cycle(algo, decision="SPLIT", xvb_ms=120_000) is True
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["XVB"]
        assert [c.args[0] for c in sleeps.await_args_list] == [30]
        assert saved == []
        assert algo.state_manager.add_donation_history.call_args[0][1:] == (0.0, "XVB", False)

    async def test_rejection_during_the_project_switch_keeps_debt_and_status_idle(
        self, algo, monkeypatch
    ):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=120.0)

        def reject_on_project_switch(mode, state_label=None):
            algo.data_service.workers_rejected = mode == "PROJECT"
            return True

        algo.switch_miners = AsyncMock(side_effect=reject_on_project_switch)
        with patch.object(asyncio, "sleep", AsyncMock()) as sleeps:
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert [c.args[0] for c in algo.switch_miners.await_args_list] == ["P2POOL", "PROJECT"]
        sleeps.assert_not_awaited()
        assert saved[-1]["status"] == "idle"
        assert saved[-1]["slice_ends_at"] is None
        assert saved[-1]["debt_seconds"] == pytest.approx(120.0)
        algo.state_manager.add_donation_history.assert_not_called()

    async def test_completed_cycle_debt_is_capped_at_three_cycles(self, algo, monkeypatch):
        enable_donation(monkeypatch)
        saved = fake_algo(algo, debt_seconds=2000.0, max_fraction=0.1)
        with patch.object(asyncio, "sleep", AsyncMock()):
            assert await run_cycle(algo, decision="P2POOL", xvb_ms=0) is True
        assert saved[-1]["debt_seconds"] == pytest.approx(1800.0)
