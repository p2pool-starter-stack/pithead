import asyncio
import base64
import ipaddress
import logging
import sqlite3
import time
from pathlib import Path

import aiohttp
from aiohttp import web

from mining_dashboard.config import config
from mining_dashboard.service import auth_sessions

logger = logging.getLogger("WebAuth")

COOKIE = "pithead_session"
VERIFY_URL = "http://127.0.0.1:8001/"
EPOCH_HEADER = "X-Pithead-Auth-Epoch"
REFRESH_HEADER = "X-Pithead-Session-Refresh"
LOGIN_TEMPLATE = Path(__file__).parent / "templates" / "login.html"
FAILURE_LIMIT = 5
FAILURE_WINDOW = 60
MAX_TRACKED_CLIENTS = 1024
MAX_CONCURRENT_VERIFY = 4
MAX_LOGIN_BYTES = 4096
MAX_FIELD_CHARS = 256


class Attempts:
    def __init__(self):
        self._failures = {}

    def retry_after(self, key, now=None):
        now = time.monotonic() if now is None else now
        recent = [t for t in self._failures.get(key, ()) if now - t < FAILURE_WINDOW]
        if recent:
            self._failures[key] = recent
        else:
            self._failures.pop(key, None)
        if len(recent) < FAILURE_LIMIT:
            return 0
        return max(1, int(FAILURE_WINDOW - (now - recent[0])) + 1)

    def failed(self, key, now=None):
        now = time.monotonic() if now is None else now
        if key not in self._failures and len(self._failures) >= MAX_TRACKED_CLIENTS:
            self._failures.pop(next(iter(self._failures)))
        self._failures.setdefault(key, []).append(now)


def trusted_proxy(request) -> bool:
    try:
        return ipaddress.ip_address(request.remote).is_loopback
    except (ValueError, TypeError):
        return False


def client_key(request):
    forwarded = request.headers.get("X-Forwarded-For", "").split(",")[0].strip()
    if trusted_proxy(request) and forwarded:
        try:
            return str(ipaddress.ip_address(forwarded))
        except ValueError:
            pass
    return request.remote or "unknown"


def from_stack_network(request):
    try:
        address = ipaddress.ip_address(client_key(request))
    except ValueError:
        return False
    if address.version == 6 and address.ipv4_mapped is not None:
        address = address.ipv4_mapped
    return address in ipaddress.ip_network(config.MINING_NET_CIDR, strict=False)


def secure(request):
    return request.secure or (
        trusted_proxy(request) and request.headers.get("X-Forwarded-Proto") == "https"
    )


def _set_cookie(request, response, token, remember):
    response.set_cookie(
        COOKIE,
        token,
        max_age=auth_sessions.REMEMBER_SECONDS if remember else None,
        httponly=True,
        samesite="Strict",
        secure=secure(request),
        path="/",
    )


def annotate(request, state):
    state["auth_user"] = request.headers.get("X-Auth-User", "")
    state["auth_session"] = bool(request.cookies.get(COOKIE))
    return state


async def login_page(request):
    return web.FileResponse(LOGIN_TEMPLATE, headers={"Cache-Control": "no-store"})


PASSWORD_MIN_CHARS = 8
PASSWORD_MAX_CHARS = 128
PASSWORD_MAX_BYTES = 72


def validate_password_change(current, new, confirm) -> str:
    if not new or len(new) < PASSWORD_MIN_CHARS:
        return "The new password must be at least 8 characters."
    if len(new) > PASSWORD_MAX_CHARS:
        return "The new password must be at most 128 characters."
    if len(new.encode("utf-8")) > PASSWORD_MAX_BYTES:
        return "The new password is too long: the login hash accepts at most 72 bytes."
    if '"' in new or any(ord(ch) < 32 or ord(ch) == 127 for ch in new):
        return "The new password must not contain double quotes or control characters."
    if new == current:
        return "The new password must be different from the current password."
    if new != confirm:
        return "The two new passwords do not match."
    return ""


async def verify_password(request, username, password):
    raw = f"{username}:{password}".encode()
    headers = {"Authorization": "Basic " + base64.b64encode(raw).decode()}
    timeout = aiohttp.ClientTimeout(total=5)
    async with aiohttp.ClientSession(timeout=timeout) as http:
        async with http.get(
            request.app["auth"]["verify_url"], headers=headers, allow_redirects=False
        ) as resp:
            if resp.status == 204:
                return True
            if resp.status == 401:
                return False
    raise aiohttp.ClientError("unexpected verifier status")


async def login(request):
    epoch = request.headers.get(EPOCH_HEADER, "")
    if not epoch:
        raise web.HTTPNotFound()
    if request.content_length is None or request.content_length > MAX_LOGIN_BYTES:
        raise web.HTTPBadRequest(text="Invalid login request.")
    try:
        data = await request.json()
    except ValueError:
        raise web.HTTPBadRequest(text="Invalid login request.") from None
    if not isinstance(data, dict):
        raise web.HTTPBadRequest(text="Invalid login request.")
    username, password, remember = data.get("username"), data.get("password"), data.get("remember")
    if not (isinstance(username, str) and isinstance(password, str)):
        raise web.HTTPBadRequest(text="Invalid login request.")
    if len(username) > MAX_FIELD_CHARS or len(password) > MAX_FIELD_CHARS or ":" in username:
        return web.json_response({"error": "Invalid username or password."}, status=401)

    attempts, key = request.app["auth"]["attempts"], client_key(request)
    wait = attempts.retry_after(key)
    if wait or request.app["auth"]["busy"] >= MAX_CONCURRENT_VERIFY:
        raise web.HTTPTooManyRequests(
            text="Too many sign-in attempts. Try again shortly.",
            headers={"Retry-After": str(wait or FAILURE_WINDOW)},
        )
    request.app["auth"]["busy"] += 1
    try:
        ok = await verify_password(request, username, password)
    except (aiohttp.ClientError, TimeoutError):
        logger.warning("Sign-in verifier unreachable")
        raise web.HTTPServiceUnavailable(text="Sign-in is temporarily unavailable.") from None
    finally:
        request.app["auth"]["busy"] -= 1
    if not ok:
        attempts.failed(key)
        logger.warning("Failed dashboard sign-in from %s", key)
        return web.json_response({"error": "Invalid username or password."}, status=401)

    remember = remember is True
    try:
        token = await asyncio.to_thread(
            auth_sessions.issue, request.app["state_manager"], username, epoch, remember
        )
    except sqlite3.Error:
        logger.warning("Sign-in refused: the session store cannot write")
        return web.json_response(
            {"error": "The data disk is full, so sign-in cannot save your session."},
            status=503,
            headers={"Cache-Control": "no-store"},
        )
    response = web.json_response({"ok": True}, headers={"Cache-Control": "no-store"})
    _set_cookie(request, response, token, remember)
    return response


async def logout(request):
    token = request.cookies.get(COOKIE, "")
    if token:
        await asyncio.to_thread(auth_sessions.revoke, request.app["state_manager"], token)
    response = web.json_response({"ok": True}, headers={"Cache-Control": "no-store"})
    response.del_cookie(COOKIE, path="/", httponly=True, samesite="Strict", secure=secure(request))
    return response


def _wants_page(request):
    uri = request.headers.get("X-Forwarded-Uri", "")
    return (
        request.headers.get("X-Forwarded-Method", "GET") == "GET"
        and "text/html" in request.headers.get("Accept", "")
        and not uri.startswith("/api/")
    )


async def check(request):
    session = await asyncio.to_thread(
        auth_sessions.validate,
        request.app["state_manager"],
        request.cookies.get(COOKIE, ""),
        request.headers.get(EPOCH_HEADER, ""),
    )
    if session is None:
        if _wants_page(request):
            raise web.HTTPSeeOther("/login", headers={"Cache-Control": "no-store"})
        raise web.HTTPUnauthorized(text="Authentication required.")
    username, _, refresh = session
    headers = {"X-Auth-User": username, "Cache-Control": "no-store"}
    if refresh:
        headers[REFRESH_HEADER] = "1"
    return web.Response(status=204, headers=headers)


@web.middleware
async def refresh_middleware(request, handler):
    response = await handler(request)
    token = request.cookies.get(COOKIE, "")
    if token and request.headers.get(REFRESH_HEADER) == "1":
        _set_cookie(request, response, token, True)
    return response


def setup(app):
    auth_sessions.create_schema(app["state_manager"])
    app["auth"] = {
        "attempts": Attempts(),
        "busy": 0,
        "staged": {},
        "verify_url": VERIFY_URL,
    }
    app.add_routes(
        [
            web.get("/login", login_page),
            web.post("/api/auth/login", login),
            web.post("/api/auth/logout", logout),
            web.get("/api/auth/check", check),
        ]
    )
