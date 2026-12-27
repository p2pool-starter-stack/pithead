"""The vendored RigForge contract is the bytes the appliance bakes, not a matching ref line (#1426).

`test_contract.py`'s sibling guard compares two hand-edited strings: PROVENANCE's `ref=` line
against `ARG RIGFORGE_REF`. Nothing there can see the fixture *content*, so a pin bump followed by
an edit to the one obvious line in PROVENANCE reads green over stale fixtures — and
`test_fake_matches_the_vendored_wire_contract` then measures our fake against a stale contract and
passes too, which makes the whole file's thesis silently false with every guard green.

No offline check can close that. The producer is the only authority on what it emitted at a ref, and
a digest recorded beside the bytes is a claim checked against itself — it stays true precisely when
the bytes were NOT re-copied. So this leg consults the producer.

It reads the ref out of the Dockerfile rather than out of PROVENANCE deliberately: the baked pin is
what the appliance actually ships against, and PROVENANCE is the claim under suspicion. That makes
this leg stand alone rather than inherit the sibling's blind spot.

The pin is a full sha, so content-at-ref is immutable: this answer only changes when the pin moves.
"""

import datetime
import email.utils
import os
import pathlib
import queue
import re
import socket
import threading
import time

import pytest
import requests

_HERE = pathlib.Path(__file__).resolve().parent
_REPO = _HERE.parents[2]
_CONTRACT = _HERE / "contract" / "v1"
_FILES = ("feed.json", "control-status.json")

# Single-file raw reads rather than the archive tarball os/rootfs/Dockerfile pulls: two small files
# instead of a whole tree, and the pinned sha makes the read reproducible either way.
_RAW = (
    "https://raw.githubusercontent.com/p2pool-starter-stack/rigforge/{ref}/tests/contract/v1/{name}"
)


def _baked_ref():
    """The ref the appliance bakes. Same parse as the sibling guard, on purpose — if this regex ever
    stops matching, both legs must say so rather than one quietly verifying nothing."""
    dockerfile = (_REPO / "os" / "rootfs" / "Dockerfile").read_text()
    baked = re.search(r"^ARG RIGFORGE_REF=(\S+)", dockerfile, re.M)
    assert baked, "RIGFORGE_REF not found in os/rootfs/Dockerfile — did the pin move or rename?"
    return baked.group(1)


_RETRY_BUDGET_S = 60.0
_RETRY_MAX_DELAY_S = 16.0
_REQUEST_TIMEOUT_S = 15.0


class _RetryExhausted(requests.RequestException):
    pass


def _retry_after(resp):
    value = str(resp.headers.get("Retry-After", "")).strip()
    if re.fullmatch(r"[0-9]+", value):
        return int(value)
    try:
        when = email.utils.parsedate_to_datetime(value)
    except (TypeError, ValueError):
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=datetime.UTC)
    return when.timestamp() - time.time()


def _fetch(url, remaining):
    outcome = queue.Queue()

    def run():
        try:
            outcome.put(requests.get(url, timeout=min(_REQUEST_TIMEOUT_S, remaining)))
        except Exception as exc:
            outcome.put(exc)

    threading.Thread(target=run, daemon=True).start()
    result = outcome.get(timeout=remaining)
    if isinstance(result, Exception):
        raise result
    return result


def _get(url, budget=_RETRY_BUDGET_S):
    started = time.monotonic()
    attempts = 0
    delay = 1.0
    problem = "gave no answer"
    while (remaining := budget - (time.monotonic() - started)) > 0:
        attempts += 1
        try:
            resp = _fetch(url, remaining)
        except queue.Empty:
            problem = "did not finish answering"
            break
        except requests.RequestException as exc:
            problem = f"could not be reached ({exc})"
            wait = delay
        else:
            if resp.status_code != 429 and resp.status_code < 500:
                return resp
            problem = (
                f"answered HTTP {resp.status_code} (throttled or unavailable, which says "
                f"nothing about the ref)"
            )
            requested = _retry_after(resp)
            wait = delay if requested is None else min(max(requested, 1), _RETRY_MAX_DELAY_S)
        if time.monotonic() - started + wait >= budget:
            break
        time.sleep(wait)
        delay = min(delay * 2, _RETRY_MAX_DELAY_S)
    raise _RetryExhausted(
        f"RigForge's raw host {problem} after {attempts} attempts "
        f"over {time.monotonic() - started:.1f}s"
    )


def test_vendored_contract_bytes_match_the_producer_at_the_baked_ref():
    ref = _baked_ref()
    for name in _FILES:
        try:
            resp = _get(_RAW.format(ref=ref, name=name))
        except requests.RequestException as exc:
            unproven = (
                f"could not verify tests/integration/fakes/contract/v1/{name} against the baked "
                f"pin {ref}: {exc}. The vendored fixtures are UNVERIFIED against their producer — "
                f"this run proves nothing about their freshness (#1426)."
            )
            if os.environ.get("CI") or os.environ.get("GITHUB_ACTIONS"):
                pytest.fail(unproven)
            pytest.skip(unproven)
        assert resp.status_code == 200, (
            f"RigForge at the baked pin {ref} does not serve tests/contract/v1/{name} "
            f"(HTTP {resp.status_code}). The vendored contract cannot be verified against the ref "
            f"the appliance bakes: check whether the pin moved to a ref predating the contract "
            f"fixtures, or whether they were renamed upstream (#1426)."
        )
        assert (_CONTRACT / name).read_bytes() == resp.content, (
            f"tests/integration/fakes/contract/v1/{name} is NOT what RigForge emits at the baked "
            f"pin {ref} — the fixtures are stale. Re-copy tests/contract/v1/{name} from RigForge at "
            f"that ref and update PROVENANCE. Until then every contract assertion in this directory "
            f"is measured against a wire shape no rig sends (#1426)."
        )


_URL = "https://example.invalid/contract.json"
_OUTCOMES = (pytest.fail.Exception, pytest.skip.Exception)


class _StubResponse:
    def __init__(self, status_code, content=b"", headers=None):
        self.status_code = status_code
        self.content = content
        self.headers = headers or {}


_EPOCH = 1_000_000


def _stub_requests_get(monkeypatch, responses, request_s=0.0, oversleep_s=0.0):
    calls = []
    clock = [0.0]

    def fake_get(url, timeout=None):
        calls.append(url)
        clock[0] += request_s
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response

    def fake_sleep(seconds):
        calls.append(seconds)
        clock[0] += seconds + oversleep_s

    monkeypatch.setattr(requests, "get", fake_get)
    monkeypatch.setattr(time, "sleep", fake_sleep)
    monkeypatch.setattr(time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(time, "time", lambda: _EPOCH + clock[0])
    return calls


@pytest.mark.parametrize("status", [429, 500, 503])
def test_get_retries_several_retryable_statuses_then_returns_200(monkeypatch, status):
    calls = _stub_requests_get(
        monkeypatch,
        [_StubResponse(status)] * 3 + [_StubResponse(200, b"payload")],
    )
    resp = _get(_URL)
    assert resp.status_code == 200
    assert resp.content == b"payload"
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


@pytest.mark.parametrize("status", [429, 503])
def test_get_persistent_retryable_status_raises_after_budget(monkeypatch, status):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(status)] * 10)
    with pytest.raises(_RetryExhausted, match="4 attempts over 7\\.0s") as caught:
        _get(_URL, budget=14)
    assert str(status) in str(caught.value)
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


def test_get_honours_retry_after(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [_StubResponse(503, headers={"Retry-After": "7"}), _StubResponse(200, b"payload")],
    )
    resp = _get(_URL)
    assert resp.status_code == 200
    assert calls == [_URL, 7, _URL]


def test_get_caps_a_long_retry_after(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [_StubResponse(429, headers={"Retry-After": "120"}), _StubResponse(200, b"payload")],
    )
    assert _get(_URL).status_code == 200
    assert calls == [_URL, _RETRY_MAX_DELAY_S, _URL]


@pytest.mark.parametrize(
    ("header", "wait"),
    [
        ("0", 1),
        (email.utils.formatdate(_EPOCH + 52, usegmt=True), 5),
        (email.utils.formatdate(_EPOCH, usegmt=True), 1),
    ],
    ids=["zero", "http-date", "past-http-date"],
)
def test_get_honours_retry_after_near_exhaustion(monkeypatch, header, wait):
    calls = _stub_requests_get(
        monkeypatch,
        [_StubResponse(503)] * 6
        + [_StubResponse(503, headers={"Retry-After": header}), _StubResponse(200, b"payload")],
    )
    assert _get(_URL).status_code == 200
    assert calls[-3:] == [_URL, wait, _URL]


def test_get_backs_off_on_an_unreadable_retry_after(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [_StubResponse(503, headers={"Retry-After": "soon"}), _StubResponse(200, b"payload")],
    )
    assert _get(_URL).status_code == 200
    assert calls == [_URL, 1, _URL]


def test_get_counts_request_time_against_the_budget(monkeypatch):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(503)] * 2, request_s=2.5)
    with pytest.raises(_RetryExhausted, match="1 attempts over 2\\.5s"):
        _get(_URL, budget=3)
    assert calls == [_URL]


def test_get_starts_no_request_after_an_oversleep(monkeypatch):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(503)] * 2, oversleep_s=10)
    with pytest.raises(_RetryExhausted, match="1 attempts over 11\\.0s"):
        _get(_URL, budget=3)
    assert calls == [_URL, 1]


def test_get_cuts_off_a_response_that_trickles_past_the_deadline(monkeypatch):
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    server = socket.create_server(("127.0.0.1", 0))
    server.settimeout(5)
    stop = threading.Event()

    def trickle():
        conn, _ = server.accept()
        with conn:
            conn.recv(4096)
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n")
            for _ in range(100):
                if stop.wait(0.05):
                    return
                conn.sendall(b"x")

    thread = threading.Thread(target=trickle, daemon=True)
    thread.start()
    started = time.monotonic()
    try:
        with pytest.raises(_RetryExhausted, match="1 attempts over"):
            _get(f"http://127.0.0.1:{server.getsockname()[1]}/", budget=0.5)
        assert time.monotonic() - started < 3
    finally:
        stop.set()
        thread.join()
        server.close()


def test_get_retries_exception_then_returns_200(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [requests.ConnectionError("unreachable"), _StubResponse(200, b"payload")],
    )
    resp = _get(_URL)
    assert resp.status_code == 200
    assert calls == [_URL, 1, _URL]


def test_get_persistent_exception_raises_after_budget(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [requests.ConnectionError("unreachable")] * 10,
    )
    with pytest.raises(_RetryExhausted, match="4 attempts over 7\\.0s"):
        _get(_URL, budget=14)
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


@pytest.mark.parametrize("status", [200, 403, 404])
def test_get_does_not_retry_other_statuses(monkeypatch, status):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(status)])
    resp = _get(_URL)
    assert resp.status_code == status
    assert calls == [_URL]


def test_check_retries_transient_503_then_passes(monkeypatch):
    responses = []
    for name in _FILES:
        responses.extend([_StubResponse(503)] * 3)
        responses.append(_StubResponse(200, (_CONTRACT / name).read_bytes()))
    calls = _stub_requests_get(monkeypatch, responses)
    test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    urls = [call for call in calls if isinstance(call, str)]
    waits = [call for call in calls if isinstance(call, (int, float))]
    assert len(urls) == 4 * len(_FILES)
    assert waits == [1, 2, 4] * len(_FILES)


def _persistent_503_responses():
    return [_StubResponse(503)] * 7


def test_check_persistent_503_fails_in_ci(monkeypatch):
    monkeypatch.setenv("CI", "1")
    _stub_requests_get(monkeypatch, _persistent_503_responses())
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.fail.Exception
    assert "7 attempts over 47.0s" in str(caught.value)


def test_check_persistent_503_skips_locally(monkeypatch):
    monkeypatch.delenv("CI", raising=False)
    monkeypatch.delenv("GITHUB_ACTIONS", raising=False)
    _stub_requests_get(monkeypatch, _persistent_503_responses())
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.skip.Exception
    assert "7 attempts over 47.0s" in str(caught.value)


def test_check_404_still_fails(monkeypatch):
    _stub_requests_get(monkeypatch, [_StubResponse(404)])
    with pytest.raises(AssertionError, match="does not serve"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()


def test_check_mismatched_bytes_still_fail(monkeypatch):
    _stub_requests_get(monkeypatch, [_StubResponse(200, b"stale")])
    with pytest.raises(AssertionError, match="NOT what RigForge emits"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
