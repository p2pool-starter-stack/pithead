import time
from unittest.mock import MagicMock

from mining_dashboard.config.config import TIER_DEFAULTS
from mining_dashboard.helper.utils import shares_in_pplns_window
from mining_dashboard.service.data_helpers import _aggregate_hashrate, _merge_direct_stats
from mining_dashboard.service.metrics import build_metrics
from mining_dashboard.service.share_filter import add_checked, share_difficulty_plausible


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
            {"status": "online", "telemetry_live": 9000, "h10": 3000, "h15": 500},
            {"status": "online", "h10": 4000, "h15": 500},
            {"status": "online", "h10": 0, "h60": 0, "h15": 700},
        ]
        assert _aggregate_live_now(workers) == 9000 + 4000 + 700

    def test_after_outage_shows_live_sum_not_ramp(self):
        workers = [{"status": "online", "h10": 50_000, "h15": 5_000} for _ in range(3)]
        assert _aggregate_live_now(workers) == 150_000
        assert _aggregate_hashrate(workers)[0] == 15_000

    def test_offline_and_elsewhere_excluded(self):
        workers = [
            {"status": "offline", "telemetry_live": 9000},
            {"status": "online", "telemetry_live": 9000, "mining": {"state": "on_backup"}},
            {"status": "online", "h10": 10},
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
        base = {"name": "r", "status": "online", "uptime": 0, "h10": 4000, "h60": 1, "h15": 1}
        a, b = _merge_direct_stats([dict(base), dict(base)], [stopped, warming], "3333")
        assert a["telemetry_live"] == 0
        assert "telemetry_live" not in b
        assert _aggregate_live_now([a, b]) == 4000


class TestShareDifficultyPlausible:
    NOW = 1_000_000.0

    def _rows(self, n, diff):
        return [{"ts": self.NOW - 60 * i, "difficulty": diff} for i in range(1, n + 1)]

    def test_normal_difficulty_recorded(self):
        assert share_difficulty_plausible(330e6, self._rows(20, 330e6), self.NOW)

    def test_far_below_median_skipped(self):
        assert not share_difficulty_plausible(2.5e6, self._rows(20, 330e6), self.NOW)

    def test_no_history_records(self):
        assert share_difficulty_plausible(2.5e6, [], self.NOW)

    def test_old_history_ignored(self):
        old = [{"ts": self.NOW - 3 * 86400, "difficulty": 330e6}]
        assert share_difficulty_plausible(2.5e6, old, self.NOW)

    def test_unreadable_difficulty_recorded(self):
        assert share_difficulty_plausible(0, self._rows(5, 330e6), self.NOW)
        assert share_difficulty_plausible(None, self._rows(5, 330e6), self.NOW)

    def test_burst_leaves_window_count_unchanged(self):
        shares = self._rows(10, 330e6)
        before = shares_in_pplns_window(shares, 2160, 10, now=self.NOW)
        for i in range(75):
            if share_difficulty_plausible(2.5e6, shares, self.NOW):
                shares.append({"ts": self.NOW - i, "difficulty": 2.5e6})
        assert shares_in_pplns_window(shares, 2160, 10, now=self.NOW) == before


class TestAddChecked:
    def _sm(self, rows):
        sm = MagicMock()
        sm.get_shares.return_value = rows
        return sm

    def test_low_difficulty_burst_not_stored(self):
        rows = [{"ts": time.time() - 60, "difficulty": 330e6}]
        sm = self._sm(rows)
        add_checked(sm, 75, time.time(), {"difficulty": 2.5e6})
        sm.add_shares.assert_not_called()

    def test_normal_and_first_share_stored(self):
        sm = self._sm([{"ts": time.time() - 60, "difficulty": 330e6}])
        add_checked(sm, 2, 5.0, {"difficulty": 320e6})
        sm.add_shares.assert_called_once_with(2, 5.0, 320e6)
        empty = self._sm([])
        add_checked(empty, 1, 5.0, {"difficulty": 2.5e6})
        empty.add_shares.assert_called_once_with(1, 5.0, 2.5e6)


class TestRecordSharesWiring:
    async def test_data_service_hook_filters_burst(self):
        from mining_dashboard.service.data_setup import DataSetupMixin

        svc = DataSetupMixin.__new__(DataSetupMixin)
        svc.state_manager = MagicMock()
        svc.state_manager.get_shares.return_value = [{"ts": time.time() - 60, "difficulty": 330e6}]
        await svc._record_shares(75, time.time(), {"difficulty": 2.5e6})
        svc.state_manager.add_shares.assert_not_called()
        await svc._record_shares(1, 5.0, {"difficulty": 320e6})
        svc.state_manager.add_shares.assert_called_once_with(1, 5.0, 320e6)
