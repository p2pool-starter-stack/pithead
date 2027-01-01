from mining_dashboard.config.config import (
    DONATION_TOR_ENABLED,
    MONERO_WALLET_ADDRESS,
    P2POOL_URL,
    XVB_DONOR_ID,
    XVB_POOL_URL,
    XVB_TOR_ENABLED,
    XVB_TOR_SOCKS5,
)

PROJECT_LABEL = "pithead-project"


def build_project_pool(destination, tor_enabled=None):
    if tor_enabled is None:
        tor_enabled = DONATION_TOR_ENABLED
    pool = {
        "url": destination["endpoint"],
        "user": PROJECT_LABEL,
        "pass": "x",
        "coin": "monero",
    }
    if destination.get("kind") == "clearnet":
        pool["tls"] = True
        pool["tls-fingerprint"] = destination["tls_fingerprint"].lower()
    if tor_enabled:
        pool["socks5"] = XVB_TOR_SOCKS5
    return pool


def build_pools(
    mode,
    destination=None,
    *,
    donation_enabled=False,
    donation_percent=0.0,
    xvb_tor_enabled=None,
    xvb_tor_socks5=None,
    p2pool_url=None,
    p2pool_user=None,
    xvb_url=None,
    xvb_user=None,
):
    if xvb_tor_enabled is None:
        xvb_tor_enabled = XVB_TOR_ENABLED
    if xvb_tor_socks5 is None:
        xvb_tor_socks5 = XVB_TOR_SOCKS5
    p2pool_pool = {
        "url": p2pool_url or P2POOL_URL,
        "user": p2pool_user or MONERO_WALLET_ADDRESS,
        "pass": "x",
        "coin": "monero",
    }
    xvb_pool = {
        "url": xvb_url or XVB_POOL_URL,
        "user": xvb_user or XVB_DONOR_ID,
        "pass": "x",
        "coin": "monero",
    }
    if xvb_tor_enabled:
        xvb_pool["socks5"] = xvb_tor_socks5
    project_pool = None
    if (
        destination
        and destination.get("available")
        and donation_enabled
        and 0.1 <= donation_percent <= 10
    ):
        project_pool = build_project_pool(destination)
    if mode == "PROJECT" and project_pool is not None:
        pools = [
            {**project_pool, "enabled": True},
            {**p2pool_pool, "enabled": False},
            {**xvb_pool, "enabled": False},
        ]
    elif mode in ("P2POOL", "PROJECT"):
        pools = [{**p2pool_pool, "enabled": True}, {**xvb_pool, "enabled": False}]
        if project_pool is not None:
            pools.append({**project_pool, "enabled": False})
    else:
        pools = [{**xvb_pool, "enabled": True}, {**p2pool_pool, "enabled": False}]
        if project_pool is not None:
            pools.append({**project_pool, "enabled": False})
    return pools
