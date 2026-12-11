import asyncio
import logging
import time

logger = logging.getLogger("DataLoopWatch")

STALE_AFTER_SEC = 900
CHECK_INTERVAL_SEC = 30
EVT_STALE = "data_loop_stale"
EVT_RESUMED = "data_loop_resumed"

_STARTED_AT = time.time()


def data_loop_age(latest_data, now=None):
    now = time.time() if now is None else now
    return max(0.0, now - max(latest_data.get("timestamp") or 0, _STARTED_AT))


def data_loop_stale(latest_data, now=None):
    return data_loop_age(latest_data, now) > STALE_AFTER_SEC


class DataLoopWatch:
    def __init__(self, data_service, clock=time.time):
        self._data = data_service
        self._clock = clock
        self._stale = False
        self._notified = False

    async def check(self):
        now = self._clock()
        stale = data_loop_stale(self._data.latest_data, now)
        age = data_loop_age(self._data.latest_data, now)
        if stale != self._stale:
            self._stale = stale
            ev = EVT_STALE if stale else EVT_RESUMED
            detail = (
                f"Data loop has not completed a poll for {int(age // 60)} min"
                if stale
                else "Data loop completing polls again"
            )
            await asyncio.to_thread(self._data.state_manager.add_event, now, ev, detail)
        if self._notified != self._stale and await self._alert(self._stale, age):
            self._notified = self._stale

    async def _alert(self, stale, age):
        alerts = self._data.alert_service
        sinks = [sink for sink in alerts.sinks if sink.enabled]
        if not sinks:
            return True
        if stale:
            text = (
                f"\U0001f534 Data loop stalled: no poll completed for {int(age // 60)} min. "
                "The mining guard, healers and alerts are not running."
            )
        else:
            text = "\U0001f7e2 Data loop is completing polls again."
        text = alerts._fmt(text)
        event = EVT_STALE if stale else EVT_RESUMED
        sent = [await asyncio.to_thread(sink.send, text, event) for sink in sinks]
        return any(sent)

    async def run(self):
        while True:
            try:
                await self.check()
            except Exception as exc:
                logger.warning("Data loop watch failed (%s)", type(exc).__name__)
            await asyncio.sleep(CHECK_INTERVAL_SEC)
