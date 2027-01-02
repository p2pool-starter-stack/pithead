import logging

from mining_dashboard.service import control_service

logger = logging.getLogger("TorHeal")

COOLDOWN_SEC = 30 * 60
MAX_DISRUPTIVE_PER_DAY = 4
DISRUPTIVE_SPACING_SEC = 60 * 60
DISRUPTIVE_WINDOW_SEC = 24 * 3600
EXHAUSTED_PROBE_SEC = 15 * 60
RE_ALERT_SEC = 60 * 60


class TorExhaustedMixin:
    _cap_notice = None
    _trigger_capped = False

    def _refresh_cap(self, now):
        self._trigger_capped = False
        self._disruptive = [t for t in self._disruptive if now - t < DISRUPTIVE_WINDOW_SEC]
        if len(self._disruptive) < MAX_DISRUPTIVE_PER_DAY:
            self._cap_notice = None

    def _refund_reset(self):
        self._disruptive = [t for t in self._disruptive if t != self._recovery_requested_at]
        self._own_restart = False

    def _after_reset(self, now, started, untouched):
        if started and untouched:
            return "Tor started outside the self-heal meanwhile, so a new outage window begins."
        if self._guard_rotated:
            return f"Tor is not restarted {'again ' if started else ''}after a guard rotation."
        self._refresh_cap(now)
        if len(self._disruptive) >= MAX_DISRUPTIVE_PER_DAY:
            return (
                f"All {MAX_DISRUPTIVE_PER_DAY} disruptive actions of the last 24 hours are spent, "
                "so Tor is not restarted until one of them is a day old."
            )
        return "The next heal round restarts Tor."

    async def _report_trigger_capped(self, evidence):
        self._trigger_capped = True
        if self._cap_notice is None:
            self._cap_notice = (
                f"\U0001f9c5 Tor auto-heal is past its cap: all {MAX_DISRUPTIVE_PER_DAY} disruptive "
                f"actions of the last 24 hours are spent ({evidence}). No automatic reset "
                "follows until one of them is a day old; run './pithead tor-recover check'."
            )
            logger.warning("%s", self._cap_notice)
            try:
                control_service.submit("tor-heal-exhausted", actor="tor-heal")
            except OSError:
                logger.warning("Tor heal exhaustion could not be audited by the host")
        if self._cap_notice and self._notify is not None and await self._notify(self._cap_notice):
            self._cap_notice = ""

    async def _report_exhausted(self, now, evidence, outage_minutes):
        if self._history_since is None or now - self._history_since >= COOLDOWN_SEC:
            self._request_history()
        if not self._warned_exhausted:
            self._warned_exhausted = True
            logger.warning(
                "Tor clearnet egress is STILL broken after %d recovery attempts "
                "(%d disruptive in the last day, cap %d): %s. "
                "No more automatic action; run './pithead doctor' for current evidence.",
                self._attempts,
                len(self._disruptive),
                MAX_DISRUPTIVE_PER_DAY,
                evidence,
            )
            try:
                control_service.submit("tor-heal-exhausted", actor="tor-heal")
            except OSError:
                logger.warning("Tor heal exhaustion could not be audited by the host")
        if self._exhausted_alerted_at is None or (now - self._exhausted_alerted_at >= RE_ALERT_SEC):
            self._exhausted_alerted_at = now
            logger.warning(
                "Tor auto-heal is past its cap (%d attempts, %d disruptive in the last "
                "day, cap %d) with egress still broken %.0f minutes into the outage; "
                "probing every %d minutes and re-alerting hourly until it recovers: %s",
                self._attempts,
                len(self._disruptive),
                MAX_DISRUPTIVE_PER_DAY,
                outage_minutes,
                EXHAUSTED_PROBE_SEC // 60,
                evidence,
            )
            if self._notify is not None:
                await self._notify(
                    f"\U0001f9c5 Tor auto-heal is past its cap: {self._attempts} attempts "
                    f"spent ({len(self._disruptive)} disruptive in the last day, "
                    f"cap {MAX_DISRUPTIVE_PER_DAY}); outage {outage_minutes:.0f} minutes; "
                    f"probing every {EXHAUSTED_PROBE_SEC // 60} minutes and re-alerting "
                    f"hourly until Tor recovers. Failed probes {evidence}."
                )
