import io
import socket
import threading
from http.client import HTTPResponse as WireResponse
from unittest.mock import MagicMock

import pytest
import requests
from urllib3.exceptions import ProtocolError
from urllib3.response import HTTPResponse

from mining_dashboard.helper.http import bounded_get


def _chunked_response(chunk_line):
    wire = (
        b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
        + chunk_line
        + b"\r\na\r\n0\r\n\r\n"
    )
    sock = MagicMock()
    sock.makefile.return_value = io.BytesIO(wire)
    response = WireResponse(sock)
    response.begin()
    return HTTPResponse(body=response, headers=dict(response.getheaders()), preload_content=False)


def test_chunked_stream_accepts_normal_extensions():
    with _chunked_response(b"1;extension=value") as response:
        assert b"".join(response.stream(65536)) == b"a"


def test_chunk_size_line_is_bounded_before_reading_the_body():
    # A one-byte body passes our application cap, but its framing must also be bounded.
    # urllib3 2.7.0 reads this whole line and accepts it; 2.8.0 rejects it.
    with _chunked_response(b"1;" + b"x" * 65536) as response:
        with pytest.raises(ProtocolError, match="chunk size line exceeded"):
            list(response.stream(65536))


def test_negative_chunk_size_is_refused_before_the_body_is_buffered():
    client_closed = threading.Event()
    request = bytearray()
    with socket.create_server(("127.0.0.1", 0)) as server:
        server.settimeout(5)

        def serve():
            conn, _ = server.accept()
            with conn:
                conn.settimeout(5)
                while b"\r\n\r\n" not in request:
                    data = conn.recv(65536)
                    if not data:
                        return
                    request.extend(data)
                conn.sendall(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-1\r\n")
                try:
                    if not conn.recv(1):
                        client_closed.set()
                except ConnectionResetError:
                    client_closed.set()
                except TimeoutError:
                    pass

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        with requests.Session() as session:
            session.trust_env = False
            with pytest.raises(requests.RequestException) as rejection:
                bounded_get(
                    f"http://127.0.0.1:{server.getsockname()[1]}/", timeout=10, session=session
                )
            thread.join(timeout=10)
    assert not thread.is_alive()
    assert request, f"the request never reached the server: {rejection.value}"
    assert b"\r\nAuthorization:" not in request
    assert client_closed.is_set(), "the client waited for the body before rejecting"
    assert "InvalidChunkLength" in str(rejection.value)
