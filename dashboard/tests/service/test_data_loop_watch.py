import asyncio
import threading
import time
from unittest.mock import AsyncMock

import pytest

from mining_dashboard.service import data_loop_watch as dlw
from tests.service.test_data_loop_counter import _driven_loop, _service_with_payout_gate_open


class _Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


def _stalled_clock():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    clock.now += dlw.STALE_AFTER_SEC + 600
    return clock, poll_clock


def test_no_badge_while_polls_complete_inside_the_limit():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    clock.now += dlw.STALE_AFTER_SEC
    assert poll_clock.badges() == []
    poll_clock.completed()
    clock.now += dlw.STALE_AFTER_SEC
    assert poll_clock.badges() == []


def test_badge_after_the_limit_names_the_data_loop():
    _clock, poll_clock = _stalled_clock()
    assert poll_clock.badges() == [
        {"text": "⚠ Data loop stalled", "variant": "bad", "title": "No poll completed for 25 min"}
    ]


def test_age_counts_from_process_start_before_the_first_poll():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    clock.now += 60
    assert poll_clock.age() == 60


def test_wall_clock_steps_do_not_move_the_age(monkeypatch):
    _clock, poll_clock = _stalled_clock()
    for wall in (time.time() - 86400, time.time() + 86400):
        monkeypatch.setattr(time, "time", lambda wall=wall: wall)
        assert poll_clock.badges()[0]["text"] == "⚠ Data loop stalled"


def test_default_clock_is_monotonic():
    assert dlw.PollClock()._clock is time.monotonic


def test_storage_busy_reads_a_held_lock_without_waiting():
    class _Store:
        _db_lock = threading.Lock()

    store = _Store()
    assert dlw.storage_busy(store) is False
    store._db_lock.acquire()
    try:
        assert dlw.storage_busy(store) is True
    finally:
        store._db_lock.release()
    assert dlw.storage_busy(object()) is False


def test_serve_state_builds_and_caches_while_healthy():
    poll_clock = dlw.PollClock(_Clock())
    state = dlw.serve_state(poll_clock, object(), lambda: {"badges": [{"text": "ok"}]})
    assert state == {"badges": [{"text": "ok"}]}
    assert poll_clock.last_state == state
    assert dlw.serve_state(None, object(), lambda: {"x": 1}) == {"x": 1}


def test_serve_state_prepends_the_badge_without_mutating_the_cache():
    _clock, poll_clock = _stalled_clock()
    state = dlw.serve_state(poll_clock, object(), lambda: {"badges": [{"text": "ok"}]})
    assert [b["text"] for b in state["badges"]] == ["⚠ Data loop stalled", "ok"]
    assert poll_clock.last_state == {"badges": [{"text": "ok"}]}


def test_serve_state_skips_the_build_when_stalled_and_storage_is_locked(monkeypatch):
    _clock, poll_clock = _stalled_clock()
    monkeypatch.setattr(dlw, "storage_busy", lambda _store: True)

    def _blocked():
        raise AssertionError("built state while storage was locked")

    assert dlw.serve_state(poll_clock, object(), _blocked) == {
        "badges": poll_clock.badges(),
    }
    poll_clock.last_state = {"page_title": "Pithead Dashboard", "badges": [{"text": "ok"}]}
    state = dlw.serve_state(poll_clock, object(), _blocked)
    assert state["page_title"] == "Pithead Dashboard"
    assert [b["text"] for b in state["badges"]] == ["⚠ Data loop stalled", "ok"]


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
        assert svc.poll_clock.badges()[0]["text"] == "⚠ Data loop stalled"
        release.set()
        with pytest.raises(StopAsyncIteration):
            await asyncio.wait_for(task, 5)
    assert svc.poll_clock.badges() == []


async def test_a_poll_that_raises_does_not_count_as_completed():
    svc = _service_with_payout_gate_open()
    clock = _Clock()
    svc.poll_clock = dlw.PollClock(clock)
    svc._sync_prices = AsyncMock(side_effect=RuntimeError("feed down"))
    clock.now += dlw.STALE_AFTER_SEC + 60
    with _driven_loop(AsyncMock(side_effect=[StopAsyncIteration])):
        with pytest.raises(StopAsyncIteration):
            await svc.run()
    assert svc.poll_clock.badges()[0]["text"] == "⚠ Data loop stalled"
