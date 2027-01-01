from mining_dashboard.config import config
from mining_dashboard.service.donation.record import in_range

MONTH_SECONDS = 30 * 86400


def _donated_fraction(rows, cycle_seconds: float) -> float:
    fractions = (r.get("routed_fraction") for r in rows if r.get("ok"))
    return sum(f for f in fractions if in_range(f, 0, 1)) * cycle_seconds / MONTH_SECONDS


def _payouts_cover_the_month(confirmed: dict) -> bool:
    return (
        confirmed.get("enabled") is True
        and confirmed.get("reachable") is True
        and confirmed.get("address_match") is not False
        and (confirmed.get("tracking") or {}).get("complete") is not False
        and (confirmed.get("partial") or {}).get("30d") is False
    )


def build_estimate(percent, data, p2pool_hr, earnings, rows, cycle_seconds, now) -> dict:
    sampled = data.get("timestamp") or 0
    block = (data.get("network") or {}).get("timestamp") or 0
    unknown = {"basis": "unknown", "xmr_month": None, "as_of": max(sampled, block)}
    if now - sampled > config.XVB_STATS_STALE_AFTER_S:
        return unknown
    confirmed = earnings.get("confirmed") or {}
    donated = _donated_fraction(rows, cycle_seconds)
    if _payouts_cover_the_month(confirmed) and confirmed.get("n_30d") and donated < 1:
        return {
            "basis": "payouts",
            "xmr_month": percent / 100 * confirmed["xmr_30d"] / (1 - donated),
            "as_of": max(sampled, confirmed["last_ts"]),
        }
    coeff_day = earnings.get("coeff_day") or 0
    if now - block > config.XVB_STATS_STALE_AFTER_S or coeff_day <= 0 or p2pool_hr <= 0:
        return unknown
    return {**unknown, "basis": "model", "xmr_month": percent / 100 * p2pool_hr * coeff_day * 30}
