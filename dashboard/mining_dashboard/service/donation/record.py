import hashlib
import json
import logging
import sys
import time

KEY = "donation_state"
STATUSES = ("idle", "donating", "fallback", "reduced")
MAX_PERCENT = 10.0

_DOMAINS = {
    "debt_seconds": (False, sys.float_info.max),
    "last_slice_ts": (True, sys.float_info.max),
    "endpoint_down_since": (True, sys.float_info.max),
    "slice_ends_at": (True, sys.float_info.max),
    "reduced_percent": (True, MAX_PERCENT),
}

_logger = logging.getLogger(__name__)
_last_warned = None


def default_record() -> dict:
    return {
        "debt_seconds": 0.0,
        "last_slice_ts": None,
        "status": "idle",
        "endpoint_down_since": None,
        "slice_ends_at": None,
        "reduced_percent": None,
    }


def in_range(value, low, high) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and low <= value <= high


def normalize(data) -> dict:
    if not isinstance(data, dict):
        raise ValueError("donation record must be an object")
    record = default_record()
    for field, (nullable, high) in _DOMAINS.items():
        if field not in data:
            continue
        value = data[field]
        if value is None and nullable:
            record[field] = None
        elif in_range(value, 0, high):
            record[field] = float(value)
        else:
            raise ValueError(f"donation record {field} is out of range")
    if "status" in data:
        if data["status"] not in STATUSES:
            raise ValueError("donation record status is unknown")
        record["status"] = data["status"]
    return record


def load_record(state_mgr) -> dict:
    global _last_warned
    raw = state_mgr.get_kv(KEY)
    if raw is None:
        return default_record()
    try:
        record = normalize(json.loads(raw))
    except (TypeError, ValueError, RecursionError):
        fingerprint = hashlib.sha256(str(raw).encode("utf-8", "replace")).digest()
        if fingerprint != _last_warned:
            _last_warned = fingerprint
            _logger.warning("donation: stored state is unreadable, using defaults")
        return default_record()
    _last_warned = None
    return record


def save_record(state_mgr, record: dict) -> None:
    state_mgr.set_kv(KEY, json.dumps(normalize(record), allow_nan=False))


def minutes_today(rows, cycle_seconds: float, now: float | None = None) -> float:
    now = time.time() if now is None else now
    midnight = now - now % 86400
    fractions = (
        r.get("routed_fraction")
        for r in rows
        if r.get("ok") and in_range(r.get("ts"), midnight, now)
    )
    return round(sum(f for f in fractions if in_range(f, 0, 1)) * cycle_seconds / 60, 1)
