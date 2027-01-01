import sys

from mining_dashboard.client.rigforge_freshness import feed_stale
from mining_dashboard.helper.utils import effective_hashrate
from mining_dashboard.service.mining_verdict import mines_elsewhere


def is_rate(value):
    return type(value) in (int, float) and 0 <= value <= sys.float_info.max


def _connections(worker):
    return worker.get("connections", 1)


def give_reading_to_its_miner(candidates):
    connected = [(w, reading) for w, reading in candidates if _connections(w)]
    if not connected:
        return
    w, reading = min(connected, key=lambda c: abs(effective_hashrate(c[0]) - c[1]))
    if _connections(w) == 1:
        w["telemetry_live"] = reading


def power_report(worker):
    return worker.get("rigforge") or worker.get("shared_report") or {}


def repeated_power_rows(workers):
    by_api = {}
    for w in workers:
        rf = power_report(w)
        watts = (rf.get("power") or {}).get("watts")
        if rf.get("miner_api") and not feed_stale(rf) and is_rate(watts) and watts > 0:
            by_api.setdefault(rf["miner_api"], []).append(w)
    repeated = set()
    for rows in by_api.values():
        owner = min(rows, key=lambda w: (not _connections(w), w.get("status") != "online"))
        repeated.update(id(w) for w in rows if w is not owner)
    return repeated


def _live_rate(worker):
    if worker.get("telemetry_live") is not None:
        return worker["telemetry_live"]
    last_minute = worker.get("h60") or 0
    return last_minute or (effective_hashrate(worker) if _connections(worker) else 0)


def live_total(workers):
    here = [w for w in workers if w.get("status") == "online" and not mines_elsewhere(w)]
    read = {w.get("ip") for w in here if w.get("telemetry_live") is not None}
    return sum(_live_rate(w) for w in here if _connections(w) or w.get("ip") not in read)
