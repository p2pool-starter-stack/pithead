import asyncio
import logging
import time

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.donation.planner import MAX_DEBT_CYCLES, plan_cycle
from mining_dashboard.service.donation.record import load_record, save_record
from mining_dashboard.service.xvb.pplns_window import pplns_window_terms

logger = logging.getLogger("AlgoService")

TICK_SEC = 30


def donation_route(destination, tor_enabled):
    if destination.get("kind") == "onion":
        return "tor" if tor_enabled else "unreachable"
    return "tor" if tor_enabled else "direct"


def _workers_rejected(algo):
    return bool(getattr(algo.data_service, "workers_rejected", False))


async def _save(algo, record):
    await asyncio.to_thread(save_record, algo.state_manager, record)


async def _load(algo):
    return await asyncio.to_thread(load_record, algo.state_manager)


async def _history(algo, ts, routed_fraction, mode, ok):
    await asyncio.to_thread(
        algo.state_manager.add_donation_history,
        float(ts),
        float(routed_fraction),
        str(mode),
        bool(ok),
    )


async def _fallback(algo, clock, decision, reason):
    logger.info("donation: %s; running the %s cycle without a project slice", reason, decision)
    record = await _load(algo)
    record["status"] = "fallback"
    if record.get("endpoint_down_since") is None:
        record["endpoint_down_since"] = float(clock())
    await _save(algo, record)
    await _history(algo, clock(), 0.0, decision, False)
    return False


async def _abandon(algo, clock, mode, reason):
    logger.warning("donation: %s; cycle abandoned, debt kept", reason)
    await _history(algo, clock(), 0.0, mode, False)
    await asyncio.sleep(TICK_SEC)
    return True


async def _run_slice(algo, duration_sec):
    elapsed = 0.0
    while elapsed < duration_sec and not _workers_rejected(algo):
        tick = min(TICK_SEC, duration_sec - elapsed)
        await asyncio.sleep(tick)
        elapsed += tick
    return elapsed


async def run_donation_cycle(
    algo,
    *,
    current_hr,
    stable_hr,
    p2pool_stats,
    p2p_stats,
    xvb_stats,
    shares,
    decision,
    xvb_ms,
    clock=time.time,
) -> bool:
    if not (config.DONATION_ENABLED and 0.1 <= config.DONATION_PERCENT <= 10):
        return False
    destination = load_destination()
    if not destination.get("available"):
        return await _fallback(
            algo, clock, decision, f"endpoint unavailable ({destination.get('reason', '')})"
        )
    route = donation_route(destination, config.DONATION_TOR_ENABLED)
    if route == "unreachable":
        return await _fallback(
            algo, clock, decision, "onion endpoint unreachable while donation.tor is false"
        )
    _, _, window_duration = pplns_window_terms(p2pool_stats, p2p_stats)
    max_fraction = algo._max_donation_fraction(current_hr, window_duration, p2pool_stats)
    record = await _load(algo)
    debt_ms = int(round(record["debt_seconds"] * 1000))
    percent = float(config.DONATION_PERCENT)
    try:
        segments, _ = plan_cycle(xvb_ms, debt_ms, percent, float(max_fraction))
    except ValueError as exc:
        return await _fallback(algo, clock, decision, f"planner refused cycle ({exc})")
    project_ms = dict(segments).get("project", 0)
    logger.info(
        "donation: cycle percent=%.3g route=%s estimate=%.2f min per cycle segments=%s",
        percent,
        route,
        percent / 100 * config.XVB_TIME_ALGO_MS / 60000,
        segments,
    )
    started = clock()
    completed = True
    slice_ran = False
    seen_xvb = False
    for name, ms in segments:
        if _workers_rejected(algo):
            logger.info("donation: workers rejected; cycle abandoned, debt kept")
            return True
        duration_sec = ms / 1000
        if name == "xvb":
            seen_xvb = True
            if not await algo.switch_miners(
                "XVB", state_label="XVB" if len(segments) == 1 else "XVB (Split)"
            ):
                return await _abandon(algo, clock, "XVB", "switch to the XvB pool failed")
            await asyncio.sleep(duration_sec)
        elif name == "p2pool":
            if not await algo.switch_miners(
                "P2POOL", state_label="P2POOL" if len(segments) == 1 else "P2POOL (Split)"
            ):
                return await _abandon(algo, clock, "P2POOL", "switch to the P2Pool pool failed")
            completed = await algo._smart_sleep(
                duration_sec, held_decision="SPLIT" if seen_xvb else "P2POOL"
            )
            if not completed:
                break
        else:
            if not await algo.switch_miners("PROJECT", state_label="PROJECT"):
                return await _abandon(algo, clock, "PROJECT", "switch to the project pool failed")
            record["status"] = "donating"
            record["slice_ends_at"] = float(clock()) + duration_sec
            record["last_slice_ts"] = float(clock())
            await _save(algo, record)
            logger.info("donation: slice start for %.0fs route=%s", duration_sec, route)
            delivered_sec = await _run_slice(algo, duration_sec)
            if delivered_sec == 0:
                logger.info("donation: workers rejected before the slice ran; debt kept")
                record["status"] = "idle"
                record["slice_ends_at"] = None
                await _save(algo, record)
                return True
            slice_ran = True
            project_ms = round(delivered_sec * 1000)
            if delivered_sec < duration_sec:
                logger.info("donation: workers rejected; slice cut short")
            logger.info("donation: slice end after %.0fs", delivered_sec)
            record["slice_ends_at"] = None
            await _save(algo, record)
    if not slice_ran and _workers_rejected(algo):
        logger.info("donation: workers rejected; cycle abandoned, debt kept")
        return True
    if completed:
        accrued_ms = debt_ms + percent / 100 * config.XVB_TIME_ALGO_MS
        new_debt_ms = min(MAX_DEBT_CYCLES * config.XVB_TIME_ALGO_MS, accrued_ms - project_ms)
    else:
        elapsed_sec = clock() - started
        accrued_ms = debt_ms + percent / 100 * elapsed_sec * 1000
        new_debt_ms = min(MAX_DEBT_CYCLES * config.XVB_TIME_ALGO_MS, accrued_ms)
        project_ms = 0
        logger.info(
            "donation: P2Pool dwell ended early after %.0fs; re-deciding without a project slice",
            elapsed_sec,
        )
    record["debt_seconds"] = new_debt_ms / 1000
    record["slice_ends_at"] = None
    record["endpoint_down_since"] = None
    if completed and accrued_ms >= 60000 and project_ms < accrued_ms:
        record["status"] = "reduced"
        record["reduced_percent"] = percent * project_ms / accrued_ms
    else:
        record["status"] = "idle"
        record["reduced_percent"] = None
    await _save(algo, record)
    await _history(
        algo,
        clock(),
        project_ms / config.XVB_TIME_ALGO_MS,
        "PROJECT" if project_ms else decision,
        True,
    )
    return True
