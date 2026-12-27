import logging
from copy import deepcopy

import aiohttp
from aiohttp import web

from mining_dashboard.service import control_service
from mining_dashboard.web import auth

logger = logging.getLogger("WebServer")
CONTROL_HEADER = "X-Pithead-Control"
MAX_STAGED = 8
PASSWORD_CHANGE_KEYS = ["DASHBOARD_AUTH_HASH_B64"]


def _require_control_header(request):
    if request.headers.get(CONTROL_HEADER) != "1":
        raise web.HTTPForbidden(text="Missing X-Pithead-Control header.")


def _error(status, message):
    return web.json_response({"error": message}, status=status)


def _only_the_password(preview):
    return [
        change.get("key") for change in preview.get("changes", [])
    ] == PASSWORD_CHANGE_KEYS and preview.get("preview_values") == []


def _stage(staged, base, new, actor):
    proposed = deepcopy(base)
    proposed.setdefault("dashboard", {}).setdefault("auth", {})["password"] = new
    rid = control_service.submit("preview", proposed, actor)
    staged[rid] = (new, base)
    while len(staged) > MAX_STAGED:
        del staged[next(iter(staged))]
    return rid


async def handle_change_password(request):
    _require_control_header(request)
    if request.content_length is None or request.content_length > auth.MAX_LOGIN_BYTES:
        raise web.HTTPBadRequest(text="Invalid password change request.")
    try:
        body = await request.json()
    except Exception:
        raise web.HTTPBadRequest(text="Body must be JSON.") from None
    if not isinstance(body, dict):
        raise web.HTTPBadRequest(text="Body must be a JSON object.")
    current, new, confirm = body.get("current"), body.get("new"), body.get("confirm")
    if not all(isinstance(v, str) for v in (current, new, confirm)):
        raise web.HTTPBadRequest(text="current, new and confirm must be strings.")
    if any(len(v) > auth.MAX_FIELD_CHARS for v in (current, new, confirm)):
        raise web.HTTPBadRequest(text="Fields must be at most 256 characters.")
    actor = request.headers.get("X-Auth-User", "")
    if not actor:
        raise web.HTTPUnauthorized(text="Authentication required.")
    attempts, key = request.app["auth"]["attempts"], auth.client_key(request)
    wait = attempts.retry_after(key)
    if wait or request.app["auth"]["busy"] >= auth.MAX_CONCURRENT_VERIFY:
        raise web.HTTPTooManyRequests(
            text="Too many password attempts. Try again shortly.",
            headers={"Retry-After": str(wait or auth.FAILURE_WINDOW)},
        )
    request.app["auth"]["busy"] += 1
    try:
        ok = await auth.verify_password(request, actor, current)
    except (aiohttp.ClientError, TimeoutError):
        logger.warning("Password-change verifier unreachable")
        return _error(503, "The password check is temporarily unavailable.")
    finally:
        request.app["auth"]["busy"] -= 1
    if not ok:
        attempts.failed(key)
        logger.warning(
            "Dashboard password change refused: wrong current password from %s",
            auth.client_key(request),
        )
        return _error(401, "The current password is incorrect.")
    err = auth.validate_password_change(current, new, confirm)
    if err:
        return _error(400, err)
    return await _apply(request.app["auth"]["staged"], body.get("id"), new, actor)


async def _apply(staged, rid, new, actor):
    expired = "That password change is no longer staged. Try again."
    if rid is None:
        try:
            base = control_service.read_explicit_config()
        except Exception:
            logger.exception("Error reading config for password change")
            return _error(500, "Failed to read the stack config.")
        try:
            rid = _stage(staged, base, new, actor)
        except Exception:
            logger.exception("Error submitting password-change preview")
            return _error(500, "Failed to submit the password change.")
    elif not isinstance(rid, str) or staged.get(rid, (None, None))[0] != new:
        return _error(409, expired)
    res = await control_service.wait_result(rid)
    if res is None:
        return web.json_response({"id": rid, "status": "pending"}, status=202)
    entry = staged.pop(rid, None)
    if entry is None:
        return _error(409, expired)
    if res.get("status") != "previewed":
        return web.json_response({"id": rid, **res})
    if not _only_the_password(res):
        return _error(
            409,
            "Other configuration changes are waiting to be applied, so the password was not "
            "changed. Apply or undo them first.",
        )
    try:
        if control_service.read_explicit_config() != entry[1]:
            return _error(409, "The configuration changed during this request. Try again.")
        control_service.submit(
            "commit",
            actor=actor,
            intent_id=rid,
            confirm="APPLY",
            approval={"payout_suffixes": {}},
        )
    except Exception:
        logger.exception("Error submitting password-change commit")
        return _error(500, "Failed to submit the password change.")
    return web.json_response({"id": rid, "status": "committing"}, status=202)
