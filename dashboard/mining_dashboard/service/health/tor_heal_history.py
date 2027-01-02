import fcntl
import logging
import random
import time
import uuid

from mining_dashboard.config import config
from mining_dashboard.service import control_service, request_spool
from mining_dashboard.service.health.tor_heal_exhausted import (
    DISRUPTIVE_SPACING_SEC,
    MAX_DISRUPTIVE_PER_DAY,
)

logger = logging.getLogger("TorHeal")

PENDING_CIRCUIT_LIMIT = 64
STALE_JITTER_SEC = 30 * 60
STALE_RETRY_SEC = 6 * 3600
PEERLESS_TRIGGER_SEC = 20 * 60
RECONNECT_SEC = 15 * 60
OBSERVE_INTERVAL_SEC = 30 * 60
HOST_LOCK_FILE = "/pithead-lock"


def local_peer_health(tari, tari_local, monero, monero_local):
    services = {}
    if tari_local:
        services["tari"] = tari
    if monero_local:
        services["monerod"] = monero
    return services


class TorHistoryMixin:
    consensus_stale = False
    consensus_age_sec = None
    _stale_due = None
    _stale_retry_at = None
    _pending_observe = False
    _peer_health = {}
    _peerless_logged = False
    _trigger = None
    _trigger_outcome = None
    _passing_since = 0
    _reconnect = None
    _peerless_spent = frozenset()
    _observe_next = None
    _jitter = staticmethod(random.uniform)

    def _close_history_outage(self) -> bool:
        if self._history_outage is None:
            return False
        self._history_outage = None
        self._pending_history = None
        self._clear_history = config.DASHBOARD_CONTROL_ENABLED
        return self._clear_history

    def _request_history(self, observe=False):
        if self._pending_history is not None:
            return
        try:
            if not (self._clear_history or observe) and self._history_outage is None:
                self._history_outage = str(uuid.uuid4())
            self._pending_observe = observe
            self._pending_history = request_spool.write(
                {
                    "id": str(uuid.uuid4()),
                    "action": "tor-history",
                    "actor": "tor-heal",
                    "outage": "" if self._clear_history or observe else self._history_outage,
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
        applied = result.get("status") == "applied"
        self.consensus_stale = applied and result.get("consensus_stale") is True
        self.consensus_age_sec = result.get("consensus_age_sec") if applied else None
        if self._pending_observe:
            return
        if self._clear_history:
            if applied:
                self._clear_history = False
            return
        if result.get("status") == "lock_refused":
            logger.warning("Tor circuit-history read was refused by the host mutation lock")
            return
        if result.get("status") != "applied":
            self.circuits_wedged = False
            logger.warning("Tor circuit-history reading was refused or unavailable")
            return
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
                    "'./pithead tor-recover apply'."
                )
            )

    def _share_cooldown(self, result, now) -> bool:
        left = result.get("cooldown_sec")
        known = type(left) is int
        ready = now + (min(max(left, 0), STALE_RETRY_SEC) if known else STALE_RETRY_SEC)
        deferred = known and left > 0 and result.get("attempted") is False
        self._stale_retry_at = ready if deferred else max(ready, self._stale_retry_at or ready)
        return deferred

    async def _read_recovery(self, now):
        pending = self._pending_recovery is not None
        if pending:
            result = control_service.result(self._pending_recovery)
            if result is None and now - self._recovery_requested_at < 15 * 60:
                return True
            self._pending_recovery = None
            trigger, self._trigger = self._trigger, None
            answer = result or {}
            deferred = self._share_cooldown(answer, now)
            if answer.get("reason"):
                logger.warning("Tor recovery reason read by the host: %s.", answer["reason"])
            if answer.get("status") == "applied" or answer.get("attempted") is True:
                self.consensus_stale = False
                self.consensus_age_sec = None
            if trigger is not None:
                self._finish_trigger(trigger, result, now, deferred)
            elif result is not None and result.get("status") == "applied":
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
            if self._notify is not None and await self._notify(self._recovery_notice):
                self._recovery_notice = None
        return pending

    @staticmethod
    def _host_lock_free() -> bool:
        try:
            with open(HOST_LOCK_FILE, "rb") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                fcntl.flock(lock, fcntl.LOCK_UN)
        except OSError:
            return True
        return True

    def _finish_trigger(self, trigger, result, now, deferred):
        evidence, services = trigger
        if result is not None and result.get("status") == "applied":
            self._trigger_outcome = ("directory-cache reset applied", evidence, now)
            if services:
                self._trigger_outcome = (
                    f"directory-cache reset applied, waiting for {' and '.join(services)}",
                    evidence,
                    now,
                )
                self._reconnect = (services, now + RECONNECT_SEC, evidence)
                return
            self._recovery_notice = (
                f"Tor heal reset Tor's circuit state, guards and directory cache through "
                f"tor-recover ({evidence}); the host verified Tor bootstrapped and a local Monero, "
                "if present, has outgoing peers."
            )
            return
        attempted = (result or {}).get("attempted")
        self._own_restart = attempted is True
        if attempted is False:
            self._disruptive.remove(self._recovery_requested_at)
        if deferred:
            minutes = int(self._stale_retry_at - now) // 60
            self._trigger_outcome = (
                "directory-cache reset deferred by the host's reset cooldown",
                evidence,
                now,
            )
            self._recovery_notice = (
                f"Tor directory-cache recovery ({evidence}) was deferred: the host's six-hour reset "
                f"cooldown has {minutes} minutes left. The heal asks again after that if the cause "
                "remains."
            )
            return
        detail = (result or {}).get("error", "host result unconfirmed")
        outcome = "unconfirmed" if result is None else "refused or failed"
        self._trigger_outcome = (f"directory-cache reset {outcome}", evidence, now)
        if services:
            self._peerless_spent = self._peerless_spent | set(services)
            until = "it reports" if len(services) == 1 else "each reports"
            retry = (
                f"no further automatic reset follows for {' and '.join(services)} until {until} "
                f"peers again; check './pithead logs {services[0]}' and run "
                "'./pithead tor-recover check' to see the host's reason."
            )
        else:
            retry = "the next attempt waits for the six-hour host cooldown."
        self._recovery_notice = (
            f"Tor directory-cache recovery ({evidence}) was refused or failed: {detail}. "
            f"Clearnet probes pass, so no heal round follows; {retry}"
        )

    def _has_peers(self, name):
        peers = getattr(self._peer_health.get(name), "peers", None)
        return isinstance(peers, int) and peers > 0

    def _peerless_services(self, now):
        services = []
        for name, health in self._peer_health.items():
            since = health.zero_peers_since
            if name in self._peerless_spent:
                continue
            if since is None:
                continue
            if now - max(since, self._passing_since) >= PEERLESS_TRIGGER_SEC:
                services.append(name)
        return services

    async def _check_reconnect(self, now):
        if self._reconnect is None:
            return
        services, deadline, evidence = self._reconnect
        silent = [name for name in services if not self._has_peers(name)]
        done = (
            f"Tor heal reset Tor's circuit state, guards and directory cache through tor-recover "
            f"({evidence}); "
        )
        if not silent:
            outcome = f"{' and '.join(services)} reconnected"
            self._recovery_notice = (
                f"{done}Tor bootstrapped and {' and '.join(services)} reconnected."
            )
        elif now >= deadline:
            self._peerless_spent = self._peerless_spent | set(silent)
            outcome = f"{' and '.join(silent)} still without peers"
            has, them, until = (
                ("has", "it", "it reports")
                if len(silent) == 1
                else ("have", "them", "each reports")
            )
            self._recovery_notice = (
                f"{done}Tor bootstrapped, but {' and '.join(silent)} still {has} no peers after "
                f"{RECONNECT_SEC // 60} minutes. No further automatic reset is requested for "
                f"{them} until {until} peers again. Check './pithead logs {silent[0]}' and restart it "
                f"with './pithead restart {silent[0]}'."
            )
        else:
            return
        self._reconnect = None
        self._trigger_outcome = (f"directory-cache reset applied, {outcome}", evidence, now)
        logger.warning("%s", self._recovery_notice)
        if self._notify is not None and await self._notify(self._recovery_notice):
            self._recovery_notice = None

    def _trigger_evidence(self, peerless):
        if self.consensus_stale:
            return f"cached consensus {self.consensus_age_sec} s old while clearnet probes pass"
        return (
            f"{' and '.join(peerless)} without peers for {PEERLESS_TRIGGER_SEC // 60} "
            "minutes while clearnet probes pass"
        )

    async def _observe_consensus(self, now, ok) -> bool:
        self._refresh_cap(now)
        if not ok:
            self._passing_since = None
        elif self._passing_since is None:
            self._passing_since = now
        self._peerless_spent = frozenset(n for n in self._peerless_spent if not self._has_peers(n))
        await self._check_reconnect(now)
        if not ok or self._attempts or self._history_outage is not None or self._clear_history:
            return False
        if self._observe_next is None:
            self._observe_next = now + OBSERVE_INTERVAL_SEC
        elif (
            config.DASHBOARD_CONTROL_ENABLED
            and now >= self._observe_next
            and self._host_lock_free()
        ):
            self._observe_next = now + OBSERVE_INTERVAL_SEC
            self._request_history(observe=True)
        peerless = self._peerless_services(now)
        if not peerless:
            self._peerless_logged = False
        elif not self._peerless_logged:
            self._peerless_logged = True
            logger.warning(
                "%s has had no peers for %d minutes while Tor clearnet probes pass; "
                "directory cache age: %s s.",
                " and ".join(peerless),
                PEERLESS_TRIGGER_SEC // 60,
                "unknown" if self.consensus_age_sec is None else self.consensus_age_sec,
            )
        if (
            not config.DASHBOARD_CONTROL_ENABLED
            or not (self.consensus_stale or peerless)
            or self._reconnect is not None
        ):
            self._stale_due = None
            return False
        evidence = self._trigger_evidence(peerless)
        if len(self._disruptive) >= MAX_DISRUPTIVE_PER_DAY:
            await self._report_trigger_capped(evidence)
            return False
        spaced = (t + DISRUPTIVE_SPACING_SEC for t in self._disruptive)
        if now < max([self._stale_retry_at or 0, *spaced]):
            return False
        if self._stale_due is None:
            self._stale_due = now + self._jitter(0, STALE_JITTER_SEC)
        if now < self._stale_due or not self._host_lock_free():
            return False
        logger.warning("Tor recovery trigger: %s; requesting tor-recover.", evidence)
        try:
            if peerless:
                self._pending_recovery = request_spool.write(
                    {
                        "id": str(uuid.uuid4()),
                        "action": "tor-recover",
                        "actor": "tor-heal",
                        "peerless": peerless[0],
                    }
                )
            else:
                self._pending_recovery = control_service.submit("tor-recover", actor="tor-heal")
        except OSError:
            self._stale_retry_at = now + STALE_RETRY_SEC
            self._trigger_outcome = ("directory-cache reset not submitted", evidence, now)
            logger.warning("Tor state recovery could not be submitted; no restart was attempted.")
            return False
        self._trigger = (evidence, peerless)
        self._trigger_outcome = ("directory-cache reset requested", evidence, now)
        self._recovery_requested_at = now
        self._own_restart = True
        self._disruptive.append(now)
        self._stale_due = None
        self._stale_retry_at = now + STALE_RETRY_SEC
        return True
