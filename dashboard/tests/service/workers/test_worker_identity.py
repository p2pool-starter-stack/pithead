import asyncio
import json
from unittest.mock import MagicMock

import pytest

from mining_dashboard.client import xmrig_client
from mining_dashboard.service import control_service
from mining_dashboard.service.data_helpers import _merge_direct_stats
from mining_dashboard.service.data_service import DataService
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.service.workers import worker_identity, worker_identity_poll
from mining_dashboard.service.workers.worker_identity import (
    IDENTITY_WINDOW_S,
    RigIdentityTracker,
)

RIG = "a" * 32
NEW_RIG = "b" * 32
HINTS_A = {"mac": "aa:aa", "board_uuid": None, "cpu_model": "A72"}
HINTS_B = {"mac": "bb:bb", "board_uuid": None, "cpu_model": "A72"}
MINERS_FORMAT = ["id", "ip", "tx", "rx", "state", "diff", "user", "password", "rig_id", "agent"]


def _row(ip, name="rig1"):
    return {"name": name, "ip": ip, "status": "online", "uptime": 5}


def _reply(hints=None, rig_id=RIG):
    return {
        "api_ok": True,
        "rigforge": {"rig_id": rig_id, "identity": hints, "version": "v1.19.0"},
    }


def _miner(ip, rig_id=None, user="rig1"):
    return [1, ip, 0, 0, 4, 1000000, user, "x", rig_id, "xmrig/6.26.0"]


def _miners(*connections):
    return {"format": MINERS_FORMAT, "miners": [list(c) for c in connections]}


@pytest.fixture
def svc(monkeypatch):
    sm = StateManager(db_path=":memory:")
    monkeypatch.setattr(xmrig_client, "WORKER_ENDPOINTS", [])
    monkeypatch.setattr(worker_identity, "_faulted_names", frozenset())
    yield DataService(sm, MagicMock(), MagicMock())
    sm.close()


def _poll(svc, rows, replies, now, miners=None):
    asyncio.run(worker_identity_poll.observe_poll(svc, rows, replies, miners, now=now))
    merged = _merge_direct_stats([dict(r) for r in rows], replies, "3333")
    return worker_identity.mark_duplicates(svc, merged, now=now)


class TestTracker:
    def test_two_sources_within_the_window_raise_the_fault(self):
        t = RigIdentityTracker()
        t.observe(RIG, "10.0.0.1", None, 100)
        assert not t.faulted(RIG, 100)
        t.observe(RIG, "10.0.0.2", None, 101)
        assert t.faulted(RIG, 101)

    def test_fault_decays_when_one_source_goes_quiet(self):
        t = RigIdentityTracker()
        t.observe(RIG, "10.0.0.1", None, 100)
        t.observe(RIG, "10.0.0.2", None, 100)
        later = 100 + IDENTITY_WINDOW_S + 1
        t.observe(RIG, "10.0.0.1", None, later)
        assert not t.faulted(RIG, later)

    def test_a_credential_change_clears_the_fault(self):
        t = RigIdentityTracker()
        t.observe(RIG, "10.0.0.1", "old", 100)
        t.observe(RIG, "10.0.0.2", "old", 100)
        assert t.faulted(RIG, 100)
        t.observe(RIG, "10.0.0.1", "new", 101)
        assert not t.faulted(RIG, 101)

    def test_one_source_with_changing_hints_is_moved_not_a_fault(self):
        t = RigIdentityTracker()
        assert t.moved(RIG, "10.0.0.1", (("mac", "aa"),), None, 100) is False
        assert t.moved(RIG, "10.0.0.1", (("mac", "bb"),), None, 101) is True
        assert not t.faulted(RIG, 101)

    def test_a_fingerprint_change_after_the_window_is_moved(self):
        t = RigIdentityTracker()
        t.moved(RIG, "10.0.0.1", (("mac", "aa"),), None, 100)
        t.sweep(100 + IDENTITY_WINDOW_S + 500)
        assert t.moved(RIG, "10.0.0.1", (("mac", "bb"),), None, 100 + IDENTITY_WINDOW_S + 500)

    def test_remembered_fingerprints_are_bounded(self, monkeypatch):
        monkeypatch.setattr(worker_identity, "_MAX_REMEMBERED", 4)
        t = RigIdentityTracker()
        for i in range(20):
            t.moved(f"{i:032x}", "10.0.0.1", (("mac", "aa"),), None, 100 + i)
        assert len(t._fingerprints) == 4

    def test_the_moved_clock_map_is_bounded(self, monkeypatch):
        monkeypatch.setattr(worker_identity, "_MAX_REMEMBERED", 4)
        t = RigIdentityTracker()
        for i in range(20):
            rig = f"{i:032x}"
            t.moved(rig, "10.0.0.1", (("mac", "aa"),), None, 100)
            t.moved(rig, "10.0.0.1", (("mac", "bb"),), None, 101)
        assert len(t._moved_at) == 4

    def test_remembered_reported_ids_are_bounded(self, monkeypatch):
        monkeypatch.setattr(worker_identity, "_MAX_REMEMBERED", 4)
        t = RigIdentityTracker()
        for i in range(20):
            t.reported_id(f"rig{i}", f"{i:032x}")
        assert len(t._reported) == 4
        assert t.reported_id("rig19", None) == f"{19:032x}"
        assert t.reported_id("rig0", None) is None


class TestPoll:
    def test_two_simulated_sources_raise_and_decay(self, svc):
        rows = [_row("10.0.0.1"), _row("10.0.0.2", name="rig1b")]
        miners = _miners(_miner("10.0.0.1"), _miner("10.0.0.2", user="rig1b"))
        marked = _poll(svc, rows, [_reply(), _reply()], 1000, miners=miners)
        assert all(w["duplicate_identity"] for w in marked)
        assert worker_identity._faulted_names == {"rig1", "rig1b"}
        quiet = 1000 + IDENTITY_WINDOW_S + 1
        marked = _poll(svc, rows[:1], [_reply()], quiet, miners=_miners(_miner("10.0.0.1")))
        assert not marked[0]["duplicate_identity"]
        assert worker_identity._faulted_names == frozenset()

    def test_an_offline_or_unanswered_row_is_not_a_source(self, svc):
        rows = [_row("10.0.0.1"), dict(_row("10.0.0.2", name="rig1b"), status="offline")]
        miners = _miners(_miner("10.0.0.1"), _miner("10.0.0.2", user="rig1b"))
        marked = _poll(svc, rows, [_reply(), _reply()], 1000, miners=miners)
        assert not any(w["duplicate_identity"] for w in marked)
        marked = _poll(svc, [_row("10.0.0.3", name="rig3")], [{"api_ok": False}], 1001)
        assert not marked[0]["duplicate_identity"]

    def test_a_clone_pair_with_a_stratum_rig_id_raises_from_that_key(self, svc):
        miners = _miners(
            _miner("10.0.0.1", rig_id="farm-a", user="4Awallet"),
            _miner("10.0.0.2", rig_id="farm-a", user="4Awallet"),
        )
        marked = _poll(svc, [_row("10.0.0.2", name="farm-a")], [_reply()], 1000, miners=miners)
        assert marked[0]["duplicate_identity"]
        assert worker_identity._faulted_names == {"farm-a"}

    def test_two_connections_from_one_machine_are_not_a_fault(self, svc):
        miners = _miners(_miner("10.0.0.1"), _miner("10.0.0.1"))
        marked = _poll(svc, [_row("10.0.0.1")], [_reply()], 1000, miners=miners)
        assert not marked[0]["duplicate_identity"]

    def test_a_stale_row_ip_is_not_a_source(self, svc):
        miners = _miners(_miner("10.0.0.1"))
        marked = _poll(svc, [_row("10.0.0.2")], [_reply()], 1000, miners=miners)
        assert not marked[0]["duplicate_identity"]

    def test_the_same_machine_with_two_ephemeral_ports_is_not_a_fault(self, svc):
        miners = _miners(_miner("10.0.0.1:5555"), _miner("10.0.0.1:6666"))
        marked = _poll(svc, [_row("10.0.0.1")], [_reply()], 1000, miners=miners)
        assert not marked[0]["duplicate_identity"]

    def test_the_fault_survives_a_failed_miners_fetch(self, svc, monkeypatch):
        miners = _miners(_miner("10.0.0.1"), _miner("10.0.0.2"))
        marked = _poll(svc, [_row("10.0.0.2")], [_reply()], 1000, miners=miners)
        assert marked[0]["duplicate_identity"]
        svc.proxy_client.get_miners.side_effect = RuntimeError("proxy down")
        marked = _poll(svc, [_row("10.0.0.2")], [_reply()], 1001)
        svc.proxy_client.get_miners.assert_called_once()
        assert marked[0]["duplicate_identity"]

    def test_a_failed_feed_probe_keeps_the_name_faulted(self, svc):
        clones = _miners(_miner("10.0.0.1"), _miner("10.0.0.2"))
        _poll(svc, [_row("10.0.0.2")], [_reply()], 1000, miners=clones)
        marked = _poll(svc, [_row("10.0.0.2")], [{"api_ok": False}], 1030, miners=clones)
        assert marked[0]["duplicate_identity"]
        assert worker_identity._faulted_names == {"rig1"}
        later = 1000 + IDENTITY_WINDOW_S + 1
        marked = _poll(svc, [_row("10.0.0.2")], [{"api_ok": False}], later, miners=clones)
        assert marked[0]["duplicate_identity"]
        alone = _miners(_miner("10.0.0.2"))
        gone = later + IDENTITY_WINDOW_S + 1
        marked = _poll(svc, [_row("10.0.0.2")], [{"api_ok": False}], gone, miners=alone)
        assert not marked[0]["duplicate_identity"]

    def test_a_row_answered_through_another_live_rows_record_is_not_mapped(self, svc, monkeypatch):
        rekeyed = {"name": "rig2", "host": "10.0.0.2", "rig_id": NEW_RIG, "read_token": "t2"}
        monkeypatch.setattr(xmrig_client, "WORKER_ENDPOINTS", [rekeyed])
        rows = [_row("10.0.0.2"), _row("10.0.0.2", name="rig2")]
        replies = [_reply(rig_id=NEW_RIG), _reply(rig_id=NEW_RIG)]
        split = _miners(_miner("10.0.0.1"), _miner("10.0.0.2", user="rig2"))
        marked = _poll(svc, rows, replies, 1000, miners=split)
        assert not any(w["duplicate_identity"] for w in marked)

    def test_a_default_clone_pair_with_no_stratum_rig_id_raises_from_the_login(self, svc):
        miners = _miners(
            _miner("10.0.0.1", rig_id=None, user="rig1"),
            _miner("10.0.0.2", rig_id=None, user="rig1"),
        )
        marked = _poll(svc, [_row("10.0.0.2", name="rig1")], [_reply()], 1000, miners=miners)
        assert marked[0]["duplicate_identity"]
        assert worker_identity._faulted_names == {"rig1"}

    def test_a_suffixed_login_maps_to_its_own_row(self, svc):
        miners = _miners(
            _miner("10.0.0.1", user="rig1+5000"),
            _miner("10.0.0.2", user="rig1+5000"),
        )
        marked = _poll(svc, [_row("10.0.0.2", name="rig1+5000")], [_reply()], 1000, miners=miners)
        assert marked[0]["duplicate_identity"]

    def test_rows_that_differ_only_by_a_login_suffix_stay_separate(self, svc):
        rows = [_row("10.0.0.1", name="rig1+5000"), _row("10.0.0.2", name="rig1+6000")]
        replies = [_reply(), _reply(rig_id=NEW_RIG)]
        miners = _miners(
            _miner("10.0.0.1", user="rig1+5000"),
            _miner("10.0.0.2", user="rig1+6000"),
        )
        marked = _poll(svc, rows, replies, 1000, miners=miners)
        assert not any(w["duplicate_identity"] for w in marked)

    def test_connections_under_another_login_are_not_attributed(self, svc):
        miners = _miners(_miner("10.0.0.1", user="rig2"), _miner("10.0.0.2", user="rig2"))
        marked = _poll(svc, [_row("10.0.0.2", name="rig1")], [_reply()], 1000, miners=miners)
        assert not marked[0]["duplicate_identity"]

    def test_a_login_equal_to_another_rigs_feed_id_is_not_attributed_to_it(self, svc):
        rows = [_row("10.0.0.1"), _row("10.0.0.2", name="rig2")]
        miners = _miners(
            _miner("10.0.0.1"), _miner("10.0.0.2", user="rig2"), _miner("10.0.0.3", user=NEW_RIG)
        )
        marked = _poll(svc, rows, [_reply(), _reply(rig_id=NEW_RIG)], 1000, miners=miners)
        assert not any(w["duplicate_identity"] for w in marked)
        assert not svc._identity.faulted(NEW_RIG, 1000)

    def test_no_miners_fetch_without_a_feed_id(self, svc):
        marked = _poll(svc, [_row("10.0.0.1")], [{"api_ok": False}], 1000)
        svc.proxy_client.get_miners.assert_not_called()
        assert not marked[0]["duplicate_identity"]

    def test_the_fault_decays_when_one_copy_stops_answering(self, svc):
        miners = _miners(_miner("10.0.0.1"), _miner("10.0.0.2"))
        marked = _poll(svc, [_row("10.0.0.1")], [_reply()], 1000, miners=miners)
        assert marked[0]["duplicate_identity"]
        later = 1000 + IDENTITY_WINDOW_S + 1
        quiet = _miners(_miner("10.0.0.1"))
        marked = _poll(svc, [_row("10.0.0.1")], [_reply()], later, miners=quiet)
        assert not marked[0]["duplicate_identity"]

    def test_rekeying_one_copy_under_its_own_name_clears_the_fault(self, svc, monkeypatch):
        adopted = {"name": "rig1", "host": "10.0.0.1", "rig_id": RIG, "read_token": "t1"}
        monkeypatch.setattr(xmrig_client, "WORKER_ENDPOINTS", [adopted])
        clones = _miners(_miner("10.0.0.1"), _miner("10.0.0.2"))
        marked = _poll(svc, [_row("10.0.0.2")], [_reply()], 1000, miners=clones)
        assert marked[0]["duplicate_identity"]
        rekeyed = {"name": "rig2", "host": "10.0.0.2", "rig_id": NEW_RIG, "read_token": "t2"}
        monkeypatch.setattr(xmrig_client, "WORKER_ENDPOINTS", [adopted, rekeyed])
        rows = [_row("10.0.0.2"), _row("10.0.0.2", name="rig2")]
        replies = [_reply(), _reply(rig_id=NEW_RIG)]
        split = _miners(_miner("10.0.0.1"), _miner("10.0.0.2", user="rig2"))
        for now in range(1030, 1000 + IDENTITY_WINDOW_S + 31, 30):
            marked = _poll(svc, rows, replies, now, miners=split)
        assert [w["status"] for w in marked] == ["online", "online"]
        assert not any(w["duplicate_identity"] for w in marked)
        assert worker_identity._faulted_names == frozenset()

    def test_a_rekeyed_copy_that_keeps_the_worker_name_stays_faulted(self, svc, monkeypatch):
        rekeyed = {"name": "rig1", "host": "10.0.0.2", "rig_id": NEW_RIG, "read_token": "t2"}
        monkeypatch.setattr(xmrig_client, "WORKER_ENDPOINTS", [rekeyed])
        shared = _miners(_miner("10.0.0.1"), _miner("10.0.0.2"))
        reply = [_reply(rig_id=NEW_RIG)]
        for now in (1000, 1000 + IDENTITY_WINDOW_S + 1):
            marked = _poll(svc, [_row("10.0.0.1")], reply, now, miners=shared)
            assert marked[0]["duplicate_identity"]

    def test_same_id_different_hints_from_one_source_is_an_info_event(self, svc):
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_A)], 1000)
        marked = _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_B)], 1001)
        assert not marked[0]["duplicate_identity"]
        events = svc.state_manager.get_audit_events()
        assert [(e["source"], e["action"], e["status"]) for e in events] == [
            ("rig-identity", "moved-hardware", "info")
        ]
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_B)], 1002)
        assert len(svc.state_manager.get_audit_events()) == 1

    def test_a_stick_moved_after_a_quiet_gap_is_still_an_info_event(self, svc):
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_A)], 1000)
        later = 1000 + IDENTITY_WINDOW_S + 30
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_B)], later)
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_B)], later + 30)
        events = svc.state_manager.get_audit_events()
        assert [(e["source"], e["action"], e["status"]) for e in events] == [
            ("rig-identity", "moved-hardware", "info")
        ]

    def test_a_second_move_after_the_rate_limit_and_a_gap_is_recorded(self, svc):
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_A)], 1000)
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_B)], 1001)
        _poll(svc, [_row("10.0.0.1")], [_reply(HINTS_A)], 1001 + 3700)
        assert len(svc.state_manager.get_audit_events()) == 2

    def test_a_stick_moved_back_and_forth_records_every_move(self, svc):
        for now, hints in ((1000, HINTS_A), (1001, HINTS_B), (4701, HINTS_A), (8401, HINTS_B)):
            _poll(svc, [_row("10.0.0.1")], [_reply(hints)], now)
        assert len(svc.state_manager.get_audit_events()) == 3

    def test_moved_hardware_events_are_rate_limited_per_rig_id(self, svc):
        flips = [HINTS_A, HINTS_B] * 4
        for i, hints in enumerate(flips):
            _poll(svc, [_row("10.0.0.1")], [_reply(hints)], 1000 + i)
        assert len(svc.state_manager.get_audit_events()) == 1


class TestControlStamp:
    @pytest.fixture
    def spool(self, tmp_path, monkeypatch):
        (tmp_path / "requests").mkdir()
        (tmp_path / "results").mkdir()
        monkeypatch.setattr(
            control_service.config, "CONTROL_REQUESTS_DIR", str(tmp_path / "requests")
        )
        monkeypatch.setattr(
            control_service.config, "CONTROL_RESULTS_DIR", str(tmp_path / "results")
        )
        return tmp_path / "requests"

    def _spooled(self, spool, rid):
        return json.loads((spool / f"{rid}.json").read_text())

    def test_verbs_carry_the_fault_only_while_it_is_set(self, spool, monkeypatch):
        monkeypatch.setattr(worker_identity, "_faulted_names", frozenset({"rig1"}))
        for submit in (
            lambda w: control_service.submit_worker_apply(w, {"DONATION": 1}, "admin"),
            lambda w: control_service.submit_worker_upgrade(w, "v1.11.2", "admin"),
        ):
            assert self._spooled(spool, submit("rig1"))["duplicate_identity"] is True
            assert "duplicate_identity" not in self._spooled(spool, submit("rig2"))
        monkeypatch.setattr(worker_identity, "_faulted_names", frozenset())
        rid = control_service.submit_worker_apply("rig1", {"DONATION": 1}, "admin")
        assert "duplicate_identity" not in self._spooled(spool, rid)


class TestParseProxyMiners:
    def _payload(self, *rows):
        return {"format": MINERS_FORMAT, "miners": [list(r) for r in rows]}

    def test_real_proxy_row_shape_yields_id_and_ip_per_connection(self):
        payload = self._payload(
            [3, "10.0.0.2", 12, 9, 4, 1000000, "4Awallet", "x", RIG, "xmrig/6.26.0"],
            [4, "10.0.0.1", 6, 4, 4, 900000, "4Awallet", "x", None, "xmrig/6.26.0"],
            [5, "10.0.0.2", 0, 0, 4, 1, "4Awallet", "x", RIG, "xmrig/6.26.0"],
        )
        assert worker_identity_poll._parse_proxy_miners(payload) == [
            (RIG, "10.0.0.2"),
            ("4Awallet", "10.0.0.1"),
            (RIG, "10.0.0.2"),
        ]

    def test_rows_without_key_or_ip_are_dropped(self):
        payload = self._payload(
            [1, "10.0.0.3", 0, 0, 1, 1, "", "", None, ""],
            [2, "", 0, 0, 1, 1, "4Awallet", "", None, ""],
            [3, "10.0.0.4", 0, 0, 1, 1, "z" * 129, "", None, ""],
        )
        assert worker_identity_poll._parse_proxy_miners(payload) == []

    def test_malformed_payloads_parse_to_no_sources(self):
        assert worker_identity_poll._parse_proxy_miners(None) == []
        assert worker_identity_poll._parse_proxy_miners({"miners": "nope"}) == []
        assert worker_identity_poll._parse_proxy_miners({"miners": ["x", [1, "10.0.0.5"]]}) == []
