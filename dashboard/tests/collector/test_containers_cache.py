import asyncio
from unittest.mock import patch

import mining_dashboard.collector.containers as containers
from tests.collector.test_containers import _AsyncCM, _FakeResp, _inspect, _session


class TestHealthCache:
    async def test_repeat_call_within_ttl_reuses_one_sweep(self):
        responses = [_FakeResp(200, _inspect(health="healthy"))] + [_FakeResp(404)] * (
            len(containers.MONITORED_CONTAINERS) - 1
        )
        session = _session(responses)
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            first = await containers.get_container_health()
            second = await containers.get_container_health()
        assert first == second == {"tor": first["tor"]}
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_call_after_ttl_refetches(self):
        now = [1000.0]
        responses = [_FakeResp(200, _inspect(health="healthy"))] + [_FakeResp(404)] * (
            len(containers.MONITORED_CONTAINERS) - 1
        )
        responses += [_FakeResp(200, _inspect(health="unhealthy"))] + [_FakeResp(404)] * (
            len(containers.MONITORED_CONTAINERS) - 1
        )
        session = _session(responses)
        with (
            patch.object(containers, "_monotonic", lambda: now[0]),
            patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)),
        ):
            assert (await containers.get_container_health())["tor"]["health"] == "healthy"
            now[0] += containers.HEALTH_CACHE_TTL_SEC
            assert (await containers.get_container_health())["tor"]["health"] == "unhealthy"
        assert session.get.call_count == 2 * len(containers.MONITORED_CONTAINERS)

    async def test_empty_sweep_is_not_cached(self):
        responses = [_FakeResp(404)] * (2 * len(containers.MONITORED_CONTAINERS))
        session = _session(responses)
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            assert await containers.get_container_health() == {}
            assert await containers.get_container_health() == {}
        assert session.get.call_count == 2 * len(containers.MONITORED_CONTAINERS)

    async def test_concurrent_calls_share_one_sweep(self):

        responses = [_FakeResp(200, _inspect(health="healthy"))] + [_FakeResp(404)] * (
            len(containers.MONITORED_CONTAINERS) - 1
        )
        session = _session(responses)
        with patch.object(containers.aiohttp, "ClientSession", return_value=_AsyncCM(session)):
            first, second = await asyncio.gather(
                containers.get_container_health(), containers.get_container_health()
            )
        assert first == second
        assert session.get.call_count == len(containers.MONITORED_CONTAINERS)

    async def test_failed_sweep_propagates_and_next_call_refetches(self):
        calls = []

        async def boom():
            calls.append(1)
            raise RuntimeError("proxy down")

        async def ok():
            calls.append(2)
            return {"tor": {"health": "healthy"}}

        containers.reset_container_health_cache()
        with patch.object(containers, "_fetch_container_health", boom):
            try:
                await containers.get_container_health()
            except RuntimeError:
                pass
            else:
                raise AssertionError("the sweep error was swallowed")
        assert containers._health_inflight is None
        with patch.object(containers, "_fetch_container_health", ok):
            assert await containers.get_container_health() == {"tor": {"health": "healthy"}}
        assert calls == [1, 2]
        containers.reset_container_health_cache()
