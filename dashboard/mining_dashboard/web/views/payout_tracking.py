import ipaddress

from mining_dashboard.config import config
from mining_dashboard.service.payout_identity import configured_wallet_id

_LOCAL_SUFFIXES = (".localhost", ".local", ".lan", ".internal", ".home.arpa")
_CGNAT = ipaddress.ip_network("100.64.0.0/10")


def _off_tor(host: str) -> bool:
    name = host.lower().rstrip(".")
    try:
        addr = ipaddress.ip_address(name)
    except ValueError:
        return "." not in name or name.endswith(_LOCAL_SUFFIXES)
    return addr.is_private or addr in _CGNAT


def unavailable_reason(chain: str, summary: dict) -> str | None:
    if summary.get("enabled") is not True:
        if chain == "tari":
            return "no_view_key" if config.TARI_MODE == "local" else "node_mode_unsupported"
        refused = (
            config.PITHEAD_PROFILE == "privacy"
            and not config.monero_is_local()
            and _off_tor(config.MONERO_NODE_HOST)
        )
        return "privacy_profile_refused" if refused else "no_view_key"
    if summary.get("address_match") is False:
        return "address_mismatch"
    if (
        summary.get("reachable") is not True
        or summary.get("down") is True
        or (summary.get("tracking") or {}).get("complete") is False
    ):
        return "wallet_unavailable"
    return None


def add_tracking_details(earnings: dict, state_mgr) -> None:
    for chain, key, enabled in (
        ("monero", "confirmed", config.PAYOUT_CONFIRM_ENABLED),
        ("tari", "tari_confirmed", config.TARI_PAYOUT_CONFIRM_ENABLED),
    ):
        summary = earnings[key]
        if enabled:
            summary["unattributed_count"] = state_mgr.count_unattributed_payouts(
                chain, configured_wallet_id(chain)
            )
        summary["tracking_unavailable_reason"] = unavailable_reason(chain, summary)
