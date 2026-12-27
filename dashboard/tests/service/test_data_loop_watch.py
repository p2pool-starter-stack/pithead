import asyncio
import time
from unittest.mock import AsyncMock, MagicMock

import pytest

from mining_dashboard.service import data_loop_watch as dlw
from mining_dashboard.service.data_service import DataService
from tests.service.test_data_loop_counter import _driven_loop, _service_with_payout_gate_open


class _Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


def test_not_stalled_while_polls_complete_inside_the_limit():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    clock.now += dlw.STALE_AFTER_SEC
    assert not poll_clock.stalled()
    poll_clock.completed()
    clock.now += dlw.STALE_AFTER_SEC
    assert not poll_clock.stalled()
    clock.now += 1
    assert poll_clock.stalled()
    assert poll_clock.age() == dlw.STALE_AFTER_SEC + 1


def test_age_counts_from_process_start_before_the_first_poll():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    clock.now += 60
    assert poll_clock.age() == 60


def test_time_waiting_for_a_host_operation_does_not_count():
    clock = _Clock()
    waited = [0.0]
    poll_clock = dlw.PollClock(clock, waited=lambda: waited[0])
    clock.now += 3600
    waited[0] += 3600 - 60
    assert not poll_clock.stalled()
    assert poll_clock.age() == 60
    poll_clock.completed()
    clock.now += dlw.STALE_AFTER_SEC + 1
    assert poll_clock.stalled()


def test_a_host_operation_that_never_ends_stalls_the_clock_after_the_cap():
    clock = _Clock()
    waited = [0.0]
    poll_clock = dlw.PollClock(clock, waited=lambda: waited[0])
    hold = dlw.HOST_HOLD_MAX_SEC + dlw.STALE_AFTER_SEC
    clock.now += hold
    waited[0] += hold
    assert not poll_clock.stalled()
    clock.now += 1
    waited[0] += 1
    assert poll_clock.stalled()


def test_default_clock_is_monotonic():
    assert dlw.PollClock()._clock is time.monotonic


async def test_a_poll_held_in_a_healer_after_publishing_its_snapshot_does_not_count():
    svc = _service_with_payout_gate_open()
    clock = _Clock()
    svc.poll_clock = dlw.PollClock(clock)
    entered, release = asyncio.Event(), asyncio.Event()

    async def _held_check():
        entered.set()
        await release.wait()

    svc.tor_healer.check = AsyncMock(side_effect=_held_check)
    sleep = AsyncMock(side_effect=[StopAsyncIteration])
    with _driven_loop(sleep):
        task = asyncio.create_task(svc.run())
        await asyncio.wait_for(entered.wait(), 5)
        assert svc.latest_data.get("timestamp")
        clock.now += dlw.STALE_AFTER_SEC + 60
        assert svc.poll_clock.stalled()
        release.set()
        with pytest.raises(StopAsyncIteration):
            await asyncio.wait_for(task, 5)
    assert not svc.poll_clock.stalled()


async def test_a_poll_that_raises_does_not_count_as_completed():
    svc = _service_with_payout_gate_open()
    clock = _Clock()
    svc.poll_clock = dlw.PollClock(clock)
    svc._sync_prices = AsyncMock(side_effect=RuntimeError("feed down"))
    clock.now += dlw.STALE_AFTER_SEC + 60
    with _driven_loop(AsyncMock(side_effect=[StopAsyncIteration])):
        with pytest.raises(StopAsyncIteration):
            await svc.run()
    assert svc.poll_clock.stalled()


def test_the_service_clock_excludes_its_own_docker_control_lock_waits():
    svc = DataService(MagicMock(**{"load_snapshot.return_value": None}), MagicMock(), MagicMock())
    svc.docker_control._clock = lambda: 0.0
    svc.docker_control._start_wait()
    svc.poll_clock._clock = lambda: dlw.STALE_AFTER_SEC * 4
    svc.poll_clock._completed = 0.0
    svc.docker_control._clock = lambda: dlw.STALE_AFTER_SEC * 4
    assert not svc.poll_clock.stalled()
