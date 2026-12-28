import asyncio
import time

STORAGE_WAIT_SEC = 2.0
STORAGE_POLL_SEC = 0.05
CACHED_STATES = 8


class StateCache:
    def __init__(self, clock=time.monotonic):
        self._clock = clock
        self._states = {}

    def put(self, key, state):
        self._states.pop(key, None)
        self._states[key] = (self._clock(), state)
        while len(self._states) > CACHED_STATES:
            self._states.pop(next(iter(self._states)))

    def get(self, key):
        if key not in self._states:
            return None, None
        built_at, state = self._states[key]
        return self._clock() - built_at, state


async def storage_free(state_mgr, wait=None):
    lock = getattr(state_mgr, "_db_lock", None)
    if lock is None:
        return True
    deadline = time.monotonic() + (STORAGE_WAIT_SEC if wait is None else wait)
    while not lock.acquire(blocking=False):
        if time.monotonic() >= deadline:
            return False
        await asyncio.sleep(STORAGE_POLL_SEC)
    lock.release()
    return True


def stall_badges(poll_clock):
    if poll_clock is None or not poll_clock.stalled():
        return []
    minutes = int(poll_clock.age() // 60)
    return [
        {
            "text": "⚠ Data loop stalled",
            "variant": "bad",
            "title": f"No poll completed for {minutes} min",
        }
    ]


def _busy_badge(age):
    return {
        "text": "⚠ Dashboard storage busy",
        "variant": "bad",
        "title": f"Showing the state built {int(age // 60)} min ago",
    }


def _page_poll(request):
    return request.method == "GET" and request.headers.get("X-Requested-With") == "fetch"


def _with_badges(state, badges):
    return {**state, "badges": [*badges, *state.get("badges", [])]}


async def serve(request, build):
    app = request.app
    stall = stall_badges(app.get("poll_clock"))
    cache = app["state_cache"]
    if await storage_free(app["state_manager"]):
        state = build()
        cache.put(request.query_string, state)
        return _with_badges(state, stall), 200
    age, state = cache.get(request.query_string)
    if state is None or not _page_poll(request):
        return {"error": "Dashboard storage is busy.", "badges": stall}, 503
    return _with_badges(state, [*stall, _busy_badge(age)]), 200
