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

import os
import pathlib
import re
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


class _RetryExhausted(requests.RequestException):
    pass


def _retry_after(resp):
    try:
        value = int(str(resp.headers.get("Retry-After", "")).strip())
    except ValueError:
        return None
    return value if value >= 0 else None


def _get(url, budget=_RETRY_BUDGET_S):
    started = time.monotonic()
    attempts = 0
    delay = 1.0
    while True:
        attempts += 1
        try:
            resp = requests.get(url, timeout=15)
        except requests.RequestException as exc:
            elapsed = time.monotonic() - started
            if elapsed + delay > budget:
                raise _RetryExhausted(
                    f"RigForge's raw host could not be reached after {attempts} attempts "
                    f"over {elapsed:.1f}s: {exc}"
                ) from exc
            time.sleep(delay)
            delay = min(delay * 2, _RETRY_MAX_DELAY_S)
            continue
        if resp.status_code != 429 and resp.status_code < 500:
            return resp
        elapsed = time.monotonic() - started
        wait = _retry_after(resp)
        if wait is None or wait <= 0:
            wait = delay
        wait = min(wait, _RETRY_MAX_DELAY_S)
        if elapsed + wait > budget:
            raise _RetryExhausted(
                f"RigForge's raw host answered HTTP {resp.status_code} after {attempts} "
                f"attempts over {elapsed:.1f}s — throttled or unavailable, which says "
                f"nothing about the ref"
            )
        time.sleep(wait)
        delay = min(delay * 2, _RETRY_MAX_DELAY_S)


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


def _stub_requests_get(monkeypatch, responses):
    calls = []
    clock = [0.0]

    def fake_get(url, timeout=None):
        calls.append(url)
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response

    def fake_sleep(seconds):
        calls.append(seconds)
        clock[0] += seconds

    monkeypatch.setattr(requests, "get", fake_get)
    monkeypatch.setattr(time, "sleep", fake_sleep)
    monkeypatch.setattr(time, "monotonic", lambda: clock[0])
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
    with pytest.raises(_RetryExhausted, match="3 attempts over 3\\.0s") as caught:
        _get(_URL, budget=3)
    assert str(status) in str(caught.value)
    assert calls == [_URL, 1, _URL, 2, _URL]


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
    with pytest.raises(_RetryExhausted, match="3 attempts over 3\\.0s"):
        _get(_URL, budget=3)
    assert calls == [_URL, 1, _URL, 2, _URL]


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
