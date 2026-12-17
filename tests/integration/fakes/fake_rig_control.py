#!/usr/bin/env python3

import argparse
import hmac
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_LOCK = threading.Lock()
_STATE = {"change_id": None, "status": None, "reason": None, "count": 0}
_TOKEN = None
_ID = "rig"
_VERSION = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self):
        expected = "Bearer " + _TOKEN
        provided = self.headers.get("Authorization", "")
        return hmac.compare_digest(provided, expected)

    def _read_body(self):
        try:
            remaining = max(int(self.headers.get("Content-Length") or 0), 0)
        except ValueError:
            remaining = 0
        cap = min(remaining, 65536)
        chunks = []
        while remaining > 0 and sum(len(c) for c in chunks) < cap:
            chunk = self.rfile.read(min(remaining, 4096))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        raw = b"".join(chunks)[:4096]
        try:
            parsed = json.loads(raw or b"{}")
        except (ValueError, RecursionError):
            return None
        return parsed if isinstance(parsed, dict) else None

    def do_POST(self):
        body = self._read_body()
        if not self._authorized():
            self._send(401, {"error": "missing or invalid bearer token"})
            return
        if self.path != "/upgrade":
            self._send(404, {"error": "not found"})
            return
        if body is None:
            self._send(400, {"error": "body must be a JSON object"})
            return
        version = body.get("version")
        if not isinstance(version, str) or not _VERSION.fullmatch(version):
            self._send(400, {"error": "'version' must look like v9.9.9"})
            return
        with _LOCK:
            _STATE["count"] += 1
            count = _STATE["count"]
            _STATE["change_id"] = f"{count:016x}"
            _STATE["status"] = "applied"
            _STATE["reason"] = f"fake rig {_ID} updated to {version}"
            payload = {"change_id": _STATE["change_id"]}
        self._send(202, payload)

    def do_GET(self):
        if not self._authorized():
            self._send(401, {"error": "missing or invalid bearer token"})
            return
        if self.path != "/status":
            self._send(404, {"error": "not found"})
            return
        with _LOCK:
            payload = {
                "change_id": _STATE["change_id"] or "",
                "status": _STATE["status"] or "idle",
                "reason": _STATE["reason"] or "",
            }
        self._send(200, payload)


def main():
    global _TOKEN, _ID
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--token", required=True)
    parser.add_argument("--id", default="rig")
    args = parser.parse_args()
    _TOKEN = args.token
    _ID = args.id
    ThreadingHTTPServer(("0.0.0.0", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
