import logging

from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.service.workers.worker_restart import supports_restart

logger = logging.getLogger(__name__)

CONTROL_HEADER = "X-Pithead-Control"


async def handle_worker_restart(request):
    if request.headers.get(CONTROL_HEADER) != "1":
        raise web.HTTPForbidden(text="Missing X-Pithead-Control header.")
    try:
        body = await request.json()
    except Exception:
        raise web.HTTPBadRequest(text="Body must be JSON.") from None
    worker = body.get("worker") if isinstance(body, dict) else None
    if not isinstance(worker, str) or not worker:
        raise web.HTTPBadRequest(text="'worker' must be a non-empty string.")
    data = request.app["latest_data"] or {}
    live = next((w for w in data.get("workers", []) if w.get("name") == worker), None)
    if not supports_restart((live or {}).get("rigforge")):
        return web.json_response(
            {"error": "This rig does not report a RigForge release that offers a restart."},
            status=409,
        )
    try:
        rid = control_service.submit_worker_restart(worker, request.headers.get("X-Auth-User", ""))
    except Exception:
        logger.exception("Error submitting worker-restart")
        return web.json_response({"error": "Failed to submit the worker restart."}, status=500)
    return web.json_response({"id": rid, "status": "pending"}, status=202)


def routes():
    return [web.post("/api/control/worker-restart", handle_worker_restart)]
