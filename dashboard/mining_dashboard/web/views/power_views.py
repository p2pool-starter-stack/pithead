import logging

from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.web.views import diagnostics_views

logger = logging.getLogger(__name__)

POWER_ACTIONS = frozenset({"power-reboot", "power-shutdown"})
BOOT_ID_PATH = "/proc/sys/kernel/random/boot_id"


def read_boot_id() -> str:
    try:
        with open(BOOT_ID_PATH) as f:
            return f.read().strip()
    except OSError:
        return ""


async def handle_control_power(request):
    diagnostics_views._require_control_header(request)
    try:
        body = await request.json()
    except Exception:
        raise web.HTTPBadRequest(text="Body must be JSON.") from None
    if not isinstance(body, dict):
        raise web.HTTPBadRequest(text="Body must be a JSON object.")
    action = body.get("action")
    if not isinstance(action, str) or action not in POWER_ACTIONS:
        raise web.HTTPBadRequest(
            text="'action' must be one of: " + ", ".join(sorted(POWER_ACTIONS))
        )
    confirm = body.get("confirm")
    if not isinstance(confirm, str):
        raise web.HTTPBadRequest(text="'confirm' must be the typed confirmation word.")
    try:
        rid = control_service.submit(
            action, actor=request.headers.get("X-Auth-User", ""), confirm=confirm
        )
    except Exception:
        logger.exception("Error submitting power request")
        return web.json_response({"error": "Failed to submit the power request."}, status=500)
    return web.json_response({"id": rid, "status": "pending"}, status=202)
