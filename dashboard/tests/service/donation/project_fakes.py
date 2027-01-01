import json
from unittest.mock import AsyncMock, MagicMock, patch

from mining_dashboard.config import config as config_module
from mining_dashboard.service.donation import executor as executor_module
from mining_dashboard.service.donation import pools as pools_module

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


def enable_donation(monkeypatch, percent=1.0, tor=True):
    monkeypatch.setattr(config_module, "DONATION_ENABLED", True)
    monkeypatch.setattr(config_module, "DONATION_PERCENT", percent)
    monkeypatch.setattr(config_module, "DONATION_TOR_ENABLED", tor)
    monkeypatch.setattr(pools_module, "DONATION_TOR_ENABLED", tor)


def fake_algo(algo, *, debt_seconds=54.0, max_fraction=0.85, real_dwell=False):
    algo.switch_miners = AsyncMock(return_value=True)
    if not real_dwell:
        algo._smart_sleep = AsyncMock(return_value=True)
    algo._max_donation_fraction = MagicMock(return_value=max_fraction)
    saved = []
    algo.state_manager.get_kv.return_value = (
        json.dumps({"debt_seconds": debt_seconds}) if debt_seconds else None
    )
    algo.state_manager.set_kv.side_effect = lambda key, value: saved.append(json.loads(value))
    algo.state_manager.add_donation_history.reset_mock()
    return saved


async def run_cycle(
    algo, decision="SPLIT", xvb_ms=120_000, clock_value=5000.0, destination=DEST, clock=None
):
    with patch.object(executor_module, "load_destination", return_value=destination):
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
            clock=clock or (lambda: clock_value),
        )


def clock_sleep(now):
    async def sleep(seconds, *args, **kwargs):
        now[0] += seconds

    return sleep


def dwell_algo(algo, *, debt_seconds):
    saved = fake_algo(algo, debt_seconds=debt_seconds, real_dwell=True)
    algo._dwell_should_end = MagicMock(return_value=True)
    algo.data_service.latest_data = {
        "total_live_h15": 10_000,
        "total_live_h10": 10_000,
        "pool": {},
        "shares": [],
    }
    algo.state_manager.get_xvb_stats.return_value = {}
    return saved
