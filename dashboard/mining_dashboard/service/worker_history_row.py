from mining_dashboard.client.rigforge_freshness import feed_stale
from mining_dashboard.service import mining_verdict as mv

_WORKER_HISTORY_CAPTURE_SEC = 300
_WORKER_WINDOW_SEC = 600


def _worker_history_row(w, now_ts):
    rf = w.get("rigforge")
    fresh = w.get("api_ok") is True and not (rf and feed_stale(rf, now_ts))
    if fresh and mv.mines_elsewhere(w):
        return None
    windows = [w.get(f"telemetry_{key}") for key in ("h15", "h60", "h10")]
    rig = [reading for reading in windows if reading is not None]
    source, readings = ("rig", rig) if fresh and rig else ("proxy", [w.get("h15"), w.get("h60")])
    rate = next((reading for reading in readings if reading), 0)
    if not rate and (source == "proxy" or (w.get("uptime") or 0) < _WORKER_WINDOW_SEC):
        return None
    return {
        "ts": now_ts,
        "name": w.get("name", ""),
        "h15": w.get("h15", 0) or 0,
        "accepted": w.get("accepted", 0) or 0,
        "rejected": w.get("rejected", 0) or 0,
        "rate": rate,
        "source": source,
    }
