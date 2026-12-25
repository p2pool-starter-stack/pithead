import math
import time

from mining_dashboard.helper.time_rows import window_rows

LOW_DIFFICULTY_SHARE_FRACTION = 0.1
SHARE_DIFFICULTY_LOOKBACK_SEC = 86400
KNOWN_SIDECHAINS = frozenset({"Main", "Mini", "Nano"})
BASELINE_CHAIN_KEY = "share_baseline_chain"
BASELINE_SINCE_KEY = "share_baseline_since"


def usable_difficulty(value):
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    value = float(value)
    return value if math.isfinite(value) and value > 0 else None


def on_bootstrap_chain(pool):
    height, window = pool.get("sidechain_height"), pool.get("pplns_window")
    if type(height) is not int or type(window) is not int or window <= 0:
        return None
    return 0 <= height < window


class BootstrapGate:
    def __init__(self):
        self.on_bootstrap = False

    def admits(self, pool):
        before = self.on_bootstrap
        view = on_bootstrap_chain(pool)
        if view is not None:
            self.on_bootstrap = view
        return not (before or self.on_bootstrap)


def work_weighted_median(difficulties):
    ordered = sorted(difficulties)
    half = sum(ordered) / 2
    running = 0.0
    for value in ordered:
        running += value
        if running >= half:
            return value
    return ordered[-1]


def share_difficulty_plausible(difficulty, shares, now, since=0.0):
    current = usable_difficulty(difficulty)
    if current is None:
        return True
    cutoff = max(now - SHARE_DIFFICULTY_LOOKBACK_SEC, since)
    recent = [
        d
        for s in window_rows(shares, "ts", cutoff)
        if (usable_difficulty(s.get("ts")) or 0) >= cutoff
        and (d := usable_difficulty(s.get("difficulty"))) is not None
    ]
    if not recent:
        return True
    return current >= work_weighted_median(recent) * LOW_DIFFICULTY_SHARE_FRACTION


def _stored_since(state_manager):
    try:
        return float(state_manager.get_kv(BASELINE_SINCE_KEY) or 0.0)
    except (TypeError, ValueError):
        return 0.0


def baseline_since(state_manager, chain, first_ts):
    if chain not in KNOWN_SIDECHAINS:
        return _stored_since(state_manager)
    stored = state_manager.get_kv(BASELINE_CHAIN_KEY)
    if stored == chain:
        return _stored_since(state_manager)
    since = first_ts if stored else 0.0
    state_manager.set_kv(BASELINE_CHAIN_KEY, chain)
    state_manager.set_kv(BASELINE_SINCE_KEY, since)
    return since


def add_checked(state_manager, count, ts, p2pool_stats):
    pool = p2pool_stats.get("pool") or {}
    chain = (p2pool_stats.get("p2p") or {}).get("type")
    difficulty = usable_difficulty(pool.get("difficulty"))
    first_ts = ts - 0.001 * count
    since = baseline_since(state_manager, chain, first_ts)
    if share_difficulty_plausible(difficulty, state_manager.get_shares(), time.time(), since):
        state_manager.add_shares(count, ts, difficulty or 0.0)
