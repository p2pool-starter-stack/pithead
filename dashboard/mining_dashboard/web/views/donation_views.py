import time

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.donation.estimate import MONTH_SECONDS, build_estimate
from mining_dashboard.service.donation.record import load_record, minutes_today
from mining_dashboard.web.views.charts import _MAX_CHART_POINTS, _RANGE_SECONDS


def build_donation(state_mgr, now=None, destination=None, data=None, metrics=None, earnings=None):
    destination = load_destination() if destination is None else destination
    if not destination.get("available"):
        return {"available": False}
    now = time.time() if now is None else now
    enabled = bool(config.DONATION_ENABLED)
    record = load_record(state_mgr)
    status = record["status"] if enabled else "off"
    rows = state_mgr.get_donation_history(now - now % 86400, now)
    cycle_seconds = config.XVB_TIME_ALGO_MS / 1000
    return {
        "available": True,
        "enabled": enabled,
        "percent": config.DONATION_PERCENT,
        "status": status,
        "recipient": destination["recipient"],
        "address": destination["project_address"],
        "route": "tor"
        if destination["kind"] == "onion" or config.DONATION_TOR_ENABLED
        else "direct",
        "minutes_today": minutes_today(rows, cycle_seconds, now),
        "slice_ends_at": record["slice_ends_at"] if status == "donating" else None,
        "reduced_percent": record["reduced_percent"] if status == "reduced" else None,
        "endpoint_down_since": record["endpoint_down_since"] if status == "fallback" else None,
        "estimate": build_estimate(
            config.DONATION_PERCENT,
            data or {},
            getattr(metrics, "p2pool_1h", 0),
            earnings or {},
            state_mgr.get_donation_history(now - MONTH_SECONDS, now),
            cycle_seconds,
            now,
        ),
    }


def _bucket_means(rows, target=_MAX_CHART_POINTS):
    count = len(rows)
    if count <= target:
        return rows
    out = []
    for i in range(target):
        chunk = rows[i * count // target : (i + 1) * count // target]
        out.append(
            {
                "ts": chunk[len(chunk) // 2]["ts"],
                "routed_fraction": round(sum(r["routed_fraction"] for r in chunk) / len(chunk), 6),
                "ok": round(sum(r["ok"] for r in chunk) / len(chunk), 2),
            }
        )
    return out


def build_donation_history(state_mgr, range_arg, window=None, now=None):
    now = time.time() if now is None else now
    since, until = 0.0, now
    if window is not None:
        since, until = window[0], min(window[1], now)
    elif _RANGE_SECONDS.get(range_arg, 0) > 0:
        since = now - _RANGE_SECONDS[range_arg]
    return [
        {"x": int(r["ts"] * 1000), "routed_fraction": r["routed_fraction"], "ok": r["ok"]}
        for r in _bucket_means(state_mgr.get_donation_history(since, until))
    ]
