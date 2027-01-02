import logging
import uuid

from aiohttp import web

from mining_dashboard.service import control_service, request_spool
from mining_dashboard.service.workers import worker_identity

logger = logging.getLogger(__name__)


def submit_worker_remove(worker, actor=""):
    rid = str(uuid.uuid4())
    request = {"id": rid, "action": "worker-remove", "actor": actor, "worker": worker}
    worker_identity.stamp(request)
    return request_spool.write(request)


async def handle_worker_remove(request):
    if request.headers.get("X-Pithead-Control") != "1":
        raise web.HTTPForbidden(text="Missing X-Pithead-Control header.")
    try:
        body = await request.json()
    except Exception:
        raise web.HTTPBadRequest(text="Body must be JSON.") from None
    worker = body.get("worker") if isinstance(body, dict) else None
    if not isinstance(worker, str) or not worker:
        raise web.HTTPBadRequest(text="'worker' must be a non-empty string.")
    if body.get("confirm") != "APPLY":
        raise web.HTTPBadRequest(text="Removing a rig needs the typed APPLY confirmation.")
    try:
        rid = submit_worker_remove(worker, request.headers.get("X-Auth-User", ""))
        res = await control_service.wait_result(rid, done=lambda r: r.get("status") != "running")
    except Exception:
        logger.exception("Error submitting worker-remove")
        return web.json_response({"error": "Failed to submit the rig removal."}, status=500)
    if res is None or res.get("status") == "running":
        return web.json_response({"id": rid, "status": "pending"}, status=202)
    return web.json_response({"id": rid, **res})


def control_routes():
    return [web.post("/api/control/worker-remove", handle_worker_remove)]
