import pytest

from mining_dashboard.service.workers.worker_adopt import validate_worker_replacement

OLD_ID, NEW_ID = "a" * 32, "b" * 32
SENTINEL = {"__secret__": True}
RIG1 = {"name": "rig1", "host": "10.0.0.9", "token": SENTINEL, "rig_id": OLD_ID, "watts": 90}
RIG2 = {"name": "rig2", "host": "10.0.0.8", "token": SENTINEL, "rig_id": "c" * 32}
SWAPPED = {**RIG1, "host": "10.0.0.10", "token": "new-token", "rig_id": NEW_ID}


def _cfg(*entries):
    return {"workers": {"list": list(entries)}}


def _check(*staged, live=(RIG1, RIG2)):
    return validate_worker_replacement(_cfg(*live), _cfg(*staged))


@pytest.mark.parametrize(
    "new",
    [SWAPPED, {**SWAPPED, "host": RIG1["host"], "port": 9000, "api_token": "new-read"}],
)
def test_single_entry_replacement_is_accepted(new):
    assert _check(new, RIG2) == ""


def test_changes_that_move_no_recorded_id_are_not_replacements():
    assert _check(RIG1, RIG2) == ""
    assert _check({**RIG1, "host": "10.0.0.11"}, RIG2) == ""
    assert _check(RIG2, RIG1) == ""
    assert _check(RIG2) == ""


@pytest.mark.parametrize(
    ("staged", "message"),
    [
        (({**SWAPPED, "rig_id": "B" * 32}, RIG2), "rig_id must be"),
        (({k: v for k, v in SWAPPED.items() if k != "rig_id"}, RIG2), "no rig_id"),
        (({**SWAPPED, "rig_id": RIG2["rig_id"]}, RIG2), "already has that rig_id"),
        ((SWAPPED, RIG2, {**RIG2, "name": "rig3"}), "changes length"),
        ((SWAPPED,), "changes length"),
        ((SWAPPED, {**RIG2, "host": "10.0.0.12"}), "more than one entry"),
        ((SWAPPED, {**RIG2, "rig_id": "d" * 32}), "more than one entry"),
        ((RIG2, SWAPPED), "more than one entry"),
        (({**SWAPPED, "watts": 91}, RIG2), "other settings change too: watts"),
        (({**SWAPPED, "token": SENTINEL}, RIG2), "token is required"),
        (({k: v for k, v in SWAPPED.items() if k != "token"}, RIG2), "token is required"),
        (({**SWAPPED, "api_token": SENTINEL}, RIG2), "old stick's credential"),
        (({**SWAPPED, "host": "127.0.0.1"}, RIG2), "resolves inside"),
    ],
)
def test_every_other_shape_is_refused(staged, message):
    assert message in _check(*staged)
