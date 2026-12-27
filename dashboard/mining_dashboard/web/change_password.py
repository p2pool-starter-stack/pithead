import logging

import aiohttp
from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.web import auth

logger = logging.getLogger("WebServer")
CONTROL_HEADER = "X-Pithead-Control"


def _require_control_header(request):
    if request.headers.get(CONTROL_HEADER) != "1":
        raise web.HTTPForbidden(text="Missing X-Pithead-Control header.")


async def handle_change_password(request):
    _require_control_header(request)
    try:
        body = await request.json()
    except Exception:
        raise web.HTTPBadRequest(text="Body must be JSON.") from None
    if not isinstance(body, dict):
        raise web.HTTPBadRequest(text="Body must be a JSON object.")
    current, new, confirm = body.get("current"), body.get("new"), body.get("confirm")
    if not all(isinstance(v, str) for v in (current, new, confirm)):
        raise web.HTTPBadRequest(text="current, new and confirm must be strings.")
    err = auth.validate_password_change(current, new, confirm)
    if err:
        return web.json_response({"error": err}, status=400)
    actor = request.headers.get("X-Auth-User", "")
    if not actor:
        raise web.HTTPUnauthorized(text="Authentication required.")
    attempts, key = request.app["auth"]["attempts"], f"pwchange:{auth.client_key(request)}"
    wait = attempts.retry_after(key)
    if wait:
        raise web.HTTPTooManyRequests(
            text="Too many password attempts. Try again shortly.",
            headers={"Retry-After": str(wait)},
        )
    try:
        ok = await auth.verify_password(request, actor, current)
    except (aiohttp.ClientError, TimeoutError):
        logger.warning("Password-change verifier unreachable")
        return web.json_response(
            {"error": "The password check is temporarily unavailable."}, status=503
        )
    if not ok:
        attempts.failed(key)
        logger.warning(
            "Dashboard password change refused: wrong current password from %s",
            auth.client_key(request),
        )
        return web.json_response({"error": "The current password is incorrect."}, status=401)
    try:
        proposed = control_service.read_config()
    except Exception:
        logger.exception("Error reading config for password change")
        return web.json_response({"error": "Failed to read the stack config."}, status=500)
    proposed.setdefault("dashboard", {}).setdefault("auth", {})["password"] = new
    try:
        rid = control_service.submit("preview", proposed, actor)
        res = await control_service.wait_result(rid)
    except Exception:
        logger.exception("Error submitting password-change preview")
        return web.json_response({"error": "Failed to submit the password change."}, status=500)
    if res is None:
        return web.json_response({"id": rid, "status": "pending"}, status=202)
    if res.get("status") != "previewed":
        return web.json_response({"id": rid, **res})
    try:
        control_service.submit("commit", actor=actor, intent_id=rid, confirm="APPLY")
    except Exception:
        logger.exception("Error submitting password-change commit")
        return web.json_response({"error": "Failed to submit the password change."}, status=500)
    res = await control_service.wait_result(rid, done=lambda r: r.get("status") != "previewed")
    if res is None:
        return web.json_response({"id": rid, "status": "pending"}, status=202)
    return web.json_response({"id": rid, **res})
