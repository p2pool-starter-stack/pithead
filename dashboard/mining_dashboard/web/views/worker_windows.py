from mining_dashboard.helper.utils import format_hashrate
from mining_dashboard.service.mining_verdict import mines_elsewhere


def verdict_here(worker):
    return (worker.get("mining") or {}).get("state") == "mining_here"


def rig_figure(worker):
    return worker.get("status") == "online" and verdict_here(worker)


def window_cell(worker, rig_key, proxy_key, rig_label, proxy_label, prefer_rig):
    rig = worker.get(rig_key)
    proxy = worker.get(proxy_key) or 0
    mines_here = rig_figure(worker)
    if rig is not None and mines_here and (prefer_rig or proxy <= 0):
        value, title = rig, f"Rig's own {rig_label} reading"
    elif proxy > 0:
        value, title = proxy, f"Proxy {proxy_label} reading"
    elif worker.get("status") != "online":
        value, title = None, "Worker is offline"
    else:
        value, title = None, f"No usable {proxy_label} reading yet"
    if value is not None and worker.get("status") != "online":
        title = f"Worker is offline; last {title.lower()}"
    if rig is not None and not verdict_here(worker):
        title += f"; rig reports {format_hashrate(rig)} but is not confirmed mining here"
    return value, "—" if value is None else format_hashrate(value), title


def merged_rates(worker):
    if worker.get("status") != "online" or mines_elsewhere(worker):
        return None, None
    rig = worker.get("telemetry_h60") if verdict_here(worker) else None
    proxy_1m = worker.get("h60") or 0
    proxy_10m = worker.get("h15") or 0
    if rig is not None and rig > 0:
        one = rig
    elif proxy_1m > 0:
        one = proxy_1m
    else:
        one = 0 if rig == 0 else None
    return one, proxy_10m if proxy_10m > 0 else one


def fleet_rate(workers):
    counted = [w for w in workers if w.get("status") == "online" and not mines_elsewhere(w)]
    rates = [rate for w in counted if (rate := merged_rates(w)[1]) is not None]
    return sum(rates) if rates or not counted else None


def worker_windows(worker):
    rate_1m, rate_10m = merged_rates(worker)
    out = {"rate_1m": rate_1m, "rate_10m": rate_10m}
    for key, rig_key, rig_label, proxy_label, prefer_rig in (
        ("h60", "telemetry_h60", "60s", "1m", True),
        ("h15", "telemetry_h15", "15m", "10m", False),
    ):
        value, text, title = window_cell(worker, rig_key, key, rig_label, proxy_label, prefer_rig)
        out.update({key: value, f"{key}_str": text, f"{key}_title": title})
    return out
