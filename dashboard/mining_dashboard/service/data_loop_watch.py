import time

STALE_AFTER_SEC = 900


class PollClock:
    def __init__(self, clock=time.monotonic):
        self._clock = clock
        self._completed = clock()
        self.last_state = None

    def completed(self):
        self._completed = self._clock()

    def age(self):
        return max(0.0, self._clock() - self._completed)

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


def serve_state(poll_clock, state_mgr, build):
    if poll_clock is None:
        return build()
    stall = poll_clock.badges()
    if stall and storage_busy(state_mgr):
        state = poll_clock.last_state or {}
    else:
        state = build()
        poll_clock.last_state = state
    return {**state, "badges": [*stall, *state.get("badges", [])]}
