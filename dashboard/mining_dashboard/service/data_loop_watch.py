import time

STALE_AFTER_SEC = 900
HOST_HOLD_MAX_SEC = 3600


class PollClock:
    def __init__(self, clock=time.monotonic, waited=lambda: 0.0):
        self._clock = clock
        self._waited = waited
        self._completed = clock()
        self._waited_at = waited()

    def completed(self):
        self._completed = self._clock()
        self._waited_at = self._waited()

    def age(self):
        held = min(self._waited() - self._waited_at, HOST_HOLD_MAX_SEC)
        return max(0.0, self._clock() - self._completed - held)

    def stalled(self):
        return self.age() > STALE_AFTER_SEC
