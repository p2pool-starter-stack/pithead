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

import email.utils
import os
import pathlib
import re
import socket
import sys
import threading
import time

import contract_fetch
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


def test_vendored_contract_bytes_match_the_producer_at_the_baked_ref():
    ref = _baked_ref()
    for name in _FILES:
        try:
            resp = contract_fetch.get(_RAW.format(ref=ref, name=name))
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


def _stub_fetch(monkeypatch, responses, request_s=0.0, oversleep_s=0.0):
    calls = []
    clock = [0.0]

    def fake_fetch(url, remaining):
        calls.append(url)
        clock[0] += request_s
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response

    def fake_sleep(seconds):
        calls.append(seconds)
        clock[0] += seconds + oversleep_s

    monkeypatch.setattr(contract_fetch, "fetch", fake_fetch)
    monkeypatch.setattr(time, "sleep", fake_sleep)
    monkeypatch.setattr(time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(time, "time", lambda: _EPOCH + clock[0])
    return calls


@pytest.mark.parametrize("status", [429, 500, 503])
def test_get_retries_several_retryable_statuses_then_returns_200(monkeypatch, status):
    calls = _stub_fetch(
        monkeypatch,
        [_StubResponse(status)] * 3 + [_StubResponse(200, b"payload")],
    )
    resp = contract_fetch.get(_URL)
    assert resp.status_code == 200
    assert resp.content == b"payload"
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


@pytest.mark.parametrize("status", [429, 503])
def test_get_persistent_retryable_status_raises_after_budget(monkeypatch, status):
    calls = _stub_fetch(monkeypatch, [_StubResponse(status)] * 10)
    with pytest.raises(contract_fetch.RetryExhausted, match="4 attempts over 7\\.0s") as caught:
        contract_fetch.get(_URL, budget=14)
    assert str(status) in str(caught.value)
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


def test_get_honours_retry_after(monkeypatch):
    calls = _stub_fetch(
        monkeypatch,
        [_StubResponse(503, headers={"Retry-After": "7"}), _StubResponse(200, b"payload")],
    )
    resp = contract_fetch.get(_URL)
    assert resp.status_code == 200
    assert calls == [_URL, 7, _URL]


def test_get_caps_a_long_retry_after(monkeypatch):
    calls = _stub_fetch(
        monkeypatch,
        [_StubResponse(429, headers={"Retry-After": "120"}), _StubResponse(200, b"payload")],
    )
    assert contract_fetch.get(_URL).status_code == 200
    assert calls == [_URL, contract_fetch.RETRY_MAX_DELAY_S, _URL]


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
    calls = _stub_fetch(
        monkeypatch,
        [_StubResponse(503)] * 6
        + [_StubResponse(503, headers={"Retry-After": header}), _StubResponse(200, b"payload")],
    )
    assert contract_fetch.get(_URL).status_code == 200
    assert calls[-3:] == [_URL, wait, _URL]


@pytest.mark.parametrize("value", ["9" * 4301, "Mon, 01 Jan " + "9" * 20 + " 00:00:00 GMT"])
def test_check_reports_an_oversized_retry_after_as_unverified(monkeypatch, value):
    monkeypatch.setenv("CI", "1")
    _stub_fetch(monkeypatch, [_StubResponse(503, headers={"Retry-After": value})] * 7)
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.fail.Exception


def test_get_backs_off_on_an_unreadable_retry_after(monkeypatch):
    calls = _stub_fetch(
        monkeypatch,
        [_StubResponse(503, headers={"Retry-After": "soon"}), _StubResponse(200, b"payload")],
    )
    assert contract_fetch.get(_URL).status_code == 200
    assert calls == [_URL, 1, _URL]


def test_get_counts_request_time_against_the_budget(monkeypatch):
    calls = _stub_fetch(monkeypatch, [_StubResponse(503)] * 2, request_s=2.5)
    with pytest.raises(contract_fetch.RetryExhausted, match="1 attempts over 2\\.5s"):
        contract_fetch.get(_URL, budget=3)
    assert calls == [_URL]


def test_get_refuses_an_answer_that_arrives_after_the_deadline(monkeypatch):
    calls = _stub_fetch(monkeypatch, [_StubResponse(200, b"payload")], request_s=4)
    with pytest.raises(
        contract_fetch.RetryExhausted, match="answered too late after 1 attempts over 4\\.0s"
    ):
        contract_fetch.get(_URL, budget=3)
    assert calls == [_URL]


def test_get_starts_no_request_after_an_oversleep(monkeypatch):
    calls = _stub_fetch(monkeypatch, [_StubResponse(503)] * 2, oversleep_s=10)
    with pytest.raises(contract_fetch.RetryExhausted, match="1 attempts over 11\\.0s"):
        contract_fetch.get(_URL, budget=3)
    assert calls == [_URL, 1]


def _serve_once(monkeypatch, answer):
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    server = socket.create_server(("127.0.0.1", 0))
    server.settimeout(30)

    def serve():
        with server:
            conn, _ = server.accept()
        with conn:
            conn.recv(4096)
            answer(conn)

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    return f"http://127.0.0.1:{server.getsockname()[1]}/", thread


@pytest.mark.parametrize(
    "head",
    [b"HTTP/1.1 200 OK\r\nX-Pad: ", b"HTTP/1.1 200 OK\r\nContent-Length: 9999\r\n\r\n"],
    ids=["headers", "body"],
)
def test_get_stops_reading_a_trickled_answer_at_the_deadline(monkeypatch, head):
    hung_up = threading.Event()

    def trickle(conn):
        conn.sendall(head)
        for _ in range(400):
            time.sleep(0.05)
            try:
                conn.sendall(b"x")
            except OSError:
                hung_up.set()
                return

    url, _ = _serve_once(monkeypatch, trickle)
    started = time.monotonic()
    with pytest.raises(
        contract_fetch.RetryExhausted, match="still answering at the deadline after 1 attempts"
    ):
        contract_fetch.get(url, budget=5)
    assert time.monotonic() - started < 10
    assert hung_up.wait(5)


def test_fetch_returns_the_status_retry_after_and_exact_bytes(monkeypatch):
    body = b"\x00line\r\n\xff\n"
    answer = b"HTTP/1.1 503 Busy\r\nretry-after: 7\r\nContent-Length: %d\r\n\r\n" % len(body)
    url, thread = _serve_once(monkeypatch, lambda conn: conn.sendall(answer + body))
    resp = contract_fetch.fetch(url, 30)
    thread.join(5)
    assert (resp.status_code, resp.headers["Retry-After"], resp.content) == (503, "7", body)


def test_fetch_reports_a_transport_failure_as_unreachable(monkeypatch):
    url, thread = _serve_once(monkeypatch, lambda conn: None)
    with pytest.raises(requests.ConnectionError):
        contract_fetch.fetch(url, 30)
    thread.join(5)


@pytest.mark.parametrize("location", [b"http://[bad/", b"http://h:99999999/"])
def test_fetch_reports_a_malformed_redirect_as_unreachable(monkeypatch, location):
    answer = b"HTTP/1.1 302 Found\r\nLocation: " + location + b"\r\nContent-Length: 0\r\n\r\n"
    url, thread = _serve_once(monkeypatch, lambda conn: conn.sendall(answer))
    with pytest.raises(requests.ConnectionError):
        contract_fetch.fetch(url, 30)
    thread.join(5)


@pytest.mark.parametrize(
    ("end", "status", "error"),
    [("echo broken >&2; exit 1", 1, "broken"), ("kill -KILL $$", -9, "")],
    ids=["exit", "signal"],
)
def test_fetch_reports_a_crashed_process_with_its_exit_status(
    monkeypatch, tmp_path, end, status, error
):
    child = tmp_path / "child"
    child.write_text(f"#!/bin/sh\n{end}\n")
    child.chmod(0o755)
    monkeypatch.setattr(sys, "executable", str(child))
    with pytest.raises(RuntimeError) as caught:
        contract_fetch.fetch(_URL, 30)
    assert str(caught.value) == (
        f"the contract fetch process failed with exit status {status}: {error}"
    )


def test_check_errors_on_a_crashed_fetch_without_retrying_or_skipping(monkeypatch):
    monkeypatch.delenv("CI", raising=False)
    monkeypatch.delenv("GITHUB_ACTIONS", raising=False)
    calls = _stub_fetch(monkeypatch, [RuntimeError("crashed")])
    with pytest.raises((RuntimeError, *_OUTCOMES), match="crashed") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is RuntimeError
    assert len(calls) == 1


def test_get_retries_exception_then_returns_200(monkeypatch):
    calls = _stub_fetch(
        monkeypatch,
        [requests.ConnectionError("unreachable"), _StubResponse(200, b"payload")],
    )
    resp = contract_fetch.get(_URL)
    assert resp.status_code == 200
    assert calls == [_URL, 1, _URL]


def test_get_persistent_exception_raises_after_budget(monkeypatch):
    calls = _stub_fetch(
        monkeypatch,
        [requests.ConnectionError("unreachable")] * 10,
    )
    with pytest.raises(contract_fetch.RetryExhausted, match="4 attempts over 7\\.0s"):
        contract_fetch.get(_URL, budget=14)
    assert calls == [_URL, 1, _URL, 2, _URL, 4, _URL]


@pytest.mark.parametrize("status", [200, 403, 404])
def test_get_does_not_retry_other_statuses(monkeypatch, status):
    calls = _stub_fetch(monkeypatch, [_StubResponse(status)])
    resp = contract_fetch.get(_URL)
    assert resp.status_code == status
    assert calls == [_URL]


def test_check_retries_transient_503_then_passes(monkeypatch):
    responses = []
    for name in _FILES:
        responses.extend([_StubResponse(503)] * 3)
        responses.append(_StubResponse(200, (_CONTRACT / name).read_bytes()))
    calls = _stub_fetch(monkeypatch, responses)
    test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    urls = [call for call in calls if isinstance(call, str)]
    waits = [call for call in calls if isinstance(call, (int, float))]
    assert len(urls) == 4 * len(_FILES)
    assert waits == [1, 2, 4] * len(_FILES)


def _persistent_503_responses():
    return [_StubResponse(503)] * 7


def test_check_persistent_503_fails_in_ci(monkeypatch):
    monkeypatch.setenv("CI", "1")
    _stub_fetch(monkeypatch, _persistent_503_responses())
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.fail.Exception
    assert "7 attempts over 47.0s" in str(caught.value)


def test_check_persistent_503_skips_locally(monkeypatch):
    monkeypatch.delenv("CI", raising=False)
    monkeypatch.delenv("GITHUB_ACTIONS", raising=False)
    _stub_fetch(monkeypatch, _persistent_503_responses())
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.skip.Exception
    assert "7 attempts over 47.0s" in str(caught.value)


def test_check_404_still_fails(monkeypatch):
    _stub_fetch(monkeypatch, [_StubResponse(404)])
    with pytest.raises(AssertionError, match="does not serve"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()


def test_check_mismatched_bytes_still_fail(monkeypatch):
    _stub_fetch(monkeypatch, [_StubResponse(200, b"stale")])
    with pytest.raises(AssertionError, match="NOT what RigForge emits"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
