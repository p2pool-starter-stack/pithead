import logging
from unittest.mock import AsyncMock, patch

from mining_dashboard.client.docker.docker_control import LockBusy
from mining_dashboard.service.health import monerod_redial as mr
from mining_dashboard.service.health.monerod_redial import MonerodRestartBudget
from mining_dashboard.service.health.p2pool_heal import P2POOL_START_ATTEMPTS, ZERO_PEERS_AFTER_SEC
from mining_dashboard.service.health.tor_heal import COOLDOWN_SEC, MAX_ATTEMPTS, TorEgressHealer
from tests.service.health.test_monerod_redial import _Rig
from tests.service.health.test_p2pool_heal import _healer as _p2pool_healer
from tests.service.health.test_p2pool_heal import _peerless_for
from tests.service.health.test_p2pool_heal import _stats as _p2pool_stats
from tests.service.health.test_tor_heal import _Clock, _FakeDocker
from tests.service.health.test_tor_heal_monerod_budget import _heal_to_the_restart

TOR = "mining_dashboard.service.health.tor_heal"
P2POOL = "mining_dashboard.service.health.p2pool_heal"


class _BusyDocker(_FakeDocker):
    def __init__(self, busy=1, only=None):
        super().__init__()
        self.busy = busy
        self.only = only
        self.start_waits = []

    async def stop(self, container, **kwargs):
        if self.busy and (self.only is None or container == self.only):
            self.busy -= 1
            self.calls.append(("busy", container))
            if kwargs.get("defer_if_busy"):
                raise LockBusy(container, "stop")
            return False
        return await super().stop(container, **kwargs)

    async def start(self, container, **kwargs):
        self.start_waits.append(kwargs.get("queue_if_busy", False))
        return await super().start(container, **kwargs)


async def test_tor_restart_deferred_by_the_lock_keeps_its_attempt_and_retries(caplog):
    docker = _BusyDocker()
    clock = _Clock()
    h = TorEgressHealer(
        docker,
        enabled=True,
        probe=lambda: (False, "test probe"),
        clock=clock,
        restart_monerod=False,
    )
    with (
        patch(f"{TOR}.asyncio.sleep", AsyncMock()),
        patch(
            f"{TOR}.get_container_health",
            AsyncMock(return_value={"tor": {"started_at": 100.0}}),
        ),
        patch(f"{TOR}.control_service.submit", return_value="i"),
        patch(f"{TOR}.control_service.result", return_value={"status": "applied"}),
    ):
        await h.check()
        for _ in range(MAX_ATTEMPTS):
            clock.t += COOLDOWN_SEC
            await h.check()
        before = (h._last_attempt, list(h._disruptive))
        clock.t += COOLDOWN_SEC
        with caplog.at_level(logging.WARNING, logger="TorHeal"):
            await h.check()
        assert docker.calls == [("busy", "tor")]
        assert h._attempts == MAX_ATTEMPTS - 1
        assert (h._last_attempt, h._disruptive) == before
        assert h._own_restart is False
        assert "Restarting Tor" not in caplog.text
        clock.t += COOLDOWN_SEC
        await h.check()
    assert docker.calls == [("busy", "tor"), ("stop", "tor"), ("start", "tor")]
    assert docker.start_waits == [True]
    assert h._attempts == MAX_ATTEMPTS
    assert h._recovery_step == "Tor restart"


async def test_p2pool_restart_deferred_by_the_lock_spends_nothing_and_retries(caplog):
    docker = _BusyDocker()
    audit = AsyncMock()
    healer, clock = _p2pool_healer(docker, audit)
    with (
        patch(
            f"{P2POOL}.get_container_health", AsyncMock(return_value={"p2pool": {"running": True}})
        ),
        patch(f"{P2POOL}.asyncio.sleep", AsyncMock()),
    ):
        with caplog.at_level(logging.WARNING, logger="P2PoolHeal"):
            await _peerless_for(healer, clock, ZERO_PEERS_AFTER_SEC)
            assert docker.calls == [("busy", "p2pool")]
            assert len(healer._restarts) == 0
            audit.assert_not_awaited()
            assert "has had no peers" not in caplog.text
            clock.t += 60
            await _peerless_for(healer, clock, 0)
            assert "has had no peers" in caplog.text
    assert docker.calls == [("busy", "p2pool"), ("stop", "p2pool"), ("start", "p2pool")]
    assert len(healer._restarts) == 1
    audit.assert_awaited_once_with("restart", "applied", "p2pool")
    assert docker.start_waits == [True]


async def test_p2pool_late_start_queues_its_start_if_busy():
    class _Unconfirmed(_BusyDocker):
        async def start(self, container, **kwargs):
            await super().start(container, **kwargs)
            return len(self.start_waits) > P2POOL_START_ATTEMPTS

    docker = _Unconfirmed(busy=0)
    healer, clock = _p2pool_healer(docker)
    health = AsyncMock(return_value={"p2pool": {"running": True}})
    with (
        patch(f"{P2POOL}.get_container_health", health),
        patch(f"{P2POOL}.asyncio.sleep", AsyncMock()),
    ):
        await _peerless_for(healer, clock, ZERO_PEERS_AFTER_SEC)
        assert docker.start_waits == [True] * P2POOL_START_ATTEMPTS
        health.return_value = {"p2pool": {"running": False}}
        await healer.check(_p2pool_stats())
    assert docker.start_waits == [True] * (P2POOL_START_ATTEMPTS + 1)
    assert healer._late_starts == 0


async def test_monerod_redial_deferred_by_the_lock_spends_no_budget(monkeypatch):
    budget = MonerodRestartBudget()
    rig = _Rig(monkeypatch, budget=budget)
    rig.docker = _BusyDocker()
    rig.redial._docker = rig.docker
    await rig.step(peers_out=8)
    rig.tor["started_at"] = 900.0
    await rig.run(mr.REDIAL_SETTLE_SEC + mr.CHECK_INTERVAL_SEC, peers_out=0)
    assert rig.docker.calls == [("busy", "monerod")]
    assert budget.count() == 0
    assert rig.audits == []
    await rig.step(peers_out=0)
    assert rig.docker.calls == [("busy", "monerod"), ("stop", "monerod"), ("start", "monerod")]
    assert budget.count() == 1
    assert rig.audits == [("tor-start", "applied")]
    assert rig.docker.start_waits == [True]


async def test_monerod_cycle_after_tor_restart_deferred_by_the_lock_spends_no_budget(caplog):
    clock = _Clock()
    docker = _BusyDocker(only="monerod")
    budget = MonerodRestartBudget()
    with caplog.at_level(logging.WARNING, logger="MonerodRedial"):
        await _heal_to_the_restart(budget, docker, clock)
    assert docker.calls[-3:] == [("stop", "tor"), ("start", "tor"), ("busy", "monerod")]
    assert budget.count() == 0
    assert "re-dial alongside tor is deferred" in caplog.text


async def test_monerod_cycle_after_tor_restart_queues_its_start_if_busy():
    clock = _Clock()
    docker = _BusyDocker(busy=0)
    budget = MonerodRestartBudget()
    await _heal_to_the_restart(budget, docker, clock)
    assert docker.calls[-2:] == [("stop", "monerod"), ("start", "monerod")]
    assert docker.start_waits == [True, True]
