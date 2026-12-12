import time

STALE_AFTER_SEC = 900
HOST_HOLD_MAX_SEC = 3600
CACHED_STATES = 8


class PollClock:
    def __init__(self, clock=time.monotonic, waited=lambda: 0.0):
        self._clock = clock
        self._waited = waited
        self._completed = clock()
        self._waited_at = waited()
        self.states = {}

    def completed(self):
        self._completed = self._clock()
        self._waited_at = self._waited()

    def age(self):
        held = min(self._waited() - self._waited_at, HOST_HOLD_MAX_SEC)
        return max(0.0, self._clock() - self._completed - held)

    def badges(self):
        age = self.age()
        if age <= STALE_AFTER_SEC:
            return []
        return [
            {
                "text": "⚠ Data loop stalled",
                "variant": "bad",
                "title": f"No poll completed for {int(age // 60)} min",
            }
        ]


def storage_busy(state_mgr):
    lock = getattr(state_mgr, "_db_lock", None)
    if lock is None:
        return False
    if not lock.acquire(blocking=False):
        return True
    lock.release()
    return False


def serve_state(poll_clock, state_mgr, build, key=None):
    if poll_clock is None:
        return build(), 200
    stall = poll_clock.badges()
    if storage_busy(state_mgr):
        state = poll_clock.states.get(key)
        if state is None:
            return {"error": "Dashboard storage is busy.", "badges": stall}, 503
    else:
        state = build()
        poll_clock.states.pop(key, None)
        poll_clock.states[key] = state
        while len(poll_clock.states) > CACHED_STATES:
            poll_clock.states.pop(next(iter(poll_clock.states)))
    return {**state, "badges": [*stall, *state.get("badges", [])]}, 200
