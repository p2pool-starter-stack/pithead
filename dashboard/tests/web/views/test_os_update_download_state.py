import json

import pytest

import mining_dashboard.web.views.views as views
from mining_dashboard.web.views.views import build_state


@pytest.mark.parametrize(
    "state",
    [
        {"step": "downloading", "version": "v9.9.9", "bytes": 300, "total": 1000, "ts": 1},
        {"step": "downloaded", "version": "v9.9.9", "bytes": 1000, "total": 1000, "ts": 2},
        {
            "step": "idle",
            "version": "v9.9.9",
            "outcome": "failed",
            "bytes": 300,
            "total": 1000,
            "error": "the download failed over Tor",
            "ts": 3,
        },
    ],
)
def test_download_progress_and_outcome_ride_the_snapshot(
    _data, _state_mgr, tmp_path, monkeypatch, state
):
    p = tmp_path / "os-update-state.json"
    p.write_text(json.dumps(state))
    monkeypatch.setattr(views.config, "OS_UPDATE_STATE_PATH", str(p))
    assert build_state(_data(), _state_mgr(), "all")["os_update"] == state
