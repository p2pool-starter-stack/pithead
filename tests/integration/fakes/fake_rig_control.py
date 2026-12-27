#!/usr/bin/env python3

import argparse
import hmac
import json
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_LOCK = threading.Lock()
_STATE = {"change_id": "", "status": "idle", "reason": "", "upgrades": 0}
_EVENTS = []
_TOKEN = b""
_ID = "rig"
_VERSION = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+")
_MAX_BODY = 4096
_MAX_EVENTS = 256


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 10

    def _send(self, code, payload, close=False):
        body = json.dumps(payload).encode()
        event = {
            "t": time.monotonic_ns() // 1000,
            "method": self.command,
            "path": self.path[:64],
            "code": code,
            "status": payload.get("status"),
        }
        with _LOCK:
            if len(_EVENTS) < _MAX_EVENTS:
                _EVENTS.append(event)
        if close:
            self.close_connection = True
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self):
        provided = self.headers.get("Authorization", "").encode("utf-8", "replace")
        return hmac.compare_digest(provided, b"Bearer " + _TOKEN)

    def _read_body(self):
        try:
            length = int(self.headers.get("Content-Length") or 0)
            if not 0 <= length <= _MAX_BODY:
                return None
            raw = self.rfile.read(length)
            if len(raw) != length:
                return None
            parsed = json.loads(raw or b"{}")
        except (OSError, ValueError, RecursionError):
            return None
        return parsed if isinstance(parsed, dict) else None

    def do_POST(self):
        if not self._authorized():
            self._send(401, {"error": "missing or invalid bearer token"}, close=True)
            return
        if self.path != "/upgrade":
            self._send(404, {"error": "not found"}, close=True)
            return
        body = self._read_body()
        if body is None:
            self._send(400, {"error": "body must be a JSON object"}, close=True)
            return
        version = body.get("version")
        if not isinstance(version, str) or not _VERSION.fullmatch(version):
            self._send(400, {"error": "'version' must look like v9.9.9"})
            return
        with _LOCK:
            _STATE["upgrades"] += 1
            _STATE["change_id"] = f"{_STATE['upgrades']:016x}"
            _STATE["status"] = "applied"
            _STATE["reason"] = f"fake rig {_ID} updated to {version}"
            payload = {"change_id": _STATE["change_id"]}
        self._send(202, payload)

    def do_GET(self):
        if not self._authorized():
            self._send(401, {"error": "missing or invalid bearer token"}, close=True)
            return
        with _LOCK:
            pages = {
                "/status": {key: _STATE[key] for key in ("change_id", "status", "reason")},
                "/events": {"upgrades": _STATE["upgrades"], "events": list(_EVENTS)},
            }
        if self.path not in pages:
            self._send(404, {"error": "not found"}, close=True)
            return
        self._send(200, pages[self.path])


def main():
    global _TOKEN, _ID
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--token", required=True)
    parser.add_argument("--id", default="rig")
    args = parser.parse_args()
    _TOKEN = args.token.encode()
    _ID = args.id
    ThreadingHTTPServer(("0.0.0.0", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
