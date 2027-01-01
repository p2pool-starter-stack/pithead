import pytest

from mining_dashboard.service import event_log_store
from mining_dashboard.service.storage_service import StateManager

BASE_TS = 1_780_000_000.0
SILENCE = 30 * 60


@pytest.fixture
def fake_clock(monkeypatch):
    clock = {"t": BASE_TS}
    monkeypatch.setattr(event_log_store.time, "time", lambda: clock["t"])
    return clock


def record(sm, severity="error", subject="node"):
    sm.record_event(
        "sync", subject, "System", severity, "payout_received", {"amount": 1, "chain": "XMR"}
    )


def stored_rows(sm):
    return [dict(r) for r in sm._conn.execute("SELECT * FROM event_log ORDER BY id").fetchall()]


def test_first_failure_opens_and_repeats_update_the_row(state_manager, fake_clock):
    record(state_manager)
    for at in (BASE_TS + 5, BASE_TS + 600):
        fake_clock["t"] = at
        record(state_manager)
    (row,) = stored_rows(state_manager)
    assert (row["severity"], row["count"], row["ts"], row["end_ts"]) == (
        "error",
        3,
        BASE_TS + 600,
        None,
    )
    assert state_manager.get_open_episodes() == [row]


def test_success_closes_only_its_own_key_and_a_new_failure_reopens(state_manager, fake_clock):
    record(state_manager)
    record(state_manager, subject="other")
    fake_clock["t"] = BASE_TS + 30
    state_manager.record_success("sync", "node")
    assert [row["subject"] for row in state_manager.get_open_episodes()] == ["other"]
    assert stored_rows(state_manager)[0]["end_ts"] == BASE_TS + 30

    fake_clock["t"] = BASE_TS + 40
    record(state_manager)
    rows = stored_rows(state_manager)
    assert [(row["id"], row["count"]) for row in rows] == [(1, 1), (2, 1), (3, 1)]
    assert rows[0]["end_ts"] == BASE_TS + 30
    assert rows[2]["end_ts"] is None


def test_thirty_minutes_of_silence_closes_the_episode(state_manager, fake_clock):
    record(state_manager)
    fake_clock["t"] = BASE_TS + SILENCE - 1
    assert len(state_manager.get_open_episodes()) == 1
    fake_clock["t"] = BASE_TS + SILENCE
    assert state_manager.get_open_episodes() == []
    assert stored_rows(state_manager)[0]["end_ts"] == BASE_TS + SILENCE

    record(state_manager)
    assert [row["id"] for row in state_manager.get_open_episodes()] == [2]


def test_a_late_repeat_or_success_does_not_stretch_a_silent_episode(state_manager, fake_clock):
    record(state_manager)
    record(state_manager, subject="other")
    fake_clock["t"] = BASE_TS + SILENCE + 60
    record(state_manager)
    state_manager.record_success("sync", "other")
    rows = stored_rows(state_manager)
    assert [(row["count"], row["end_ts"]) for row in rows] == [
        (1, BASE_TS + SILENCE),
        (1, BASE_TS + SILENCE),
        (1, None),
    ]


def test_a_success_after_silence_ends_the_episode_at_the_timeout(state_manager, fake_clock):
    record(state_manager)
    fake_clock["t"] = BASE_TS + 4 * SILENCE
    state_manager.record_success("sync", "node")
    assert stored_rows(state_manager)[0]["end_ts"] == BASE_TS + SILENCE


def test_a_success_after_the_clock_was_set_back_does_not_end_before_it_started(
    state_manager, fake_clock
):
    record(state_manager)
    fake_clock["t"] = BASE_TS - 7200
    state_manager.record_success("sync", "node")
    assert stored_rows(state_manager)[0]["end_ts"] == BASE_TS


def test_failures_and_other_events_never_share_a_row(state_manager, fake_clock):
    record(state_manager, "info")
    record(state_manager, "error")
    record(state_manager, "info")
    assert [(row["severity"], row["count"]) for row in stored_rows(state_manager)] == [
        ("info", 2),
        ("error", 1),
    ]


def test_an_open_episode_survives_a_restart(tmp_path, fake_clock):
    db = str(tmp_path / "restart.db")
    sm = StateManager(db_path=db)
    record(sm)
    sm.close()
    fake_clock["t"] = BASE_TS + 120
    sm = StateManager(db_path=db)
    try:
        record(sm)
        assert [(row["id"], row["count"]) for row in sm.get_open_episodes()] == [(1, 2)]
    finally:
        sm.close()


def test_closed_and_broken_stores_are_tolerated(state_manager):
    state_manager._conn.execute("DROP TABLE event_log")
    state_manager.record_success("sync", "node")
    assert state_manager.get_open_episodes() == []
    assert state_manager.is_db_healthy() is False
    state_manager.close()
    state_manager.record_success("sync", "node")
    assert state_manager.get_open_episodes() == []
