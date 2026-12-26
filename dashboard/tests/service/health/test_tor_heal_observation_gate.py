from unittest.mock import AsyncMock, patch

from mining_dashboard.config import config
from mining_dashboard.service.health import tor_heal
from mining_dashboard.service.health.tor_heal import PROBE_INTERVAL_SEC
from mining_dashboard.service.health.tor_heal_history import OBSERVE_INTERVAL_SEC
from tests.service.health.test_tor_heal_stale_consensus import (
    Host,
    control_channel,  # noqa: F401
    cycle,
    make,
)


async def test_an_outside_tor_restart_during_an_outage_keeps_the_stale_trigger(monkeypatch):
    host = Host(stale=True)
    tor = {"started_at": 100.0, "running": True}
    monkeypatch.setattr(tor_heal, "get_container_health", AsyncMock(return_value={"tor": tor}))
    healer, now, patches = make(host)
    healer._probe = lambda: (False, "probe failed")
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2)
        assert healer._attempts == 1
        assert host.requests[-1]["outage"] != ""
        assert host.submits == ["tor-newnym"]
        tor["started_at"] = 200.0
        healer._probe = lambda: (True, "probe answered")
        await cycle(healer, now, 2 * OBSERVE_INTERVAL_SEC // PROBE_INTERVAL_SEC)
    assert healer._history_outage is None
    assert host.submits == ["tor-newnym", "tor-recover"]


async def test_a_refresh_that_was_never_submitted_keeps_the_stale_trigger():
    host = Host(stale=True)
    healer, now, patches = make(host)
    healer._probe = lambda: (False, "probe failed")
    with patches[1], patches[2]:
        with patch("mining_dashboard.service.control_service.submit", side_effect=OSError):
            await cycle(healer, now, 2)
        assert healer._attempts == 0
        assert host.requests[-1]["outage"] != ""
        healer._probe = lambda: (True, "probe answered")
        with patches[0]:
            await cycle(healer, now, 2 * OBSERVE_INTERVAL_SEC // PROBE_INTERVAL_SEC)
    assert host.submits == ["tor-recover"]


async def test_no_cache_reading_is_requested_while_the_control_channel_is_off(monkeypatch):
    monkeypatch.setattr(config, "DASHBOARD_CONTROL_ENABLED", False)
    host = Host(stale=True)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 24 * 3600 // PROBE_INTERVAL_SEC)
    assert host.requests == []
    assert host.submits == []
