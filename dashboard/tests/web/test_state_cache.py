import asyncio
import threading
import time
from unittest.mock import MagicMock

import pytest

from mining_dashboard.service import data_loop_watch as dlw
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.web import state_cache
from mining_dashboard.web.server import create_app

PAGE = {"X-Requested-With": "fetch"}
DEFAULT_WAIT = state_cache.STORAGE_WAIT_SEC
BUSY = "⚠ Dashboard storage busy"
STALLED = "⚠ Data loop stalled"


class _Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


class _Holder:
    def __init__(self, lock, seconds):
        self._lock, self._seconds = lock, seconds
        self._held, self._done = threading.Event(), threading.Event()
        self._thread = threading.Thread(target=self._hold)

    def _hold(self):
        with self._lock:
            self._held.set()
            self._done.wait(self._seconds)

    def __enter__(self):
        self._thread.start()
        assert self._held.wait(5)
        return self

    def __exit__(self, *exc):
        self._done.set()
        self._thread.join()


def _texts(body):
    return [b["text"] for b in body["badges"]]


def test_the_cache_keeps_the_most_recent_requests_with_their_age():
    clock = _Clock()
    cache = state_cache.StateCache(clock)
    for key in range(state_cache.CACHED_STATES + 3):
        cache.put(key, {"k": key})
    clock.now += 90
    cache.put(3, {"k": 3})
    clock.now += 30
    assert cache.get(0) == (None, None)
    assert cache.get(3) == (30, {"k": 3})
    assert cache.get(10) == (120, {"k": 10})
    assert len(cache._states) == state_cache.CACHED_STATES
    cache.put(11, {"k": 11})
    assert cache.get(4) == (None, None)
    assert cache.get(3) == (30, {"k": 3})


async def test_storage_free_waits_out_a_short_write_without_blocking_the_loop():
    lock = threading.Lock()
    store = MagicMock(_db_lock=lock)
    ticks = []

    async def _ticker():
        while True:
            ticks.append(1)
            await asyncio.sleep(0.01)

    ticker = asyncio.create_task(_ticker())
    try:
        with _Holder(lock, 0.3):
            started = time.monotonic()
            assert await state_cache.storage_free(store, wait=2)
            elapsed = time.monotonic() - started
    finally:
        ticker.cancel()
    assert 0.2 < elapsed < 1.5
    assert len(ticks) > 5
    assert lock.acquire(blocking=False)
    lock.release()


async def test_storage_free_gives_up_after_the_wait():
    lock = threading.Lock()
    with _Holder(lock, 5):
        started = time.monotonic()
        assert not await state_cache.storage_free(MagicMock(_db_lock=lock), wait=0.2)
        assert time.monotonic() - started < 1.5
    assert await state_cache.storage_free(object())


def test_stall_badges_name_the_data_loop_only_after_the_limit():
    clock = _Clock()
    poll_clock = dlw.PollClock(clock)
    assert state_cache.stall_badges(None) == []
    clock.now += dlw.STALE_AFTER_SEC
    assert state_cache.stall_badges(poll_clock) == []
    clock.now += 600
    assert state_cache.stall_badges(poll_clock) == [
        {"text": STALLED, "variant": "bad", "title": "No poll completed for 25 min"}
    ]


@pytest.fixture
async def locked_app(aiohttp_client, monkeypatch):
    monkeypatch.setattr(state_cache, "STORAGE_WAIT_SEC", 0.2)
    sm = StateManager(db_path=":memory:")
    data = {"shares": [], "workers": [], "global_sync": False}
    app = create_app(sm, data)
    clock = _Clock()
    app["poll_clock"] = dlw.PollClock(clock)
    app["state_cache"] = state_cache.StateCache(clock)
    cli = await aiohttp_client(app)
    yield cli, sm, clock
    sm.close()


async def test_a_healthy_request_builds_and_adds_no_badge(locked_app):
    cli, _sm, _clock = locked_app
    resp = await cli.get("/api/state", headers=PAGE)
    body = await resp.json()
    assert resp.status == 200
    assert STALLED not in _texts(body) and BUSY not in _texts(body)


async def test_a_short_write_is_waited_out_and_builds_a_fresh_state(locked_app, monkeypatch):
    assert DEFAULT_WAIT == 2.0
    monkeypatch.setattr(state_cache, "STORAGE_WAIT_SEC", DEFAULT_WAIT)
    cli, sm, clock = locked_app
    assert (await cli.get("/api/state", headers=PAGE)).status == 200
    clock.now += 60
    for method, headers in (("GET", PAGE), ("HEAD", {})):
        with _Holder(sm._db_lock, 0.5):
            started = time.monotonic()
            resp = await cli.request(method, "/api/state", headers=headers)
            elapsed = time.monotonic() - started
            body = await resp.json() if method == "GET" else None
        assert resp.status == 200
        assert 0.3 < elapsed < DEFAULT_WAIT
        if body is not None:
            assert BUSY not in _texts(body)
    assert cli.app["state_cache"].get("")[0] == 0


async def test_the_page_poll_gets_its_cached_state_marked_while_storage_is_locked(locked_app):
    cli, sm, clock = locked_app
    fresh = await (await cli.get("/api/state?range=24h", headers=PAGE)).json()
    clock.now += dlw.STALE_AFTER_SEC + 1
    with _Holder(sm._db_lock, 5):
        resp = await cli.get("/api/state?range=24h", headers=PAGE)
        body = await resp.json()
    assert resp.status == 200
    assert _texts(body) == [STALLED, BUSY, *_texts(fresh)]
    assert body["badges"][1]["title"] == "Showing the state built 15 min ago"
    assert body["range"] == fresh["range"] == "24h"


@pytest.mark.parametrize(
    ("method", "query", "headers"),
    [
        ("HEAD", "", PAGE),
        ("HEAD", "", {}),
        ("GET", "", {}),
        ("GET", "?range=1h", PAGE),
    ],
)
async def test_other_readers_get_503_while_storage_is_locked(locked_app, method, query, headers):
    cli, sm, clock = locked_app
    assert (await cli.get("/api/state", headers=PAGE)).status == 200
    assert (await cli.get("/api/state")).status == 200
    clock.now += dlw.STALE_AFTER_SEC + 1
    with _Holder(sm._db_lock, 5):
        started = time.monotonic()
        resp = await cli.request(method, "/api/state" + query, headers=headers)
        elapsed = time.monotonic() - started
        body = None if method == "HEAD" else await resp.json()
    assert resp.status == 503
    assert elapsed < 1.5
    if body is not None:
        assert body == {
            "error": "Dashboard storage is busy.",
            "badges": state_cache.stall_badges(cli.app["poll_clock"]),
            "auth_user": "",
            "auth_session": False,
        }
        assert _texts(body) == [STALLED]
