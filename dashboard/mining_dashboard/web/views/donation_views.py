import time

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.donation.record import load_record, minutes_today
from mining_dashboard.web.views.series_views import _gauge_series


def build_donation(state_mgr, now=None, destination=None):
    destination = load_destination() if destination is None else destination
    if not destination.get("available"):
        return {"available": False}
    now = time.time() if now is None else now
    enabled = bool(config.DONATION_ENABLED)
    record = load_record(state_mgr)
    status = record["status"] if enabled else "off"
    since = now - now % 86400
    rows = state_mgr.get_donation_history(since)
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
        "minutes_today": minutes_today(rows, config.XVB_TIME_ALGO_MS / 1000, now),
        "slice_ends_at": record["slice_ends_at"] if status == "donating" else None,
        "reduced_percent": record["reduced_percent"] if status == "reduced" else None,
        "endpoint_down_since": record["endpoint_down_since"] if status == "fallback" else None,
        "estimate": None,
    }


def build_donation_history(rows, range_arg, window=None):
    return _gauge_series(rows, range_arg, window, ("routed_fraction", "ok"))
