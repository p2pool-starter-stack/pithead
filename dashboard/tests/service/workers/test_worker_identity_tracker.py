from mining_dashboard.service.workers import worker_identity, worker_identity_poll
from mining_dashboard.service.workers.worker_identity import (
    IDENTITY_WINDOW_S,
    RigIdentityTracker,
)

RIG = "a" * 32
MINERS_FORMAT = ["id", "ip", "tx", "rx", "state", "diff", "user", "password", "rig_id", "agent"]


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

    def test_remembered_ids_are_bounded_and_expire_for_mapping(self, monkeypatch):
        monkeypatch.setattr(worker_identity, "_MAX_REMEMBERED", 4)
        t = RigIdentityTracker()
        for i in range(20):
            t.remember(f"rig{i}", f"{i:032x}", 100)
        assert len(t._reported) == 4
        assert t.last_id("rig19", 100 + IDENTITY_WINDOW_S) == f"{19:032x}"
        assert t.last_id("rig19", 100 + IDENTITY_WINDOW_S + 1) is None
        assert t.last_id("rig19", 100 + 2 * IDENTITY_WINDOW_S, 2) == f"{19:032x}"
        assert t.last_id("rig19", 100 + 2 * IDENTITY_WINDOW_S + 1, 2) is None
        assert t.last_id("rig0", 100) is None
        t.forget("rig19")
        assert t.last_id("rig19", 100) is None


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
