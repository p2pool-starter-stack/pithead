"""Host observations of saturated Tor circuit history for the egress healer."""

import logging
import time
import uuid

from mining_dashboard.service import control_service, request_spool
from mining_dashboard.service.health.tor_snapshot import snapshot_line

logger = logging.getLogger("TorHeal")

PENDING_CIRCUIT_LIMIT = 64


class TorHistoryMixin:
    tor_snapshot = None

    def _snapshot_suffix(self):
        line = snapshot_line(self.tor_snapshot)
        return f" {line}" if line else ""

    def _request_history(self):
        if self._pending_history is not None:
            return
        try:
            if not self._clear_history and self._history_outage is None:
                self._history_outage = str(uuid.uuid4())
            self._pending_history = request_spool.write(
                {
                    "id": str(uuid.uuid4()),
                    "action": "tor-history",
                    "actor": "tor-heal",
                    "outage": "" if self._clear_history else self._history_outage,
                    "observed_at": int(time.time()),
                }
            )
            self._history_since = self._clock()
        except OSError:
            logger.warning("Tor circuit-history check could not be submitted to the host runner")

    async def _read_history(self) -> None:
        """Log (once per heal round) and alert (once per outage) a saturated circuit history."""
        if self._pending_history is None:
            return
        result = control_service.result(self._pending_history)
        if result is None:
            # A lost request must not block every later reading: drop it after one probe interval.
            if self._clock() - self._history_since >= self.HISTORY_TIMEOUT_SEC:
                self._pending_history = None
            return
        self._pending_history = None
        if self._clear_history:
            if result.get("status") == "applied":
                self._clear_history = False
            return
        if result.get("status") == "lock_refused":
            logger.warning("Tor circuit-history read was refused by the host mutation lock")
            return
        if result.get("status") != "applied":
            self.circuits_wedged = False
            logger.warning("Tor circuit-history reading was refused or unavailable")
            return
        if isinstance(result.get("tor"), dict):
            self.tor_snapshot = result["tor"]
        pending = result.get("pending_circuits")
        self.circuits_wedged = result.get("circuit_established") is False or (
            isinstance(pending, int)
            and not isinstance(pending, bool)
            and pending >= PENDING_CIRCUIT_LIMIT
        )
        built = result.get("built_circuits")
        if isinstance(built, list) and all(type(i) is int for i in built):
            ids = set(built)
            self.circuits_completing = self._built_seen is not None and bool(ids - self._built_seen)
            self._built_seen = ids
        else:
            self.circuits_completing = False
        saturated = result.get("saturated") is True
        self.saturated_history = saturated
        if not saturated:
            return
        logger.warning(
            "Tor circuit-build-time history is saturated (CircuitBuildAbandonedCount and "
            "TotalBuildTimes at the cap, no CircuitBuildTimeBin) and NEWNYM does not clear it. "
            "Run './pithead tor-recover check' then './pithead tor-recover apply'."
        )
        if not self._warned_saturated and self._notify is not None:
            self._warned_saturated = bool(
                await self._notify(
                    "\U0001f9c5 Tor clearnet egress is down and its circuit-build-time history is "
                    "saturated; NEWNYM cannot clear it. Run './pithead tor-recover check', then "
                    "'./pithead tor-recover apply'." + self._snapshot_suffix()
                )
            )

    async def _read_recovery(self, now):
        pending = self._pending_recovery is not None
        if pending:
            result = control_service.result(self._pending_recovery)
            if result is None and now - self._recovery_requested_at < 15 * 60:
                return True
            self._pending_recovery = None
            self._tor_recovery_result(
                "confirmed"
                if result is not None and result.get("status") == "applied"
                else "unconfirmed"
            )
            if result is not None and result.get("status") == "applied":
                self._recovery_step = "host-gated Tor state recovery"
                self._recovery_notice = (
                    "Tor heal reset circuit state and guards through tor-recover; "
                    "the host verified its evidence, onion identities and six-hour cooldown."
                )
            else:
                before = self._tor_started
                await self._observe_tor_start()
                restarted = before is not None and self._tor_started > before
                detail = (result or {}).get("error", "host result unconfirmed")
                self._recovery_step = "Tor state recovery unconfirmed"
                outcome = (
                    f"Tor state recovery failed after the host restarted Tor: {detail}."
                    if restarted
                    else f"Tor state recovery refused or failed: {detail}."
                )
                follow_up = (
                    "The next heal round restarts Tor."
                    if not self._guard_rotated
                    else "Tor is not restarted again after a guard rotation."
                    if restarted
                    else "Tor is not restarted after a guard rotation."
                )
                self._recovery_notice = f"{outcome} {follow_up}"
        if self._recovery_notice is not None:
            logger.warning("%s", self._recovery_notice)
            notice = self._recovery_notice + self._snapshot_suffix()
            if self._notify is not None and await self._notify(notice):
                self._recovery_notice = None
        return pending
