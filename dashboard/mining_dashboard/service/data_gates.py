import asyncio
import logging
import os
import stat
import time

from mining_dashboard.config.config import DISK_PATH
from mining_dashboard.service.health.mining_guard import (
    container_triggers,
    log_triggers,
    monero_triggers,
    p2pool_triggers,
)

logger = logging.getLogger("DataService")

# Full markers come from cross-hardware restore or a changed Monero endpoint. They
# revoke the snapshot's release until these chains are ready; the gate then removes them.
# Same-box recovery preserves its latch (#2626). A typed Tari-only marker preserves an
# earned release and remains as durable background scope until a full reset replaces it.
SYNC_GATE_RESET_PATH = os.path.join(DISK_PATH, "sync-gate-reset")


def _runtime():
    from mining_dashboard.service import data_service

    return data_service


def chain_synced(sync):
    """
    A node's raw "fully synced" verdict for the #35 sync gate and the #234 clearnet transition,
    both one-way. Only an explicit reading counts: the node answered this cycle
    (``reachable is True``) and said it isn't syncing (``is_syncing is False``). An empty,
    partial or unreachable result is not synced (#2472).

    When the reading carries monerod's own ``synchronized`` flag (the RPC path), that flag
    must be True too. A monerod that has just restarted and has no peers yet reports
    ``target_height: 0`` with ``synchronized: false``, which the client maps to "not syncing".
    Before this check the gate took that as synced and released the miner on a chain that had
    never synced. A reading without the key (the log/stats fallback, Tari) has no such verdict to wait on.
    """
    return (
        sync.get("reachable") is True
        and sync.get("is_syncing") is False
        and sync.get("synchronized", True) is True
    )


class DataGateMixin:
    _rejected_at = None
    _readmit_wait = None
    _stop_logged = False
    _restop_logged = False
    container_snapshot = {}
    _start_failed = False
    _persisted_logged = False

    def _restore_sync_gate(self):
        """Tari-only resets preserve an earned release; full resets revoke it."""
        self.sync_gate_monero_only = bool(self.latest_data.get("sync_gate_monero_only", False))
        marker = _runtime().SYNC_GATE_RESET_PATH
        if not os.path.lexists(marker):
            return
        try:
            fd = os.open(marker, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as stream:
                tari_only = stat.S_ISREG(os.fstat(stream.fileno()).st_mode) and (
                    stream.read(32) == b"tari-only\n"
                )
        except OSError:
            tari_only = False
        self.sync_gate_monero_only = tari_only and (
            self.miner_released or self.sync_gate_monero_only
        )
        self.miner_released = self.sync_gate_monero_only
        if self.miner_released:
            # This unchanged endpoint was reachable when the release was earned;
            # a cold outage after apply still uses the debounced worker-failover path.
            self.monero_health.ever_up = True
        self.latest_data["miner_released"] = self.miner_released
        self.latest_data["sync_gate_monero_only"] = self.sync_gate_monero_only

    async def _worker_monero_down(self, primary_sync, primary_down):
        if not self.monero_backups.nodes:
            return primary_down
        if self.miner_released:
            self.monero_pool_health.ever_up = True
        serving = await asyncio.to_thread(self.monero_backups.serving, primary_sync)
        self.monero_on_backup = serving == "backup"
        return self.monero_pool_health.update(serving is not None)

    async def _update_mining_guard(self, monero_sync, p2pool_stats):
        from mining_dashboard.collector import pools

        health = monero_sync.get("health") or {}
        self.container_snapshot = await _runtime().get_cached_container_health()
        primary = monero_triggers(health, monero_sync)
        triggers = primary | container_triggers(self.container_snapshot)
        if self.monero_on_backup:
            for key in {*primary, "monerod_container"} & triggers.keys():
                triggers[key] = (False, *triggers[key][1:])
        triggers.update(p2pool_triggers(p2pool_stats.get("p2p") or {}))
        triggers.update(
            log_triggers(await pools.get_p2pool_log_signals(), health.get("advance_age_sec"))
        )
        self.mining_guard.update(triggers)

    def _rejection_reasons(self, monero_down, tari_down):
        reasons = []
        if self.mining_guard.pause:
            reasons.append(self.mining_guard.pause["reason"])
        pending = [k for k in self.mining_guard.holding_keys if k not in self.mining_guard.active]
        if pending:
            reasons.append("also holding inside its grace: " + ", ".join(pending))
        if monero_down:
            reasons.append("Monero node unreachable past the debounce")
        if _runtime().TARI_REQUIRED and tari_down:
            reasons.append("Tari node unreachable past the debounce")
        return "; ".join(reasons) or "required node unreachable"

    def _readmit_blockers(self):
        blockers = []
        monero_health = self.monero_pool_health if self.monero_backups.nodes else self.monero_health
        if not monero_health.healthy:
            blockers.append("Monero node not yet confirmed healthy")
        if _runtime().TARI_REQUIRED and not self.tari_health.healthy:
            blockers.append("Tari node not yet confirmed healthy")
        if self.mining_guard.holding:
            blockers.append(
                "guard triggers still holding or recovering: "
                + ", ".join(self.mining_guard.holding_keys)
            )
        return "; ".join(blockers)

    async def _apply_worker_rejection(self, monero_down, tari_down=False):
        container = _runtime().REJECT_WORKERS_CONTAINER
        required_down = (
            monero_down
            or (_runtime().TARI_REQUIRED and tari_down)
            or bool(self.mining_guard.active)
        )
        if required_down:
            self._readmit_wait = None
            if self.workers_rejected and self._rejected_at is None and not self._persisted_logged:
                self._persisted_logged = True
                logger.warning(
                    f"{container} was already stopped when this dashboard started (persisted "
                    f"workers_rejected); still held by: {self._rejection_reasons(monero_down, tari_down)}."
                )
            if self.workers_rejected and (self.container_snapshot.get(container) or {}).get(
                "running"
            ):
                if not self._restop_logged:
                    self._restop_logged = True
                    logger.warning(
                        f"{container} was found running while workers are rejected — stopping it again."
                    )
                if await self.docker_control.stop(container, quiet=True):
                    self._restop_logged = False
            if not self.workers_rejected:
                if not self._stop_logged:
                    self._stop_logged = True
                    logger.warning(
                        f"Mining work is not valid ({self._rejection_reasons(monero_down, tari_down)}) — "
                        f"stopping {container} so workers fail over to their backup pools."
                    )
                if await self.docker_control.stop(container):
                    self.workers_rejected = True
                    self._stop_logged = False
                    self._rejected_at = time.monotonic()
            return

        self._stop_logged = False
        monero_health = self.monero_pool_health if self.monero_backups.nodes else self.monero_health
        recovered = (
            monero_health.healthy
            and (not _runtime().TARI_REQUIRED or self.tari_health.healthy)
            and not self.mining_guard.holding
        )
        if not self.workers_rejected:
            return
        if not recovered:
            blockers = self._readmit_blockers()
            if blockers != self._readmit_wait:
                self._readmit_wait = blockers
                logger.info(f"{container} stays stopped: {blockers}")
            return
        if await self.docker_control.start(container):
            self.workers_rejected = False
            since = self._rejected_at
            self._rejected_at = None
            self._readmit_wait = None
            self._start_failed = False
            elapsed = (
                f"{int(time.monotonic() - since)}s after it was stopped"
                if since is not None
                else "after a stop that predates this dashboard process"
            )
            logger.info(
                f"Required nodes recovered — started {container} to readmit workers, {elapsed}."
            )
        elif not self._start_failed:
            self._start_failed = True
            logger.warning(f"Readmitting workers failed: {container} did not start; retrying.")

    async def _stop_gate_containers(self, quiet):
        """Stop every ``SYNC_GATE_CONTAINERS`` container; shared by the #35 sync gate and the
        #490 fail-closed gate, the two holds that stop the same container set."""
        for container in _runtime().SYNC_GATE_CONTAINERS:
            await self.docker_control.stop(container, quiet=quiet)

    async def _start_gate_containers(self, hold_proxy=False):
        """Start every ``SYNC_GATE_CONTAINERS`` container; True only if every start succeeded."""
        ok = True
        for container in _runtime().SYNC_GATE_CONTAINERS:
            if hold_proxy and container == _runtime().REJECT_WORKERS_CONTAINER:
                continue
            ok = (await self.docker_control.start(container)) and ok
        return ok

    async def _apply_sync_gate(self, gate_satisfied):
        """
        Hold p2pool + xmrig-proxy stopped until the required chain(s) have fully synced once,
        then start them (Issue #35). Keeps p2pool from flooding Tari's logs with merge-mining
        junk during the long initial sync, when it can't usefully mine anyway.

        `gate_satisfied` is True once monerod is synced AND Tari is synced-or-non-blocking — so
        a non-blocking Tari (dashboard.tari_required:false) releases the miner as soon as
        monerod is ready and lets Tari finish in the background.

        One-way latch: once released we never re-hold, so this can't fight #31 (a transient
        node-down later stops only xmrig-proxy and keeps p2pool on the sidechain — that's #31's
        job, gated behind `miner_released` by the caller). While holding we re-assert the stop
        every cycle (quietly), so a `docker compose up` mid-sync — which would restart the held
        containers — is undone within a cycle.

        `gate_satisfied` must be derived from the *raw* per-node sync signals (RPC/gRPC), not
        the network-height UI override: that override is fed by p2pool's own stats file, so
        while p2pool is held it would read 0 and falsely report Monero as syncing forever.
        """
        if self.miner_released:
            return

        if gate_satisfied:
            if await self._start_gate_containers():
                self.miner_released = True
                # The release is now earned on the chains this machine dials; the marker (a restore's
                # or an apply's node change) has done its job.
                try:
                    os.remove(_runtime().SYNC_GATE_RESET_PATH)
                except FileNotFoundError:
                    pass
                except OSError as e:
                    logger.warning(
                        f"Could not remove the sync-gate marker (restore or node change): {e}"
                    )
                self.miner_held = False
                logger.info(
                    f"Required chain(s) synced — starting {', '.join(_runtime().SYNC_GATE_CONTAINERS)}; mining can begin."
                )
            # On a partial-start failure leave the latch closed so the next cycle retries.
            return

        # Still syncing: keep the miner held. Log the human-facing notice only on the first
        # cycle of a hold; the per-cycle re-assert stops are quiet to avoid flooding the log.
        await self._stop_gate_containers(quiet=self.miner_held)
        if not self.miner_held:
            self.miner_held = True
            logger.info(
                f"Required chain(s) still syncing — holding {', '.join(_runtime().SYNC_GATE_CONTAINERS)} "
                f"until synced."
            )

    async def _apply_fail_closed_gate(self, unrecoverable):
        """
        Opt-in (`dashboard.fail_closed`, default False) miner hold on an UNRECOVERABLE health
        failure (#490) — reuses the #35 sync gate's own mechanism (stop/start
        ``SYNC_GATE_CONTAINERS`` through ``docker_control``) rather than a new hold path.

        "Unrecoverable" is scoped narrowly by the caller to genuine, non-transient failures: a DB
        whose auto-heal rebuild itself failed (``StateManager.is_db_unrecoverable``), or the
        dashboard container itself crash-looping / stuck unhealthy past the #337 debounce
        (``AlertService.containers.is_confirmed_bad("dashboard")`` — a debounce-CONFIRMED verdict,
        never a first-sighting seed). A transient write blip, a slow query, a single failed
        external fetch, or a container merely reported unhealthy on one poll is never
        "unrecoverable" — those already alert (#131/#337) and must never gate; a false positive
        here idles the fleet and costs revenue.

        Unlike the sync gate's one-way latch, this re-checks every cycle and releases once
        ``unrecoverable`` clears — the failures it watches (disk full, a crash-looping container)
        are the kind an operator fixes without a full stack restart, and the miner should resume
        on its own once they do. Only engages once the sync gate has actually released the miner;
        holding before that is already #35's job.

        Default False is alert-only: `dashboard.fail_closed` off means these same signals keep
        alerting (unchanged) but this method is a no-op, so a cosmetic dashboard fault never idles
        the fleet — the mining datapath (xmrig-proxy -> p2pool -> monerod) is independent of the
        dashboard by design.
        """
        if not _runtime().DASHBOARD_FAIL_CLOSED or not self.miner_released:
            return

        if unrecoverable:
            await self._stop_gate_containers(quiet=self.fail_closed_held)
            if not self.fail_closed_held:
                self.fail_closed_held = True
                logger.error(
                    f"Unrecoverable health failure with dashboard.fail_closed enabled — holding "
                    f"{', '.join(_runtime().SYNC_GATE_CONTAINERS)} until it clears."
                )
            return

        hold_proxy = self.workers_rejected or bool(self.mining_guard.active)
        if self.fail_closed_held and await self._start_gate_containers(hold_proxy):
            self.fail_closed_held = False
            logger.info(
                f"Unrecoverable health failure cleared; {_runtime().REJECT_WORKERS_CONTAINER} stays "
                "stopped until workers are readmitted."
                if hold_proxy
                else f"Unrecoverable health failure cleared — starting "
                f"{', '.join(_runtime().SYNC_GATE_CONTAINERS)}; mining can resume."
            )
