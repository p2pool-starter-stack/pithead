import asyncio
from unittest.mock import patch

import pytest

import mining_dashboard.collector.containers as containers
from tests.collector.test_containers import _AsyncCM, _FakeResp, _inspect, _session


def _tor_sweep(health):
    return [_FakeResp(200, _inspect(health=health))] + [_FakeResp(404)] * (
        len(containers.MONITORED_CONTAINERS) - 1
    )


class _ScriptedFetch:
    def __init__(self):
        self.calls = 0
        self.gates = []

    async def __call__(self):
        self.calls += 1
        gate = asyncio.get_running_loop().create_future()
        self.gates.append(gate)
        return await gate


class TestCachedHealth:
    async def test_repeat_call_within_ttl_reuses_one_sweep(self):
        session = _session(_tor_sweep("healthy"))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            first = await containers.get_cached_container_health()
            second = await containers.get_cached_container_health()
        assert first == second == {"tor": first["tor"]}
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_call_after_ttl_refetches(self):
        now = [1000.0]
        session = _session(_tor_sweep("healthy") + _tor_sweep("unhealthy"))
        with (
            patch.object(containers, "_monotonic", lambda: now[0]),
            patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)),
        ):
            assert (await containers.get_cached_container_health())["tor"]["health"] == "healthy"
            now[0] += containers.HEALTH_CACHE_TTL_SEC
            assert (await containers.get_cached_container_health())["tor"]["health"] == "unhealthy"
        assert session.get.call_count == 2 * len(containers.MONITORED_CONTAINERS)

    async def test_empty_sweep_is_not_cached(self):
        session = _session([_FakeResp(404)] * (2 * len(containers.MONITORED_CONTAINERS)))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await containers.get_cached_container_health() == {}
            assert await containers.get_cached_container_health() == {}
        assert session.get.call_count == 2 * len(containers.MONITORED_CONTAINERS)

    async def test_concurrent_calls_share_one_sweep(self):
        session = _session(_tor_sweep("healthy"))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            first, second = await asyncio.gather(
                containers.get_cached_container_health(),
                containers.get_cached_container_health(),
            )
        assert first == second
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_a_caller_mutating_its_result_leaves_the_cache_intact(self):
        session = _session(_tor_sweep("healthy"))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            for _ in ("miss", "hit"):
                state = (await containers.get_cached_container_health())["tor"]
                assert state["health"] == "healthy"
                state["health"] = "unhealthy"
            assert (await containers.get_cached_container_health())["tor"]["health"] == "healthy"
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_failed_sweep_propagates_and_next_call_refetches(self):
        calls = []

        async def boom():
            calls.append(1)
            raise RuntimeError("proxy down")

        async def ok():
            calls.append(2)
            return {"tor": {"health": "healthy"}}

        with patch.object(containers, "_fetch_container_health", boom):
            with pytest.raises(RuntimeError):
                await containers.get_cached_container_health()
        assert containers._health_inflight is None
        with patch.object(containers, "_fetch_container_health", ok):
            assert await containers.get_cached_container_health() == {"tor": {"health": "healthy"}}
        assert calls == [1, 2]

    async def test_a_cancelled_waiter_keeps_the_shared_sweep_and_its_result(self):
        fetch = _ScriptedFetch()
        with patch.object(containers, "_fetch_container_health", fetch):
            first = asyncio.ensure_future(containers.get_cached_container_health())
            second = asyncio.ensure_future(containers.get_cached_container_health())
            await asyncio.sleep(0)
            first.cancel()
            await asyncio.sleep(0)
            third = asyncio.ensure_future(containers.get_cached_container_health())
            await asyncio.sleep(0)
            assert fetch.calls == 1
            fetch.gates[0].set_result({"tor": {"running": True}})
            assert await second == {"tor": {"running": True}}
            assert await third == {"tor": {"running": True}}
        assert first.cancelled()
        assert containers._health_inflight is None
        assert containers._health_cache["states"] == {"tor": {"running": True}}


class TestFreshHealth:
    async def test_every_call_sweeps_even_with_a_warm_cache(self):
        session = _session(_tor_sweep("healthy") + _tor_sweep("unhealthy"))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert (await containers.get_cached_container_health())["tor"]["health"] == "healthy"
            assert (await containers.get_container_health())["tor"]["health"] == "unhealthy"
            assert (await containers.get_cached_container_health())["tor"]["health"] == "unhealthy"
        assert session.get.call_count == 2 * len(containers.MONITORED_CONTAINERS)

    async def test_a_caller_mutating_a_fresh_result_leaves_the_cache_intact(self):
        session = _session(_tor_sweep("healthy"))
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            (await containers.get_container_health())["tor"]["health"] = "unhealthy"
            assert (await containers.get_cached_container_health())["tor"]["health"] == "healthy"
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_an_older_sweep_finishing_late_never_replaces_a_newer_result(self):
        fetch = _ScriptedFetch()
        with patch.object(containers, "_fetch_container_health", fetch):
            older = asyncio.ensure_future(containers.get_cached_container_health())
            await asyncio.sleep(0)
            newer = asyncio.ensure_future(containers.get_container_health())
            await asyncio.sleep(0)
            fetch.gates[1].set_result({"p2pool": {"running": False}})
            assert await newer == {"p2pool": {"running": False}}
            fetch.gates[0].set_result({"p2pool": {"running": True}})
            assert await older == {"p2pool": {"running": True}}
            assert await containers.get_cached_container_health() == {"p2pool": {"running": False}}
        assert fetch.calls == 2
