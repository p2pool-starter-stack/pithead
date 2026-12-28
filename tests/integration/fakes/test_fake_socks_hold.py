import importlib.util
import json
import pathlib
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest
import requests

_HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(_HERE))

from fake_socks import FakeSocks  # noqa: E402


class _DelayHandler(BaseHTTPRequestHandler):
    delay = 1.5

    def do_GET(self):
        time.sleep(self.delay)
        body = json.dumps({"held": True}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


def _session():
    session = requests.Session()
    session.trust_env = False
    return session


def test_relay_keeps_a_connection_open_through_a_hold_longer_than_the_sinks():
    server = ThreadingHTTPServer(("127.0.0.1", 0), _DelayHandler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with FakeSocks() as relay:
            started = time.monotonic()
            response = _session().get(
                f"http://127.0.0.1:{server.server_address[1]}/held",
                proxies=relay.proxies,
                timeout=5,
            )
            elapsed = time.monotonic() - started
    finally:
        server.shutdown()
        thread.join(timeout=3)
        server.server_close()
    assert elapsed >= _DelayHandler.delay
    assert response.json() == {"held": True}
    assert relay.connected


def test_short_idle_timeout_expires_before_the_delayed_response():
    server = ThreadingHTTPServer(("127.0.0.1", 0), _DelayHandler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with FakeSocks(idle_timeout=0.3) as relay:
            with pytest.raises(requests.exceptions.ConnectionError):
                _session().get(
                    f"http://127.0.0.1:{server.server_address[1]}/held",
                    proxies=relay.proxies,
                    timeout=5,
                )
    finally:
        server.shutdown()
        thread.join(timeout=3)
        server.server_close()
    assert relay.connected


def test_negative_idle_timeout_is_rejected():
    with pytest.raises(ValueError):
        FakeSocks(idle_timeout=-1)


def test_relay_delivers_the_sink_long_poll_hold(tmp_path):
    spec = importlib.util.spec_from_file_location(
        "fake_sink", Path(__file__).with_name("fake_sink.py")
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    server = module.make_server("127.0.0.1", 0, tmp_path / "requests.log")
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with FakeSocks() as relay:
            started = time.monotonic()
            response = _session().get(
                f"http://127.0.0.1:{server.server_port}/bottest/getUpdates",
                params={"timeout": 25, "offset": 99},
                proxies=relay.proxies,
                timeout=5,
            )
            elapsed = time.monotonic() - started
    finally:
        server.shutdown()
        thread.join(timeout=3)
        server.server_close()
    assert elapsed >= 0.9
    assert response.json() == {"ok": True, "result": []}
    assert relay.connected
