import asyncio
import hashlib
import logging
import time

from mining_dashboard.client import xmrig_client
from mining_dashboard.service import audit_service

logger = logging.getLogger(__name__)

_PX_MINER_IP = 1
_PX_MINER_USER = 6
_PX_MINER_RIG_ID = 8
_PX_MINER_MIN_FIELDS = 9
_PX_MINER_MAX_KEY = 128


def _parse_proxy_miners(miners_data):
    if not isinstance(miners_data, dict):
        return []
    rows = miners_data.get("miners")
    if not isinstance(rows, list):
        return []
    sources = []
    for row in rows:
        if not isinstance(row, list) or len(row) < _PX_MINER_MIN_FIELDS:
            continue
        ip = row[_PX_MINER_IP]
        if not isinstance(ip, str) or not ip:
            continue
        key = next(
            (
                value
                for value in (row[_PX_MINER_RIG_ID], row[_PX_MINER_USER])
                if isinstance(value, str) and 0 < len(value) <= _PX_MINER_MAX_KEY
            ),
            None,
        )
        if key is not None:
            sources.append((key, ip))
    return sources


def _source_key(ip):
    if not isinstance(ip, str):
        return ip
    if ip.count(":") == 1:
        head, _, tail = ip.rpartition(":")
        if tail.isdigit():
            return head
    return ip


async def _fetch_miners(svc) -> dict | None:
    try:
        return await asyncio.to_thread(svc.proxy_client.get_miners)
    except Exception as e:
        logger.error(f"Proxy Miners Fetch Error: {e}")
        return None


def _credential_key(name, rig_id):
    entry = xmrig_client._worker_override(name.split("+")[0].strip(), None, rig_id) or {}
    token = entry.get("read_token")
    return hashlib.sha256(token.encode()).hexdigest()[:16] if token else None


def _borrowed(name, rig_id, online):
    token = name.split("+")[0].strip()
    owner = (xmrig_client._worker_override(token, None, rig_id) or {}).get("name")
    return bool(owner) and owner != token and owner in online


def _fingerprint(rigforge):
    hints = xmrig_client._feed_identity(rigforge.get("identity"))
    return tuple(sorted(hints.items())) if hints else None


async def observe_poll(svc, workers, results, miners=None, now=None):
    now = time.time() if now is None else now
    tracker = svc._identity
    tracker.sweep(now)
    online = {
        (w.get("name") or "").split("+")[0].strip() for w in workers if w.get("status") == "online"
    }
    ids_by_name = {}
    credentials = {}
    for w, extra in zip(workers, results, strict=False):
        if w.get("status") != "online":
            continue
        name = w.get("name") or ""
        rf = (extra or {}).get("rigforge")
        rig_id = xmrig_client._feed_rig_id(extra) if extra and extra.get("api_ok") else None
        if not rig_id or not isinstance(rf, dict):
            rig_id = tracker.reported_id(name, None)
            if rig_id:
                ids_by_name.setdefault(name, rig_id)
                credentials.setdefault(rig_id, _credential_key(name, rig_id))
            continue
        if _borrowed(name, rig_id, online):
            continue
        credential = credentials.setdefault(rig_id, _credential_key(name, rig_id))
        ids_by_name.setdefault(name, rig_id)
        fingerprint = _fingerprint(rf)
        if tracker.moved(rig_id, _source_key(w.get("ip")), fingerprint, credential, now):
            await svc._record_audit_event(
                "rig-identity",
                name,
                "moved-hardware",
                "info",
                f"rig id {rig_id} reports different hardware hints from {w.get('ip')}",
                event_id=audit_service.build_event_id(
                    "rig-moved", rig_id, w.get("ip"), repr(fingerprint), str(int(now))
                ),
            )
    if not ids_by_name:
        return
    payload = miners if miners is not None else await _fetch_miners(svc)
    for key, ip in _parse_proxy_miners(payload):
        rig_id = ids_by_name.get(key)
        if rig_id:
            tracker.observe(rig_id, _source_key(ip), credentials[rig_id], now)
