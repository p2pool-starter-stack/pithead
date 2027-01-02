import ipaddress
import socket
from collections import Counter

from mining_dashboard.config import config
from mining_dashboard.helper.utils import detect_host_ipv4, is_ip_address

HERE = "mining_here"
LOCAL = "local"
BACKUP = "on_backup"
NOT_CONNECTED = "not_connected"
UNKNOWN = "unknown"
API_UNREACHABLE = "api_unreachable"
ELSEWHERE = (BACKUP, NOT_CONNECTED)

_UNCONFIGURED_HOST = "Unknown Host"
_LOOPBACK = ("127.0.0.1", "::1", "localhost")


def _strip_host(host):
    return str(host).strip().strip("[]").lower()


def local_stratum_hosts():
    name = socket.gethostname()
    hosts = {config.HOST_IP, detect_host_ipv4(), name, f"{name}.local", *_LOOPBACK}
    if config.STRATUM_BIND != "0.0.0.0":
        hosts.add(config.STRATUM_BIND)
    return {_strip_host(h) for h in hosts if h and h != _UNCONFIGURED_HOST}


def _split_pool(pool):
    host, sep, port = pool.rpartition(":")
    if not sep or not (port.isascii() and port.isdigit()):
        return None
    return _strip_host(host), int(port)


def _knows_own_address(local_hosts):
    return any(is_ip_address(h) and not ipaddress.ip_address(h).is_loopback for h in local_hosts)


def _is_number(value):
    return isinstance(value, int | float) and not isinstance(value, bool)


def mining_verdict(payload, local_hosts, stratum_port):
    unknown = {"state": UNKNOWN, "pool": None}
    if not isinstance(payload, dict):
        return unknown
    if payload.get("local_miner") and "api_ok" not in payload:
        return {"state": LOCAL, "pool": None}
    if not payload.get("api_ok"):
        return unknown
    conn = payload.get("connection")
    if payload.get("local_miner"):
        live = conn if isinstance(conn, dict) else {}
        uptime, pool = live.get("uptime"), live.get("pool")
        if _is_number(uptime) and uptime <= 0:
            return {"state": NOT_CONNECTED, "pool": None}
        return {
            "state": LOCAL,
            "pool": pool.strip() if isinstance(pool, str) and pool.strip() else None,
        }
    if not isinstance(conn, dict):
        return unknown
    uptime, pool = conn.get("uptime"), conn.get("pool")
    if not _is_number(uptime):
        return unknown
    if uptime <= 0:
        return {"state": NOT_CONNECTED, "pool": None}
    if not isinstance(pool, str) or not pool.strip():
        return unknown
    pool = pool.strip()
    parsed = _split_pool(pool)
    if parsed is None:
        return {"state": UNKNOWN, "pool": pool}
    host, port = parsed
    if host in local_hosts:
        return {"state": HERE if port == stratum_port else BACKUP, "pool": pool}
    foreign = is_ip_address(host) and _knows_own_address(local_hosts)
    return {"state": BACKUP if foreign else UNKNOWN, "pool": pool}


def shared_apis(results):
    rows = Counter(r["endpoint"] for r in results if r and r.get("endpoint"))
    return {api for api, count in rows.items() if count > 1}


def row_verdict(verdict, worker, proxy_fresh):
    count = worker.get("connections")
    holds = proxy_fresh and type(count) is int and count > 0
    if holds and verdict["state"] in ELSEWHERE:
        return {"state": HERE, "pool": None}, True
    return verdict, False


def mines_elsewhere(worker):
    return (worker.get("mining") or {}).get("state") in ELSEWHERE
