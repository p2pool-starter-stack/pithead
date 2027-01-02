import sqlite3
import time

import pytest

from mining_dashboard.config.config import HISTORY_RETENTION_SEC
from mining_dashboard.service import event_log_store
from mining_dashboard.service.event_log_store import EVENT_LOG_MAX_ROWS
from mining_dashboard.service.storage_service import StateManager
from mining_dashboard.web.views.charts import build_chart

BASE_TS = 1_780_000_000.0
PAYOUT_SLOTS = {"amount": 1.0, "chain": "XMR"}


@pytest.fixture
def fake_clock(monkeypatch):
    clock = {"t": BASE_TS}
    monkeypatch.setattr(event_log_store.time, "time", lambda: clock["t"])
    return clock


def stored_rows(sm):
    return [dict(r) for r in sm._conn.execute("SELECT * FROM event_log ORDER BY id").fetchall()]


class TestRateLimit:
    def test_repeat_within_minute_counts_on_the_row(self, state_manager, fake_clock):
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", {"amount": 1.5, "chain": "XMR"}
        )
        fake_clock["t"] = BASE_TS + 20
        state_manager.record_event(
            "sync", "node", "System", "warning", "payout_received", {"amount": 9.0, "chain": "XTM"}
        )
        fake_clock["t"] = BASE_TS + 40
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
        rows = stored_rows(state_manager)
        assert len(rows) == 1
        assert rows[0]["count"] == 3
        assert rows[0]["ts"] == BASE_TS
        assert rows[0]["end_ts"] == BASE_TS
        assert rows[0]["severity"] == "info"
        assert rows[0]["text"] == "Payout received: 1.5 XMR reached your wallet"

    def test_window_is_sixty_seconds(self, state_manager, fake_clock):
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
        fake_clock["t"] = BASE_TS + 60
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
        assert len(stored_rows(state_manager)) == 2

    def test_a_clock_set_back_opens_a_new_row(self, state_manager, fake_clock):
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
        fake_clock["t"] = BASE_TS - 7200
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
        assert [row["count"] for row in stored_rows(state_manager)] == [1, 1]

    def test_distinct_keys_get_their_own_rows_within_a_minute(self, state_manager, fake_clock):
        for kind, subject in (("sync", "node_a"), ("sync", "node_b"), ("payout", "node_a")):
            state_manager.record_event(
                kind, subject, "System", "warning", "payout_received", dict(PAYOUT_SLOTS)
            )
        assert len(stored_rows(state_manager)) == 3


class TestRetention:
    def test_rows_older_than_thirty_days_are_pruned(self, state_manager, fake_clock):
        state_manager.record_event(
            "sync", "old_node", "System", "error", "payout_received", dict(PAYOUT_SLOTS)
        )
        fake_clock["t"] = BASE_TS + HISTORY_RETENTION_SEC + 1
        state_manager.record_event(
            "sync", "new_node", "System", "error", "payout_received", dict(PAYOUT_SLOTS)
        )
        subjects = {row["subject"] for row in stored_rows(state_manager)}
        assert subjects == {"new_node"}

    def test_20000_events_in_one_minute_cap_at_5000_and_keep_recent_errors(
        self, state_manager, fake_clock
    ):
        def record(subject, severity):
            state_manager.record_event(
                "sync", subject, "System", severity, "payout_received", dict(PAYOUT_SLOTS)
            )

        record("first_error", "error")
        for i in range(20000):
            fake_clock["t"] = BASE_TS + i * 0.002
            record(f"s{i}", "info")
            if i == 100:
                record("burst_error", "error")
        record("last_error", "error")
        rows = stored_rows(state_manager)
        assert len(rows) == EVENT_LOG_MAX_ROWS == 5000
        subjects = {row["subject"] for row in rows}
        assert {"first_error", "burst_error", "last_error", "s19999"} <= subjects
        assert "s0" not in subjects

    def test_cap_wins_when_recent_errors_alone_exceed_it(
        self, state_manager, fake_clock, monkeypatch
    ):
        monkeypatch.setattr(event_log_store, "EVENT_LOG_MAX_ROWS", 3)
        for i in range(5):
            state_manager.record_event(
                "sync", f"e{i}", "System", "error", "payout_received", dict(PAYOUT_SLOTS)
            )
        assert [row["subject"] for row in stored_rows(state_manager)] == ["e2", "e3", "e4"]

    def test_cap_counts_rows_not_ids(self, state_manager, fake_clock, monkeypatch):
        monkeypatch.setattr(event_log_store, "EVENT_LOG_MAX_ROWS", 3)

        def record(subject, at):
            fake_clock["t"] = at
            state_manager.record_event(
                "sync", subject, "System", "info", "payout_received", dict(PAYOUT_SLOTS)
            )

        record("kept", BASE_TS)
        record("aged", BASE_TS - 2)
        record("new0", BASE_TS + HISTORY_RETENTION_SEC - 1)
        record("new1", BASE_TS + HISTORY_RETENTION_SEC - 1)
        assert [row["subject"] for row in stored_rows(state_manager)] == ["kept", "new0", "new1"]

    def test_expired_rows_are_pruned_on_startup(self, tmp_path, fake_clock):
        db = str(tmp_path / "expired.db")
        sm = StateManager(db_path=db)
        sm.record_event("sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS))
        sm.close()
        fake_clock["t"] = BASE_TS + HISTORY_RETENTION_SEC + 1
        sm = StateManager(db_path=db)
        try:
            assert stored_rows(sm) == []
        finally:
            sm.close()


class TestChartAndLifecycle:
    def test_add_event_and_chart_events_payload_unchanged(self, state_manager):
        t0 = time.time()
        state_manager.add_event(t0, "loss", "-62%")
        state_manager.add_event(t0 + 100, "recovered", "")

        def chart_events():
            return build_chart([], [], "all", events=state_manager.get_events())["events"]

        before = chart_events()
        assert [marker["kind"] for marker in before] == ["loss", "recovered"]
        for i in range(3):
            state_manager.record_event(
                "sync", f"node{i}", "System", "warning", "payout_received", dict(PAYOUT_SLOTS)
            )
        assert chart_events() == before
        chart_rows = state_manager._conn.execute("SELECT COUNT(*) FROM events").fetchone()[0]
        assert chart_rows == 2
        assert len(stored_rows(state_manager)) == 3

    def test_event_log_rows_survive_reload(self, tmp_path):
        db = str(tmp_path / "event_log.db")
        sm = StateManager(db_path=db)
        sm.record_event(
            "payout",
            "monero",
            "Payouts",
            "info",
            "payout_received",
            {"amount": 2.5, "chain": "XMR"},
        )
        sm.close()
        sm2 = StateManager(db_path=db)
        try:
            rows = stored_rows(sm2)
            assert len(rows) == 1
            assert rows[0]["text"] == "Payout received: 2.5 XMR reached your wallet"
        finally:
            sm2.close()

    def test_legacy_db_gains_an_empty_event_log_without_copying(self, tmp_path):
        fresh_ts = time.time()
        db = str(tmp_path / "legacy.db")
        conn = sqlite3.connect(db)
        conn.execute("CREATE TABLE events (ts REAL, type TEXT, detail TEXT)")
        conn.execute("INSERT INTO events VALUES (1.0, 'loss', '-50%')")
        conn.execute("INSERT INTO events VALUES (2.0, 'recovered', '')")
        conn.execute("INSERT INTO events VALUES (?, 'loss', 'fresh')", (fresh_ts,))
        conn.execute(
            "CREATE TABLE payouts (chain TEXT, txid TEXT, height INTEGER, ts REAL, "
            "amount_atomic INTEGER)"
        )
        conn.execute("INSERT INTO payouts VALUES ('monero', 'ab12', 100, 1.0, 1500000)")
        conn.commit()
        conn.close()

        sm = StateManager(db_path=db)
        try:
            assert stored_rows(sm) == []
            assert [e["detail"] for e in sm.get_events()] == ["fresh"]
            events_count = sm._conn.execute("SELECT COUNT(*) FROM events").fetchone()[0]
            assert events_count == 3
            payouts_count = sm._conn.execute("SELECT COUNT(*) FROM payouts").fetchone()[0]
            assert payouts_count == 1
        finally:
            sm.close()

    def test_record_event_after_close_is_safe(self, state_manager, fake_clock):
        state_manager.close()
        state_manager.record_event(
            "sync", "node", "System", "info", "payout_received", dict(PAYOUT_SLOTS)
        )
