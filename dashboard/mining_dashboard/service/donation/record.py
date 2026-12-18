import json
import logging
import math
import time

KEY = "donation_state"
STATUSES = ("idle", "donating", "fallback", "reduced")

_logger = logging.getLogger(__name__)
_warned: set[str] = set()


def default_record() -> dict:
    return {
        "debt_seconds": 0.0,
        "last_slice_ts": None,
        "status": "idle",
        "endpoint_down_since": None,
        "slice_ends_at": None,
        "reduced_percent": None,
    }


def _number(value, default=None):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return default
    try:
        number = float(value)
    except OverflowError:
        return default
    return number if math.isfinite(number) else default


def load_record(state_mgr) -> dict:
    raw = state_mgr.get_kv(KEY)
    record = default_record()
    if raw is None:
        return record
    try:
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("not an object")
    except (TypeError, ValueError):
        if str(raw) not in _warned:
            _warned.add(str(raw))
            _logger.warning("donation: stored state is unreadable, using defaults")
        return record
    record["debt_seconds"] = _number(data.get("debt_seconds"), 0.0)
    for field in ("last_slice_ts", "endpoint_down_since", "slice_ends_at", "reduced_percent"):
        record[field] = _number(data.get(field))
    if data.get("status") in STATUSES:
        record["status"] = data["status"]
    return record


def save_record(state_mgr, record: dict) -> None:
    merged = {**default_record(), **record}
    state_mgr.set_kv(KEY, json.dumps({k: merged[k] for k in default_record()}))


def minutes_today(rows, cycle_seconds: float, now: float | None = None) -> float:
    now = time.time() if now is None else now
    midnight = now - now % 86400
    fractions = (
        _number(r.get("routed_fraction"), 0.0) for r in rows if r.get("ok") and r["ts"] >= midnight
    )
    return round(sum(f for f in fractions if 0 < f <= 1) * cycle_seconds / 60, 1)
