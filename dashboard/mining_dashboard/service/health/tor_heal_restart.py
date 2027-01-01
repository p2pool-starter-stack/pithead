import logging

from mining_dashboard.client.docker.docker_control import LockBusy

logger = logging.getLogger("TorHeal")

MAX_ATTEMPTS = 4
TOR_STOP_GRACE_SEC = 15
TOR_STOP_REQUEST_TIMEOUT_SEC = 120


class TorRestartMixin:
    async def _restart_tor(self, now, outage_minutes, evidence) -> None:
        own_restart, self._own_restart = self._own_restart, True
        try:
            stopped = await self._docker.stop(
                self.CONTAINER,
                stop_timeout=TOR_STOP_GRACE_SEC,
                request_timeout=TOR_STOP_REQUEST_TIMEOUT_SEC,
                defer_if_busy=True,
            )
        except LockBusy:
            self._own_restart = own_restart
            self._attempts -= 1
            self._last_attempt = self._prev_attempt
            self._disruptive.pop()
            return
        logger.warning(
            "Tor clearnet egress failed for %.0f minutes after circuit "
            "refresh: %s. Restarting Tor; mining connections will drop.",
            outage_minutes,
            evidence,
        )
        started = await self._ensure_tor_running(stopped)
        self._recovery_step = (
            "Tor restart"
            if stopped and started
            else "Tor start (stop unconfirmed)"
            if started
            else "Tor restart unconfirmed"
        )
        logger.warning(
            "Tor recovery control results: stop=%s, start=%s; attempt retained (%d/%d).",
            "confirmed" if stopped else "unconfirmed",
            "confirmed" if started else "unconfirmed",
            self._attempts,
            MAX_ATTEMPTS,
        )
        if started and self._restart_monerod and await self._monerod_running():
            await self._monerod_budget.cycle_after_tor_restart(
                self._docker, now, self._monerod_started
            )
