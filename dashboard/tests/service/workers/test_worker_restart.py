from datetime import UTC, datetime, timedelta
from functools import partial

import pytest

from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.service.workers.worker_restart import supports_restart
from mining_dashboard.web.views.worker_detail import build_worker_detail


def _feed(version, age_s=0):
    stamp = (datetime.now(UTC) - timedelta(seconds=age_s)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {"version": version, "generated_at": stamp}


@pytest.mark.parametrize(
    ("rigforge", "expected"),
    [
        (partial(_feed, "1.20.0"), True),
        (partial(_feed, "v1.20.0"), True),
        (partial(_feed, "1.21.3"), True),
        (partial(_feed, "1.22.0"), True),
        (partial(_feed, "2.0.0"), True),
        (partial(_feed, "1.19.9"), False),
        (partial(_feed, "1.19.0"), False),
        (partial(_feed, "garbage"), False),
        (lambda: {"generated_at": _feed("1.20.0")["generated_at"]}, False),
        ({"version": "1.20.0"}, False),
        (partial(_feed, "1.20.0", age_s=3600), False),
        (None, False),
        ("1.20.0", False),
    ],
)
def test_restart_is_offered_only_for_a_fresh_report_of_a_release_with_the_verb(rigforge, expected):
    report = rigforge() if callable(rigforge) else rigforge
    assert supports_restart(report) is expected


@pytest.mark.parametrize(("version", "expected"), [("1.20.0", True), ("1.19.0", False)])
def test_worker_detail_reports_whether_the_rig_can_restart(monkeypatch, version, expected):
    from mining_dashboard.web.views import views

    monkeypatch.setattr(views.config, "DASHBOARD_WORKERS", [{"name": "rig1", "host": "10.0.0.9"}])
    monkeypatch.setattr(views.config, "DASHBOARD_CONTROL_ENABLED", True)
    sm = StateManager(db_path=":memory:")
    try:
        workers = [{"name": "rig1", "status": "online", "h60": 1, "rigforge": _feed(version)}]
        detail = build_worker_detail("rig1", {"workers": workers}, sm)
        gone = build_worker_detail("ghost", {"workers": workers}, sm)
    finally:
        sm.close()
    assert detail["restart_supported"] is expected
    assert gone["restart_supported"] is False


def test_a_restart_does_not_start_a_new_config_version_in_the_hashrate_history():
    sm = StateManager(db_path=":memory:")
    try:
        sm.add_worker_config_version("rig1", "cfg", "applied", {"DONATION": 1}, None, ts=1.0)
        sm.add_worker_config_version(
            "rig1", "again", "applied", {}, None, ts=2.0, change_type="restart"
        )
        assert [v["change_id"] for v in sm.get_worker_hashrate_by_config("rig1")] == ["cfg"]
    finally:
        sm.close()
