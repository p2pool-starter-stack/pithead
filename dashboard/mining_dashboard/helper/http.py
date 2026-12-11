"""Bounded reads for every external HTTP fetch (#660).

Each external client (GitHub release checks #224, the three XvB reads, the CoinGecko price feed
#651, the Tor egress probe, the Healthchecks ping, the Telegram getUpdates long-poll) is
individually tolerant of a bad *parse*, but nothing bounded what got *read*: a hostile or broken
endpoint could hand any of them a multi-GB body and the process would buffer it all before
parsing. ``bounded_get`` streams the body and cuts it at a cap far above any legitimate payload;
over-cap raises a ``requests.RequestException`` subclass, so every caller's existing failure
contract (return ``None`` / keep the last good result) applies unchanged.

#660 exempted the clients it judged *internal* — the on-box or same-LAN endpoints. That exemption
did not survive contact: the rig poll was in the untreated set and needed bounding anyway (#1347),
because "our own container" describes who serves the body, not who wrote it. xmrig-proxy's summary
is built from what miners advertise; container logs carry miner-supplied worker names and pool
messages; and a *remote* monerod is someone else's server on someone else's network. #1360 brings
the rest of that set behind the same two helpers — ``bounded_get`` for the ``requests`` sites,
``bounded_read`` for the ``aiohttp`` ones.
"""

import ipaddress
import json
import time
from urllib.parse import urlsplit

import requests
from urllib3.exceptions import LocationParseError
from urllib3.util import parse_url

# Generous by orders of magnitude: the largest legitimate payload here (the XvB winners file) is
# well under 100 KiB; the GitHub/CoinGecko JSON bodies are a few KiB.
MAX_RESPONSE_BYTES = 1024 * 1024


class ResponseTooLarge(requests.RequestException):
    """Response body exceeded the cap. Subclasses ``RequestException`` so callers' existing
    fail-silent handling treats it like any other transport failure."""


def request_failure_class(exc):
    """Return a secret-free failure class for an outbound ``requests`` error."""
    if isinstance(exc, requests.HTTPError):
        response = exc.response
        status = getattr(response, "status_code", None) if response is not None else None
        return f"HTTP {status}" if isinstance(status, int) else "HTTP error"
    if isinstance(exc, requests.Timeout):
        return "timeout"
    if isinstance(exc, requests.ConnectionError):
        return "connection error"
    return type(exc).__name__


def raise_for_success(response):
    """Raise without reading the body unless the response is 2xx."""
    if not 200 <= response.status_code < 300:
        raise requests.HTTPError(response=response)


class BoundedResponse:
    """The slice of ``requests.Response`` the clients actually use: ``status_code``, ``text``,
    ``json()``, ``raise_for_status()`` — backed by the capped body."""

    def __init__(self, status_code, content, encoding):
        self.status_code = status_code
        self.content = content
        self.encoding = encoding

    @property
    def text(self):
        return self.content.decode(self.encoding or "utf-8", errors="replace")

    def json(self):
        return json.loads(self.text)

    def raise_for_status(self):
        # HTTPError subclasses RequestException, matching requests' own contract.
        if self.status_code >= 400:
            raise requests.HTTPError(f"HTTP {self.status_code}")


_CGNAT_V4 = ipaddress.ip_network("100.64.0.0/10")
_PRIVATE_LITERAL_NETS = (
    ipaddress.ip_network("10.0.0.0/8"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.168.0.0/16"),
    _CGNAT_V4,
    ipaddress.ip_network("fc00::/7"),
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("::1/128"),
)


def is_private_ip_literal_url(url) -> bool:
    try:
        parts = urlsplit(url)
        host = parts.hostname
        addr = ipaddress.ip_address(host) if host else None
        connect_host = (parse_url(url).host or "").strip("[]").lower()
    except (ValueError, LocationParseError):
        return False
    if addr is None or "\\" in parts.netloc or connect_host != host:
        return False
    if addr.version == 6 and addr.ipv4_mapped is not None:
        addr = addr.ipv4_mapped
    return any(addr.version == net.version and addr in net for net in _PRIVATE_LITERAL_NETS)


class NoUsableProxy(requests.RequestException):
    pass


def _proxy_covers(proxies, scheme):
    if isinstance(proxies, str):
        return bool(proxies.strip())
    if not proxies or not hasattr(proxies, "get"):
        return False
    return bool(str(proxies.get(scheme) or "").strip())


def refuse_direct_public(url, proxies):
    try:
        parts = urlsplit(url)
    except ValueError:
        raise NoUsableProxy(f"refusing to connect to malformed URL {url!r} (#4146)") from None
    if "\\" in parts.netloc:
        raise NoUsableProxy(f"refusing to connect to ambiguous URL {url!r} (#4146)") from None
    host = parts.hostname
    if host:
        try:
            addr = ipaddress.ip_address(host)
        except ValueError:
            pass
        else:
            if addr.version == 6 and addr.ipv4_mapped is not None:
                addr = addr.ipv4_mapped
            if (
                addr.is_private
                or addr.is_loopback
                or addr.is_link_local
                or (addr.version == 4 and addr in _CGNAT_V4)
            ):
                return
    scheme = parts.scheme.lower()
    if _proxy_covers(proxies, scheme):
        return
    raise NoUsableProxy(
        f"refusing unproxied connection to {url!r}: host is not a private IP literal "
        f"and no usable {scheme} proxy was given (#4146)"
    )


def bounded_request(
    method, url, max_bytes=MAX_RESPONSE_BYTES, timeout=20, session=None, deadline=None, **kwargs
):
    refuse_direct_public(url, kwargs.get("proxies"))
    proxies = kwargs.get("proxies")
    if not (_proxy_covers(proxies, "http") and _proxy_covers(proxies, "https")):
        kwargs["allow_redirects"] = False
    caller = getattr(session if session is not None else requests, method.lower())
    stop_at = time.monotonic() + deadline if deadline is not None else None
    with caller(url, stream=True, timeout=timeout, **kwargs) as resp:
        chunks, size = [], 0
        for chunk in resp.iter_content(chunk_size=65536):
            if stop_at is not None and time.monotonic() > stop_at:
                raise requests.Timeout(f"response not complete within {deadline}s: {url}")
            size += len(chunk)
            if size > max_bytes:
                raise ResponseTooLarge(f"response body exceeded {max_bytes} bytes: {url}")
            chunks.append(chunk)
        return BoundedResponse(resp.status_code, b"".join(chunks), resp.encoding)


PROXY_PURPOSE_UPDATES = "updates"
PROXY_PURPOSE_HEALTH = "health"
PROXY_PURPOSE_DASHBOARD = "dashboard"
PROXY_PURPOSE_NOTIFY = "notify"


def proxy_map(proxy):
    return {"http": proxy, "https": proxy}


def purpose_proxy(base, label):
    if "://" not in base:
        raise ValueError(f"proxy URL has no scheme: {base!r}")
    if not label:
        raise ValueError("proxy purpose label must not be empty")
    return base.replace("://", f"://{label}:isolate@", 1)


def purpose_proxy_map(base, label):
    return proxy_map(purpose_proxy(base, label) if base else base)


def bounded_get(url, max_bytes=MAX_RESPONSE_BYTES, timeout=20, **kwargs):
    """``requests.get`` with a hard response-size cap — the #660 entry point, unchanged."""
    return bounded_request("GET", url, max_bytes=max_bytes, timeout=timeout, **kwargs)


async def bounded_read(content, max_bytes=MAX_RESPONSE_BYTES, what="response"):
    """The async twin of :func:`bounded_get`: read an ``aiohttp`` body whole, or refuse it (#1360).

    Takes the response's ``content`` stream rather than making the request, because the async call
    sites differ in everything except this one step — session, params, timeout, and whether they
    want bytes, text or JSON. Bounding the read is the only part they share.

    **This is deliberately not a single ``read(max_bytes)``.** ``aiohttp``'s ``StreamReader.read(n)``
    is a SHORT read: it returns what is currently buffered, never necessarily ``n`` bytes. A body
    split across TCP reads — any link with latency — would come back truncated, and the far end
    would then read as broken for a reason with nothing to do with its size. Measured against a real
    aiohttp server while fixing #1347: one ``read(1000)`` of a 994-byte body returned 100 bytes.

    So it accumulates until EOF or one byte PAST the cap, which is what makes the boundary exact —
    a body of exactly ``max_bytes`` is returned, ``max_bytes + 1`` refuses. ``Content-Length`` is
    deliberately never consulted: the far end picks it, so trusting it would let a hostile endpoint
    declare 10 bytes and send 10 GB.

    Raises :class:`ResponseTooLarge`, the same type the sync twin raises, so a caller's existing
    ``except Exception`` fail-silent path applies unchanged.
    """
    # A ``bytearray``, not ``bytes``, and that is not a style choice. ``bytes`` is immutable, so
    # ``body += chunk`` reallocates and re-copies everything accumulated so far — O(n^2) in the
    # number of reads. Because the read above is SHORT, the far end chooses that number: a sender
    # writing one byte per segment turns a 1 MiB body into ~1M copies of a growing buffer. Measured
    # through this function: 64 KiB took 0.13s, 128 KiB 0.82s, 256 KiB 3.68s. This is asyncio, so
    # that time is the WHOLE event loop — every other collector and the state loop stall behind one
    # hostile response. A cap that converts memory exhaustion into CPU exhaustion is not a fix.
    body = bytearray()
    while len(body) <= max_bytes:
        chunk = await content.read(max_bytes + 1 - len(body))
        if not chunk:
            return bytes(body)
        body.extend(chunk)
    raise ResponseTooLarge(f"{what} body exceeded {max_bytes} bytes")
