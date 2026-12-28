from datetime import UTC, datetime

from mining_dashboard.web.views.infra_views import appliance_update_for
from mining_dashboard.web.views.infra_views import build_workers
from mining_dashboard.web.views.infra_views import rigforge_update_for

_REL = {"tag": "v1.11.2", "url": "https://h/v1.11.2"}
_CALLOUT = {"available": True, "latest": "v1.11.2", "url": "https://h/v1.11.2"}
_PITHEAD_REL = {"tag": "v2.1.0", "url": "https://h/v2.1.0"}
_OS_CALLOUT = {"available": True, "latest": "v2.1.0", "url": "https://h/v2.1.0", "kind": "os"}
_RF_CALLOUT = {"available": True, "latest": "v1.11.2", "url": "https://h/v1.11.2", "kind": "rigforge"}


def _worker(**rf_extra):
    feed = {
        "generated_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "version": "1.11.0",
        **rf_extra,
    }
    return {"name": "rig1", "status": "online", "rigforge": feed}


def test_appliance_rig_never_gets_the_callout():
    assert rigforge_update_for(_worker(appliance=True), _REL) is None


def test_non_appliance_rig_behind_still_gets_the_callout():
    assert rigforge_update_for(_worker(appliance=False), _REL) == {**_CALLOUT, "kind": "rigforge"}


def test_key_absent_still_gets_the_callout():
    assert rigforge_update_for(_worker(), _REL) == {**_CALLOUT, "kind": "rigforge"}


def test_appliance_behind_os_release_gets_os_callout():
    assert appliance_update_for(_worker(appliance=True, os_version="2.0.0"), _PITHEAD_REL) == _OS_CALLOUT


def test_appliance_on_os_release_gets_no_callout():
    assert appliance_update_for(_worker(appliance=True, os_version="2.1.0"), _PITHEAD_REL) is None


def test_appliance_without_os_version_gets_no_callout():
    assert appliance_update_for(_worker(appliance=True), _PITHEAD_REL) is None


def test_non_appliance_gets_no_os_callout():
    assert appliance_update_for(_worker(appliance=False, os_version="2.0.0"), _PITHEAD_REL) is None


def test_build_workers_prefers_os_callout_for_appliance():
    worker = {**_worker(appliance=True, os_version="2.0.0"), "ip": "10.0.0.1", "active_pool": ""}
    rows = build_workers([worker], _REL, _PITHEAD_REL)
    assert rows[0]["rigforge_update"] == _OS_CALLOUT


def test_build_workers_keeps_rigforge_callout_for_diy():
    worker = {**_worker(appliance=False), "ip": "10.0.0.2", "active_pool": ""}
    rows = build_workers([worker], _REL, _PITHEAD_REL)
    assert rows[0]["rigforge_update"] == _RF_CALLOUT
