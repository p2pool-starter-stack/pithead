import time
from datetime import UTC, datetime
from unittest.mock import MagicMock

from mining_dashboard.config.config import TIER_DEFAULTS
from mining_dashboard.helper.utils import pplns_block_time, shares_in_pplns_window
from mining_dashboard.service.data_helpers import (
    _aggregate_hashrate,
    _merge_direct_stats,
    _parse_legacy_dict_worker,
    _parse_proxy_list_worker,
)
from mining_dashboard.service.metrics import build_metrics
from mining_dashboard.service.share_filter import (
    BASELINE_CHAIN_KEY,
    BootstrapGate,
    add_checked,
    share_difficulty_plausible,
)
from mining_dashboard.service.storage_service import StateManager


def _aggregate_live_now(workers):
    sm = MagicMock()
    sm.get_history.return_value = []
    sm.get_xvb_stats.return_value = {"current_mode": "P2POOL"}
    sm.get_tiers.return_value = TIER_DEFAULTS
    data = {
        "shares": [],
        "workers": workers,
        "monero_sync": {"percent": 100, "current": 10, "target": 10},
        "tari_sync": {"percent": 100, "current": 5, "target": 5},
    }
    return build_metrics(data, sm).total_now


class TestLiveHashrateTotal:
    def test_prefers_rig_live_then_proxy_1m_then_10m(self):
        workers = [
            {"status": "online", "telemetry_live": 9000, "h60": 3000, "h15": 500},
            {"status": "online", "h10": 1, "h60": 4000, "h15": 500},
            {"status": "online", "h10": 0, "h60": 0, "h15": 700},
        ]
        assert _aggregate_live_now(workers) == 9000 + 4000 + 700

    def test_after_outage_shows_live_sum_not_ramp(self):
        workers = [{"status": "online", "h60": 50_000, "h15": 5_000} for _ in range(3)]
        assert _aggregate_live_now(workers) == 150_000
        assert _aggregate_hashrate(workers)[0] == 15_000

    def test_offline_and_elsewhere_excluded(self):
        workers = [
            {"status": "offline", "telemetry_live": 9000},
            {"status": "online", "telemetry_live": 9000, "mining": {"state": "on_backup"}},
            {"status": "online", "h60": 10},
        ]
        assert _aggregate_live_now(workers) == 10

    def test_miner_probe_sets_live_but_proxy_probe_does_not(self):
        miner = {"api_ok": True, "hashrate": {"total": [123, 100, 90]}}
        proxy = {"api_ok": True, "kind": "proxy", "hashrate": {"total": [1, 1, 1]}}
        base = {"name": "r", "status": "online", "uptime": 0, "h10": 1, "h60": 1, "h15": 1}
        a, b = _merge_direct_stats([dict(base), dict(base)], [miner, proxy], "3333")
        assert a["telemetry_live"] == 123
        assert "telemetry_live" not in b

    def test_rig_reporting_zero_counts_zero_and_null_falls_back(self):
        stopped = {"api_ok": True, "hashrate": {"total": [0, 5000, 5000]}}
        warming = {"api_ok": True, "hashrate": {"total": [None, None, None]}}
        base = {"name": "r", "status": "online", "uptime": 0, "h10": 1, "h60": 4000, "h15": 1}
        a, b = _merge_direct_stats([dict(base), dict(base)], [stopped, warming], "3333")
        assert a["telemetry_live"] == 0
        assert "telemetry_live" not in b
        assert _aggregate_live_now([a, b]) == 4000

    def _probe(self, payload):
        base = {"name": "r", "status": "online", "uptime": 0, "h10": 1000, "h60": 4000, "h15": 500}
        (w,) = _merge_direct_stats([dict(base)], [payload], "3333")
        return w

    def _rigforge(self, stamp):
        payload = {"api_ok": True, "hashrate": {"total": [15000, 15000, 15000]}, "rigforge": {}}
        if stamp is not None:
            payload["generated_at"] = stamp
        return payload

    def test_fresh_rigforge_and_plain_miner_feed_live(self):
        now = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        assert self._probe(self._rigforge(now))["telemetry_live"] == 15000
        plain = {"api_ok": True, "hashrate": {"total": [15000, 15000, 15000]}}
        assert self._probe(plain)["telemetry_live"] == 15000

    def test_stale_missing_or_invalid_rigforge_stamp_falls_back_to_proxy(self):
        old = datetime.fromtimestamp(time.time() - 600, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        for stamp in (old, None, "yesterday"):
            w = self._probe(self._rigforge(stamp))
            assert w["rigforge"]["stale"] is True
            assert "telemetry_live" not in w
            assert _aggregate_live_now([w]) == 4000

    def test_non_numeric_rig_rate_is_not_live(self):
        for bad in ("n/a", True, float("nan"), -5, 10**400):
            w = self._probe({"api_ok": True, "hashrate": {"total": [bad, 1, 1]}})
            assert "telemetry_live" not in w

    def test_legacy_proxy_uses_its_one_minute_field(self):
        legacy = _parse_legacy_dict_worker({"id": "old", "hashrate": [100, 200, 300]})
        assert _aggregate_live_now([legacy]) == 200

    def test_positional_proxy_uses_its_one_minute_field(self):
        row = ["rig", "10.0.0.2", 1, 5, 0, 0, 0, 0, 2.0, 3.0, 3.0, 3.0, 3.0]
        assert _aggregate_live_now([_parse_proxy_list_worker(row)]) == 2000


class TestShareDifficultyPlausible:
    NOW = 1_000_000.0

    def _rows(self, n, diff):
        return [{"ts": self.NOW - 60 * i, "difficulty": diff} for i in range(1, n + 1)]

    def test_normal_difficulty_recorded(self):
        assert share_difficulty_plausible(330e6, self._rows(20, 330e6), self.NOW)

    def test_far_below_median_skipped(self):
        assert not share_difficulty_plausible(3.3e6, self._rows(20, 330e6), self.NOW)

    def test_no_history_records(self):
        assert share_difficulty_plausible(2.5e6, [], self.NOW)

    def test_old_history_ignored(self):
        old = [{"ts": self.NOW - 3 * 86400, "difficulty": 330e6}]
        assert share_difficulty_plausible(2.5e6, old, self.NOW)

    def test_rows_before_the_baseline_start_ignored(self):
        assert share_difficulty_plausible(2.5e6, self._rows(5, 330e6), self.NOW, since=self.NOW)

    def test_unreadable_current_difficulty_recorded(self):
        for bad in (0, None, "N/A", float("nan"), True, 10**400):
            assert share_difficulty_plausible(bad, self._rows(5, 330e6), self.NOW)

    def test_unreadable_history_rows_ignored(self):
        rows = [{"ts": self.NOW - 60, "difficulty": "unknown"}] + self._rows(5, 330e6)
        assert not share_difficulty_plausible(2.5e6, rows, self.NOW)
        assert share_difficulty_plausible(
            2.5e6, [{"ts": self.NOW - 1, "difficulty": "n/a"}], self.NOW
        )

    def test_burst_leaves_window_count_unchanged(self):
        shares = self._rows(10, 330e6)
        before = shares_in_pplns_window(shares, 2160, 10, now=self.NOW)
        for i in range(75):
            if share_difficulty_plausible(2.5e6, shares, self.NOW):
                shares.append({"ts": self.NOW - i, "difficulty": 2.5e6})
        assert shares_in_pplns_window(shares, 2160, 10, now=self.NOW) == before


class TestBootstrapGate:
    REAL = {"sidechain_height": 15_601_739, "pplns_window": 2160}
    PRIVATE = {"sidechain_height": 52, "pplns_window": 2160}
    UNREAD = {"sidechain_height": 0}

    def _run(self, *views):
        gate = BootstrapGate()
        return [gate.admits(v) for v in views]

    def test_refuses_the_private_chain_and_the_first_poll_after_it(self):
        views = (self.REAL, self.PRIVATE, self.PRIVATE, self.REAL, self.REAL)
        assert self._run(*views) == [True, False, False, False, True]

    def test_unread_stats_keep_the_last_view(self):
        assert self._run(self.PRIVATE, self.UNREAD, self.REAL, self.REAL) == [
            False,
            False,
            False,
            True,
        ]
        assert self._run(self.REAL, self.UNREAD) == [True, True]


def _stats(difficulty, chain="Main"):
    return {"pool": {"difficulty": difficulty}, "p2p": {"type": chain}}


class TestAddCheckedPersisted:
    def _sm(self, path):
        return StateManager(db_path=str(path))

    def test_burst_skipped_and_normal_recorded(self, tmp_path):
        sm = self._sm(tmp_path / "s.db")
        now = time.time()
        add_checked(sm, 1, now - 120, _stats(330e6))
        add_checked(sm, 75, now - 60, _stats(2.5e6))
        add_checked(sm, 2, now, _stats(320e6))
        assert [s["difficulty"] for s in sm.get_shares()] == [330e6, 320e6, 320e6]

    def test_unreadable_difficulty_recorded_as_zero_across_reload(self, tmp_path):
        path = tmp_path / "s.db"
        sm = self._sm(path)
        now = time.time()
        add_checked(sm, 1, now - 7 * 3600, _stats(330e6))
        with sm._db_lock, sm._conn:
            sm._conn.execute("INSERT INTO shares VALUES (?, ?)", (now - 7 * 3600 + 1, "unknown"))
            sm._conn.execute(
                "INSERT INTO shares VALUES (?, ?)", (now - 7 * 3600 + 2, "unavailable")
            )
        sm.close()
        sm = self._sm(path)
        add_checked(sm, 1, now - 60, _stats("N/A"))
        add_checked(sm, 1, now, _stats(330e6))
        recorded = [s for s in sm.get_shares() if s["ts"] >= now - 61]
        assert [s["difficulty"] for s in recorded] == [0.0, 330e6]
        sm.close()
        sm = self._sm(path)
        add_checked(sm, 3, now + 30, _stats(2.5e6))
        assert len([s for s in sm.get_shares() if s["ts"] >= now - 61]) == 2

    def test_sidechain_change_resets_baseline_across_restart(self, tmp_path):
        path = tmp_path / "s.db"
        sm = self._sm(path)
        now = time.time()
        add_checked(sm, 1, now - 7 * 3600, _stats(330e6, "Main"))
        assert sm.get_kv(BASELINE_CHAIN_KEY) == "Main"
        sm.close()
        sm = self._sm(path)
        add_checked(sm, 1, now - 60, _stats(2.5e6, "Mini"))
        add_checked(sm, 1, now, _stats(2.4e6, "Mini"))
        sm.close()
        sm = self._sm(path)
        add_checked(sm, 5, now + 30, _stats(20e3, "Mini"))
        mini = [s["difficulty"] for s in sm.get_shares() if s["ts"] >= now - 61]
        assert mini == [2.5e6, 2.4e6]
        assert sm.get_kv(BASELINE_CHAIN_KEY) == "Mini"
        gate_count = shares_in_pplns_window(sm.get_shares(), 2160, pplns_block_time("Mini"))
        assert gate_count == 2

    def test_unknown_chain_keeps_the_baseline(self, tmp_path):
        sm = self._sm(tmp_path / "s.db")
        now = time.time()
        add_checked(sm, 1, now - 60, _stats(330e6, "Main"))
        add_checked(sm, 75, now, _stats(2.5e6, "Unknown"))
        assert len(sm.get_shares()) == 1
        assert sm.get_kv(BASELINE_CHAIN_KEY) == "Main"
