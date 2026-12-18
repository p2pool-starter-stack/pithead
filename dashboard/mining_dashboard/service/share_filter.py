import statistics
import time

LOW_DIFFICULTY_SHARE_FRACTION = 0.1
SHARE_DIFFICULTY_LOOKBACK_SEC = 86400


def share_difficulty_plausible(difficulty, shares, now):
    cutoff = now - SHARE_DIFFICULTY_LOOKBACK_SEC
    recent = [
        s["difficulty"]
        for s in shares
        if s.get("ts", 0) >= cutoff and (s.get("difficulty") or 0) > 0
    ]
    if not recent or not difficulty or difficulty <= 0:
        return True
    return difficulty >= statistics.median(recent) * LOW_DIFFICULTY_SHARE_FRACTION


def add_checked(state_manager, count, ts, pool):
    difficulty = pool.get("difficulty", 0)
    if share_difficulty_plausible(difficulty, state_manager.get_shares(), time.time()):
        state_manager.add_shares(count, ts, difficulty)
