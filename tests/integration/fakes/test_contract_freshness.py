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


def _get(url):
    for attempt in range(2):
        try:
            resp = requests.get(url, timeout=15)
        except requests.RequestException:
            if attempt:
                raise
        else:
            if resp.status_code != 429 and resp.status_code < 500:
                return resp
        if attempt:
            return resp
        time.sleep(1)


def test_vendored_contract_bytes_match_the_producer_at_the_baked_ref():
    """Byte-compare tests/integration/fakes/contract/v1/ against RigForge at the baked pin (#1426).

    Failing to REACH the producer and the producer DISAGREEING with us are different findings and
    are treated differently — that split is the whole point of the leg, and the failure this file
    exists to prevent is a guard whose green means less than a reader thinks. Reachability is our
    own, which offline development is allowed and a release gate is NOT: it skips locally and FAILS
    in CI, because a producer we could not reach must never be read as one we agreed with. A pin
    statement is a real red, everywhere.

    THE STATUS CODE DOES NOT MAP ONTO THAT SPLIT BY ITSELF (#1576). A 429 is throttling and a 5xx is
    the CDN having a bad minute: both are transport wearing a status code, both say nothing about
    the ref, and filing them under the pin sends whoever reads the failure — at 3am — to check a pin
    that never moved. A 404 is the one that really is a pin statement: that ref does not serve these
    files. 403 is deliberately NOT reclassified, being ambiguous between throttling and the
    repository becoming unreadable; the louder branch is the safer home for a status we have never
    observed.
    """
    ref = _baked_ref()
    for name in _FILES:
        try:
            resp = _get(_RAW.format(ref=ref, name=name))
            # Raised into the handler that already exists rather than given a branch of its own, so
            # there is structurally ONE reachability policy here instead of two kept in step by
            # hand. HTTPError is a RequestException, and `_get` has already returned, so this adds
            # no retry.
            if resp.status_code == 429 or resp.status_code >= 500:
                raise requests.HTTPError(
                    f"RigForge's raw host answered HTTP {resp.status_code} — throttled or "
                    f"unavailable, which says nothing about the ref"
                )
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
    def __init__(self, status_code, content=b""):
        self.status_code = status_code
        self.content = content


def _stub_requests_get(monkeypatch, responses):
    calls = []

    def fake_get(url, timeout=None):
        calls.append(url)
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response

    monkeypatch.setattr(requests, "get", fake_get)
    monkeypatch.setattr(time, "sleep", calls.append)
    return calls


@pytest.mark.parametrize("status", [429, 500, 503])
def test_get_retries_retryable_status_then_returns_200(monkeypatch, status):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(status), _StubResponse(200, b"payload")])
    resp = _get(_URL)
    assert resp.status_code == 200
    assert resp.content == b"payload"
    assert calls == [_URL, 1, _URL]


@pytest.mark.parametrize("status", [429, 503])
def test_get_persistent_retryable_status_returns_after_one_retry(monkeypatch, status):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(status), _StubResponse(status)])
    resp = _get(_URL)
    assert resp.status_code == status
    assert calls == [_URL, 1, _URL]


def test_get_retries_exception_then_returns_200(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [requests.ConnectionError("unreachable"), _StubResponse(200, b"payload")],
    )
    resp = _get(_URL)
    assert resp.status_code == 200
    assert calls == [_URL, 1, _URL]


def test_get_persistent_exception_propagates_after_one_retry(monkeypatch):
    calls = _stub_requests_get(
        monkeypatch,
        [requests.ConnectionError("unreachable"), requests.ConnectionError("unreachable")],
    )
    with pytest.raises(requests.ConnectionError):
        _get(_URL)
    assert calls == [_URL, 1, _URL]


@pytest.mark.parametrize("status", [200, 403, 404])
def test_get_does_not_retry_other_statuses(monkeypatch, status):
    calls = _stub_requests_get(monkeypatch, [_StubResponse(status)])
    resp = _get(_URL)
    assert resp.status_code == status
    assert calls == [_URL]


def test_check_retries_transient_503_then_passes(monkeypatch):
    responses = []
    for name in _FILES:
        responses.append(_StubResponse(503))
        responses.append(_StubResponse(200, (_CONTRACT / name).read_bytes()))
    calls = _stub_requests_get(monkeypatch, responses)
    test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert len(calls) == 3 * len(_FILES)
    assert calls[1::3] == [1] * len(_FILES)


def test_check_persistent_503_fails_in_ci(monkeypatch):
    monkeypatch.setenv("CI", "1")
    _stub_requests_get(monkeypatch, [_StubResponse(503), _StubResponse(503)])
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.fail.Exception


def test_check_persistent_503_skips_locally(monkeypatch):
    monkeypatch.delenv("CI", raising=False)
    monkeypatch.delenv("GITHUB_ACTIONS", raising=False)
    _stub_requests_get(monkeypatch, [_StubResponse(503), _StubResponse(503)])
    with pytest.raises(_OUTCOMES, match="could not verify") as caught:
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
    assert caught.type is pytest.skip.Exception


def test_check_404_still_fails(monkeypatch):
    _stub_requests_get(monkeypatch, [_StubResponse(404)])
    with pytest.raises(AssertionError, match="does not serve"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()


def test_check_mismatched_bytes_still_fail(monkeypatch):
    _stub_requests_get(monkeypatch, [_StubResponse(200, b"stale")])
    with pytest.raises(AssertionError, match="NOT what RigForge emits"):
        test_vendored_contract_bytes_match_the_producer_at_the_baked_ref()
