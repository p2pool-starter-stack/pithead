"""Tiny SOCKS5 CONNECT fake for contract tests."""

import contextlib
import select
import socket
import socketserver
import threading


class _Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def _read(sock, size):
    data = bytearray()
    while len(data) < size:
        if not (chunk := sock.recv(size - len(data))):
            raise ConnectionError("short SOCKS request")
        data.extend(chunk)
    return bytes(data)


class _Handler(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        _, methods = _read(client, 2)
        _read(client, methods)
        client.sendall(b"\x05\x00")
        _, _, _, kind = _read(client, 4)
        if kind == 1:
            address = socket.inet_ntoa(_read(client, 4))
        else:
            address = _read(client, _read(client, 1)[0]).decode()
        port = int.from_bytes(_read(client, 2), "big")
        owner = self.server.owner
        owner.connected = True
        if owner.refuse:
            client.sendall(b"\x05\x05\x00\x01" + b"\x00" * 6)
            return
        try:
            target = socket.create_connection((address, port))
        except OSError:
            client.sendall(b"\x05\x05\x00\x01" + b"\x00" * 6)
            return
        client.sendall(b"\x05\x00\x00\x01" + b"\x00" * 6)
        pair = (client, target)
        with owner._track(pair):
            while ready := select.select((client, target), (), (), owner.idle_timeout)[0]:
                for source in ready:
                    if not (data := source.recv(65536)):
                        return
                    (target if source is client else client).sendall(data)


class FakeSocks:
    def __init__(self, refuse=False, host="127.0.0.1", port=0, idle_timeout=30):
        if idle_timeout < 0:
            raise ValueError("idle_timeout must not be negative")
        self.refuse = refuse
        self.idle_timeout = idle_timeout
        self.connected = False
        self._active = set()
        self._active_lock = threading.Lock()
        self._server = _Server((host, port), _Handler)
        self._server.owner = self
        self.host, self.port = self._server.server_address

    @contextlib.contextmanager
    def _track(self, pair):
        with self._active_lock:
            self._active.add(pair)
        try:
            yield pair
        finally:
            with self._active_lock:
                self._active.discard(pair)
            for sock in pair:
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                sock.close()

    @property
    def proxies(self):
        url = f"socks5h://{self.host}:{self.port}"
        return {"http": url, "https": url}

    def __enter__(self):
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    def __exit__(self, *_exc):
        with self._active_lock:
            active = list(self._active)
        for pair in active:
            for sock in pair:
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                sock.close()
        self._server.shutdown()
        self._thread.join(timeout=3)
        self._server.server_close()


if __name__ == "__main__":
    import sys

    with FakeSocks(host=sys.argv[1], port=int(sys.argv[2])):
        threading.Event().wait()
