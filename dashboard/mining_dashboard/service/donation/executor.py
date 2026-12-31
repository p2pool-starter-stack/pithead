import asyncio
import logging
import time

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.donation.planner import plan_cycle
from mining_dashboard.service.donation.record import load_record, save_record
from mining_dashboard.service.xvb.pplns_window import pplns_window_terms

logger = logging.getLogger("AlgoService")


def donation_route(destination, tor_enabled):
    if destination.get("kind") == "onion":
        return "tor" if tor_enabled else "unreachable"
    return "tor" if tor_enabled else "direct"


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


async def _fallback(algo, clock):
    record = await _load(algo)
    record["status"] = "fallback"
    if record.get("endpoint_down_since") is None:
        record["endpoint_down_since"] = float(clock())
    await _save(algo, record)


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
        logger.info(
            "donation: endpoint unavailable (%s); falling back to P2Pool",
            destination.get("reason", ""),
        )
        await _fallback(algo, clock)
        await _history(algo, clock(), 0.0, "P2POOL", False)
        return False
    if donation_route(destination, config.DONATION_TOR_ENABLED) == "unreachable":
        logger.info(
            "donation: onion endpoint unreachable while donation.tor is false; falling back to P2Pool"
        )
        await _fallback(algo, clock)
        await _history(algo, clock(), 0.0, "P2POOL", False)
        return False
    _, _, window_duration = pplns_window_terms(p2pool_stats, p2p_stats)
    max_fraction = algo._max_donation_fraction(current_hr, window_duration, p2pool_stats)
    record = await _load(algo)
    debt_ms = int(round(record["debt_seconds"] * 1000))
    try:
        segments, new_debt_ms = plan_cycle(
            xvb_ms, debt_ms, float(config.DONATION_PERCENT), float(max_fraction)
        )
    except ValueError as exc:
        logger.info("donation: planner refused cycle (%s); falling back to P2Pool", exc)
        await _fallback(algo, clock)
        await _history(algo, clock(), 0.0, "P2POOL", False)
        return False
    percent = float(config.DONATION_PERCENT)
    project_ms = dict(segments).get("project", 0)
    logger.info(
        "donation: cycle percent=%.3g route=%s estimate=%.2f min per cycle segments=%s",
        percent,
        donation_route(destination, config.DONATION_TOR_ENABLED),
        percent / 100 * config.XVB_TIME_ALGO_MS / 60000,
        segments,
    )
    seen_xvb = False
    for name, ms in segments:
        duration_sec = ms / 1000
        if name == "xvb":
            seen_xvb = True
            await algo.switch_miners(
                "XVB", state_label="XVB" if len(segments) == 1 else "XVB (Split)"
            )
            await asyncio.sleep(duration_sec)
        elif name == "p2pool":
            await algo.switch_miners(
                "P2POOL", state_label="P2POOL" if len(segments) == 1 else "P2POOL (Split)"
            )
            await algo._smart_sleep(duration_sec, held_decision="SPLIT" if seen_xvb else "P2POOL")
        elif name == "project":
            record["status"] = "donating"
            record["slice_ends_at"] = float(clock()) + duration_sec
            record["last_slice_ts"] = float(clock())
            await _save(algo, record)
            logger.info(
                "donation: slice start for %.0fs route=%s",
                duration_sec,
                donation_route(destination, config.DONATION_TOR_ENABLED),
            )
            await algo.switch_miners("PROJECT", state_label="PROJECT")
            await asyncio.sleep(duration_sec)
            logger.info("donation: slice end after %.0fs", duration_sec)
            record["slice_ends_at"] = None
            await _save(algo, record)
    accrued_ms = debt_ms + percent / 100 * config.XVB_TIME_ALGO_MS
    trimmed = accrued_ms >= 60000 and project_ms < accrued_ms
    record["debt_seconds"] = new_debt_ms / 1000
    record["slice_ends_at"] = None
    record["endpoint_down_since"] = None
    if trimmed:
        record["status"] = "reduced"
        record["reduced_percent"] = project_ms * 100 / config.XVB_TIME_ALGO_MS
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
