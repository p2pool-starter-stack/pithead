from unittest.mock import AsyncMock, patch

import pytest

import mining_dashboard.collector.containers as containers
from mining_dashboard.service.health.p2pool_heal import ZERO_PEERS_AFTER_SEC, P2PoolPeerHealer
from tests.service.health.test_p2pool_heal import _stats
from tests.service.health.test_tor_heal import _Clock, _FakeDocker, _healer

TOR_HEAL = "mining_dashboard.service.health.tor_heal"


class _Engine:
    def __init__(self, **running):
        self.running = running
        self.calls = 0

    async def __call__(self):
        self.calls += 1
        return {name: {"running": up} for name, up in self.running.items()}


@pytest.fixture(autouse=True)
def _clear_health_cache():
    containers.reset_container_health_cache()
    yield
    containers.reset_container_health_cache()


def _real_collector(engine):
    return patch.object(containers, "_fetch_container_health", engine)


async def test_p2pool_healer_never_restarts_a_container_the_gate_stopped_after_the_guard_read():
    engine = _Engine(p2pool=True)
    docker = _FakeDocker()
    clock = _Clock()
    healer = P2PoolPeerHealer(docker, clock=clock)
    with _real_collector(engine):
        end = clock.t + ZERO_PEERS_AFTER_SEC
        while clock.t < end:
            await healer.check(_stats())
            clock.t += 60
        assert (await containers.get_cached_container_health())["p2pool"]["running"]
        engine.running["p2pool"] = False
        await healer.check(_stats())
    assert docker.calls == []


async def test_tor_heal_reads_a_fresh_monerod_state_before_cycling_it():
    engine = _Engine(tor=True, monerod=True)
    healer = _healer()
    with _real_collector(engine):
        assert (await containers.get_cached_container_health())["monerod"]["running"]
        engine.running["monerod"] = False
        assert await healer._monerod_running() is False


async def test_tor_settle_waits_on_fresh_reads_past_a_stale_stopped_snapshot():
    engine = _Engine(tor=False)
    healer = _healer()
    sleep = AsyncMock()
    with (
        _real_collector(engine),
        patch(f"{TOR_HEAL}.asyncio.sleep", sleep),
    ):
        await containers.get_cached_container_health()
        engine.running["tor"] = True

        async def stop_settles(_):
            engine.running["tor"] = False

        sleep.side_effect = stop_settles
        await healer._wait_tor_down()
    assert sleep.await_count == 1
    assert engine.calls == 3


async def test_tor_settle_returns_at_once_past_a_stale_running_snapshot():
    engine = _Engine(tor=True)
    healer = _healer()
    sleep = AsyncMock()
    with (
        _real_collector(engine),
        patch(f"{TOR_HEAL}.asyncio.sleep", sleep),
    ):
        await containers.get_cached_container_health()
        engine.running["tor"] = False
        await healer._wait_tor_down()
    sleep.assert_not_awaited()
