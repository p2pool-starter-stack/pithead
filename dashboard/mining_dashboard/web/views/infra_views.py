"""Host, rig and node status sections for the dashboard: the ``/api/state`` blocks that describe
the machines and services the stack runs on, as opposed to its pool economics.

Split out of ``web/views/views.py`` (#1105): the host system gauges (Issue #32), the per-worker rig rows
with their RigForge release callout (#596) and reject flag (#82), the fleet energy and profit inputs
(#260, Tari revenue #520), the xmrig-proxy summary, the Tari node block and the per-chain sync
display (#1040). ``views.py`` stays the facade — ``build_state`` assembles these sections and
``web/views/worker_detail.py`` imports the two RigForge helpers from there — so the move is invisible to
consumers.

Presentation only, per Issue #61: domain values are computed in ``service/metrics.py``; this layer
formats at the edge and emits tokens the client maps to CSS, never HTML.
"""

import logging
import time

from mining_dashboard.client.rigforge_freshness import feed_stale
from mining_dashboard.config import config
from mining_dashboard.helper.utils import format_disk_size, format_duration
from mining_dashboard.service.health.update_checker import compute_update
from mining_dashboard.web.views.rigforge_views import _num
from mining_dashboard.web.views.rigforge_views import rigforge_display as _rigforge_display
from mining_dashboard.web.views.worker_windows import worker_windows

logger = logging.getLogger("WebViews")


def _shorten(addr, keep=8, threshold=16):
    """Elide a long address to ``head...tail`` for compact display; short ones pass through."""
    return addr if len(addr) <= threshold else f"{addr[:keep]}...{addr[-keep:]}"


def _usage_level(percent, threshold=80):
    """'high' once a resource gauge crosses ``threshold``, else 'ok'."""
    return "high" if percent > threshold else "ok"


# Per-worker reject flag (Issue #82). Purely presentational: flag a worker once its rejected-share
# rate crosses _REJECT_FLAG_RATE *and* it has enough rejects to not just be early-run noise, so an
# operator can spot a misbehaving rig. A worker submitting all-rejects (rate 100%) still trips the
# noise floor, so it flags as soon as the floor is reached.
_REJECT_FLAG_RATE = 0.05  # >= 5% of submitted shares rejected
_REJECT_FLAG_MIN = 3  # and at least this many rejects


def _reject_flag(accepted, rejected):
    """A ``{text, title}`` warning flag for a high per-worker reject rate, or ``None``."""
    total = accepted + rejected
    if total <= 0 or rejected < _REJECT_FLAG_MIN:
        return None
    rate = rejected / total
    if rate < _REJECT_FLAG_RATE:
        return None
    return {"text": "⚠", "title": f"High reject rate: {rate * 100:.1f}% ({rejected} rejected)"}


def build_system(data):
    """System resource metrics (CPU, RAM, Disk, HugePages) as formatted values + level tokens.

    These thresholds are purely presentational (how to colour a gauge), so they live here
    rather than in the domain metrics layer."""
    system = data.get("system", {})

    disk_usage = system.get("disk", {})
    disk_used, disk_total, disk_unit = format_disk_size(
        disk_usage.get("used_gb", 0), disk_usage.get("total_gb", 0)
    )
    disk_percent = disk_usage.get("percent", 0)
    disk_fill = "critical" if disk_percent > 90 else "warning" if disk_percent > 70 else ""

    mem_usage = system.get("memory", {})
    cpu_str = system.get("cpu_percent", "0.0%")
    try:
        cpu_val = float(cpu_str.strip("%"))
    except ValueError:
        cpu_val = 0.0

    load_raw = system.get("load", "0.00 0.00 0.00")
    load_parts = load_raw.split()
    load_avg = (
        f"1m: {load_parts[0]} 5m: {load_parts[1]} 15m: {load_parts[2]}"
        if len(load_parts) == 3
        else load_raw
    )

    hp_status, hp_class, hp_val = system.get("hugepages", ["Disabled", "status-bad", "0/0"])

    return {
        "cpu": {"percent": cpu_str, "load": load_avg, "level": _usage_level(cpu_val)},
        "mem": {
            "used": f"{mem_usage.get('used_gb', 0):.1f}",
            "total": f"{mem_usage.get('total_gb', 0):.1f}",
            "percent": mem_usage.get("percent_str", "0%"),
            "level": _usage_level(mem_usage.get("percent", 0)),
        },
        "disk": {
            "used": disk_used,
            "total": disk_total,
            "unit": disk_unit,
            "percent": disk_usage.get("percent_str", "0%"),
            "width": f"{disk_percent}%",
            "fill": disk_fill,
            "level": _usage_level(disk_percent),
        },
        "hugepages": {
            "status": hp_status,
            "value": hp_val,
            "variant": "ok" if hp_class == "status-ok" else "bad",
        },
    }


def rigforge_update_for(worker, release):
    """The per-worker RigForge new-release callout (#596): ``{available, latest, url}`` or ``None``.

    Derived at the render seam from the rig's live reported version and the fleet-wide cached
    latest release — never stored, so it can't outlive its inputs (the #664 lesson: a rig running
    X must never badge "X available"). ``compute_update`` normalizes the rig's bare ``1.11.2``
    against the release tag's ``v1.11.2``. No reported version (plain xmrig, sister API off) or no
    cached release → ``None``, an honest "unknown", not a false "up to date"."""
    if not worker or not release:
        return None
    rigforge = worker.get("rigforge") or {}
    if rigforge.get("appliance"):
        return None
    if feed_stale(rigforge):
        return None
    version = rigforge.get("version")
    if not version:
        return None
    result = compute_update(version, release.get("tag"), release.get("url"))
    if result:
        result = {**result, "kind": "rigforge"}
    return result


def appliance_update_for(worker, pithead_release):
    """The per-worker Pithead OS new-release callout for appliance rigs (#4016): ``{available,
    latest, url, kind: "os"}`` or ``None``.

    Appliance rigs carry RigForge inside their OS bundle, so their upgrade target is a Pithead
    release, derived from the rig's reported ``os_version`` and the fleet-wide cached latest
    Pithead release. A rig with no ``os_version`` has no rig-side updater and gets no callout
    here — the row's ``updater absent`` warning carries that instead. The ``kind`` lets the
    client label the callout as an OS release, not a RigForge one."""
    if not worker or not pithead_release:
        return None
    rigforge = worker.get("rigforge") or {}
    if rigforge.get("appliance") is not True:
        return None
    if feed_stale(rigforge):
        return None
    os_version = rigforge.get("os_version")
    if not os_version:
        return None
    result = compute_update(os_version, pithead_release.get("tag"), pithead_release.get("url"))
    if result:
        result = {**result, "kind": "os"}
    return result


def build_workers(workers, rigforge_release=None, pithead_release=None):
    """Worker rows as data: raw numeric fields (for client-side sorting) alongside their
    formatted display strings, plus a pool token for the badge. Online first, then by name."""
    rows = []
    sorted_workers = sorted(workers, key=lambda x: (x["status"] != "online", x["name"] or ""))
    for worker in sorted_workers:
        try:
            active_pool = worker.get("active_pool", "")
            if any(p in active_pool for p in ["3333", "37889", "37888", "37890"]):
                pool = "p2pool"
            elif any(p in active_pool for p in ["3344", "4247"]):
                pool = "xvb"
            else:
                pool = "unknown"

            uptime = worker.get("uptime", 0)
            accepted = worker.get("accepted", 0)
            rejected = worker.get("rejected", 0)
            invalid = worker.get("invalid", 0)
            rejected_str = f"{rejected:,} (+{invalid:,} inv)" if invalid else f"{rejected:,}"
            unnamed = str(worker["name"] or "").strip() in ("", "-")
            rows.append(
                {
                    "name": f"unnamed proxy worker ({worker['ip']})" if unnamed else worker["name"],
                    "unnamed": unnamed,
                    "ip": worker["ip"],
                    "ip_sort": _ip_to_sort_int(worker.get("ip", "0.0.0.0")),
                    "pool": pool,
                    "status": "online" if worker["status"] == "online" else "offline",
                    "uptime": uptime,
                    "uptime_str": format_duration(uptime),
                    **worker_windows(worker),
                    "accepted": accepted,
                    "accepted_str": f"{accepted:,}",
                    "rejected": rejected,
                    "rejected_str": rejected_str,
                    "invalid": invalid,
                    "reject_flag": _reject_flag(accepted, rejected),
                    "mining": worker.get("mining") or {"state": "unknown", "pool": None},
                    "telemetry_h10": worker.get("telemetry_h10"),
                    "telemetry_h60": worker.get("telemetry_h60"),
                    "telemetry_h15": worker.get("telemetry_h15"),
                    "api_ok": worker.get("api_ok"),
                    "adopted": worker.get("adopted"),
                    "local_miner": bool(worker.get("local_miner")),
                    "identity_change": worker.get("identity_change"),
                    "rigforge": _rigforge_display(
                        worker.get("rigforge"), worker.get("status") == "online"
                    ),
                    "rigforge_update": appliance_update_for(worker, pithead_release)
                    or rigforge_update_for(worker, rigforge_release),
                }
            )
        except Exception as e:
            logger.error(f"Error processing worker {worker.get('name', 'unknown')}: {e}")
            continue
    return rows


# --------------------------------------------------------------------------------------
# Energy & profit calculator: the server totals measured/estimated draw and publishes prices;
# the client projects kWh, cost and gross − cost over day/month/year. P2Pool and priced Tari
# earnings use the card's shared what-if hashrate. Usable current-tier XvB rewards are tempered
# by measured delivery before they reach the client. Prices are optional: configured by default,
# or from the opt-in CoinGecko-over-Tor feed, with configured prices as its fallback.
# --------------------------------------------------------------------------------------

_ENERGY_DISCLAIMER = (
    "Power draw is measured (RAPL, 15s sample) or your per-worker estimate; a worker reporting "
    "neither is excluded and the fleet total is marked incomplete. kWh and cost extrapolate the "
    "current draw at a constant rate — a naive projection, not a metered bill. Gross revenue is "
    "P2Pool XMR earnings valued at the XMR price in use (your configured price, or the live "
    "CoinGecko-over-Tor feed when dashboard.energy.price_feed is on), plus Tari merge-mining "
    "earnings when merge-mining and a Tari price are available, plus a fresh current donor-tier "
    "XvB estimate valued at the same XMR price when usable. XvB is tempered by your wallet's "
    "measured delivery when enough wins exist, else the measured delivery band's midpoint; "
    "missing or stale estimates are excluded. Net subtracts power cost and needs both an XMR "
    "price and an electricity price. Missing prices leave those figures unavailable. Partial "
    "power coverage understates cost and can overstate net. Mining payouts vary and the XvB "
    "raffle draw is random among qualifiers. Estimates, not guarantees."
)


def _worker_watts_config(name):
    """The operator's manual watts estimate for a worker name (#172 descriptor ``watts``), or None."""
    for entry in config.current_worker_endpoints():
        if entry["name"] == name:
            return entry.get("watts")
    return None


def build_energy(workers, prices=None):
    """Fleet energy inputs for the earnings card's Energy tab (Issue #260).

    Sums each worker's power draw — measured watts from the RigForge enriched feed (#235) first, else
    the operator's per-worker ``watts`` estimate (marked ``estimated``). A worker with neither is
    excluded and flips ``incomplete`` so the UI shows the total as a lower bound rather than counting
    it as zero. Fleet efficiency (H/s per watt) is the summed hashrate of the powered workers over
    their summed watts, so a worker with unknown draw skews neither number.

    Publishes the summed watts + prices; the client scales to kWh / cost / net per day·month·year
    (``computeEnergy`` in ``logic.mjs``). ``available`` is False only when no worker reports or is
    configured with any power — the card then shows nothing rather than a zero-watt fleet.

    ``prices`` is the live feed result (#520, ``state.prices`` — ``{xmr, tari, currency,
    fetched_at}`` or None). When the feed is enabled and has fetched, the live prices replace the
    static config numbers and ``price_source`` says so (with their age) — the calculator always
    states which price it's using. Until the first fetch (or with the feed off) the static config
    prices stand."""
    cfg = config.DASHBOARD_ENERGY
    live = prices if cfg["price_feed"] else None
    price_source = {
        # feed: the operator turned dashboard.energy.price_feed on; live: a fetch has landed.
        "feed": cfg["price_feed"],
        "live": bool(live),
        "age_sec": round(time.time() - live["fetched_at"]) if live else None,
    }
    xmr_price = live["xmr"] if live else cfg["xmr_price"]
    tari_price = live["tari"] if live else cfg["tari_price"]
    per_worker = []
    total_watts = 0.0
    powered_hs = 0.0
    incomplete = False
    for worker in workers:
        name = worker.get("name", "")
        rf = worker.get("rigforge") or {}
        if feed_stale(rf):
            rf = {}
        power = rf.get("power") or {}
        watts = _num(power.get("watts"))
        estimated = False
        if watts is None or watts <= 0:
            cfg_watts = _worker_watts_config(name)
            watts = cfg_watts if (cfg_watts and cfg_watts > 0) else None
            estimated = watts is not None
        hs = _num(worker.get("h60")) or 0.0
        if watts is None:
            incomplete = True
            per_worker.append(
                {"name": name, "watts": None, "estimated": False, "hs": hs, "hs_per_watt": None}
            )
            continue
        total_watts += watts
        powered_hs += hs
        per_worker.append(
            {
                "name": name,
                "watts": round(watts, 1),
                "estimated": estimated,
                "hs": hs,
                "hs_per_watt": round(hs / watts, 2) if watts > 0 else None,
            }
        )
    have_power = total_watts > 0
    return {
        "available": have_power,
        "total_watts": round(total_watts, 1) if have_power else None,
        "hs_per_watt": round(powered_hs / total_watts, 2) if have_power else None,
        "incomplete": incomplete,
        "cost_per_kwh": cfg["cost_per_kwh"],
        "xmr_price": xmr_price,
        "tari_price": tari_price,
        "currency": cfg["currency"],
        "price_source": price_source,
        "per_worker": per_worker,
        "disclaimer": _ENERGY_DISCLAIMER,
    }


def build_proxy_summary(data):
    """Pool-wide share-health totals from the xmrig-proxy ``/summary`` (Issue #82): cumulative
    accepted/rejected/invalid/expired shares submitted to the upstream pool, the aggregate reject
    rate, and the best difficulty found. ``has_data`` is False until the proxy has been polled (no
    shares yet) so the client can hide an all-zero footer."""
    summary = data.get("proxy_summary", {}) or {}
    accepted = summary.get("accepted", 0) or 0
    rejected = summary.get("rejected", 0) or 0
    invalid = summary.get("invalid", 0) or 0
    expired = summary.get("expired", 0) or 0
    best = summary.get("best", 0) or 0

    total = accepted + rejected
    reject_pct = (rejected / total * 100) if total > 0 else 0.0
    return {
        "accepted": f"{accepted:,}",
        "rejected": f"{rejected:,}",
        "invalid": f"{invalid:,}",
        "expired": f"{expired:,}",
        "best": f"{int(best):,}" if best else "—",
        "reject_pct": f"{reject_pct:.2f}%",
        "reject_level": _usage_level(reject_pct, threshold=_REJECT_FLAG_RATE * 100),
        "has_data": (accepted + rejected + invalid) > 0,
    }


def _ip_to_sort_int(ip) -> int:
    """Pack a dotted-quad IP into an int for client-side numeric sorting; 0 on malformed input."""
    try:
        a, b, c, d = (int(part) for part in ip.split("."))
        return (a << 24) + (b << 16) + (c << 8) + d
    except (ValueError, IndexError, AttributeError):
        return 0


def build_tari(data):
    """Tari merge-mining display values. ``status`` is plain text; the client adds the ✔ only when
    ``connected`` (the gRPC merge-mine channel is actually READY), never merely when ``active``."""
    # This is the SINGLE place the effective Tari UI status is derived — `active`, the "Waiting..."
    # fallback, and the connected-gates-the-✔ rule. A duplicate that computed the same thing and then
    # discarded it lived (dead) in data_service and was removed in #280; keep this the only source so
    # the panel can't drift or go stale (#295).
    tari_stats = data.get("tari", {})
    tari_active = tari_stats.get("active", False)
    t_addr = tari_stats.get("address", "Unknown")
    health = (data.get("tari_sync") or {}).get("health")
    status = tari_stats.get("status", "Waiting...") if tari_active else "Waiting..."
    if health and health.get("level") != "green":
        # A READY channel is not a node on the chain (#2464): the verdict's reasons and next step
        # replace the channel state, and the client prints this text as it stands.
        status = f"Not following the chain: {'; '.join(health.get('reasons') or [])}. {health.get('advice', '')}"

    return {
        "active": tari_active,
        "connected": bool(tari_stats.get("connected", False)) and tari_active,
        "status": status,
        "reward": f"{tari_stats.get('reward', 0):.2f} TARI",
        "height": str(tari_stats.get("height", 0)),
        "diff": f"{int(tari_stats.get('difficulty', 0)):,}",
        "wallet": t_addr,
        "wallet_short": _shorten(t_addr),
        # The node's chain verdict (#2464) — {level, reasons, advice, height, explorer_tip} | None.
        # `connected` only says P2Pool's gRPC channel answers; this says whether the node follows it.
        "health": health,
    }


def build_sync(metrics, monero_db_size):
    def section(sm, extra=None):
        if sm.refused:
            out = dict.fromkeys(("percent", "current", "target", "remaining"))
            out["state"] = "unavailable"
        else:
            out = {
                "state": "done" if sm.done else ("syncing" if sm.has_target else "loading"),
                "percent": sm.percent,
                "current": sm.current,
                "target": sm.target,
                "remaining": sm.remaining,
            }
        if extra:
            out.update(extra)
        return out

    mono = {"mode": metrics.monero_mode, "db_size": monero_db_size, "local": metrics.monero_local}
    tari = {"local": metrics.tari_local}
    return {"monero": section(metrics.monero, mono), "tari": section(metrics.tari, tari)}
