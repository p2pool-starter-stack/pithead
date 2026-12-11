import asyncio
from unittest.mock import MagicMock

import pytest

from mining_dashboard.service import data_loop_watch as dlw
from mining_dashboard.service.notify.alert_service import AlertService


def _service(timestamp, *sinks):
    return MagicMock(
        latest_data={"timestamp": timestamp},
        state_manager=MagicMock(),
        alert_service=AlertService(notifier=sinks[0], sinks=list(sinks), host_label=""),
    )


@pytest.fixture(autouse=True)
def _started(monkeypatch):
    monkeypatch.setattr(dlw, "_STARTED_AT", 1000.0)


def test_fresh_poll_is_not_stale():
    assert not dlw.data_loop_stale({"timestamp": 5000.0}, now=5000 + dlw.STALE_AFTER_SEC)


def test_no_poll_past_the_limit_is_stale():
    assert dlw.data_loop_stale({"timestamp": 5000.0}, now=5000 + dlw.STALE_AFTER_SEC + 1)


def test_restored_snapshot_age_counts_from_process_start():
    assert not dlw.data_loop_stale({"timestamp": 10.0}, now=1000 + dlw.STALE_AFTER_SEC)
    assert dlw.data_loop_stale({}, now=1000 + dlw.STALE_AFTER_SEC + 1)


async def test_one_alert_and_event_per_edge():
    on, off = MagicMock(enabled=True), MagicMock(enabled=False)
    svc = _service(5000.0, on, off)
    now = [5000.0 + 60]
    watch = dlw.DataLoopWatch(svc, clock=lambda: now[0])
    await watch.check()
    on.send.assert_not_called()
    svc.state_manager.add_event.assert_not_called()

    now[0] = 5000.0 + dlw.STALE_AFTER_SEC + 120
    await watch.check()
    now[0] += 600
    await watch.check()
    on.send.assert_called_once()
    text, event = on.send.call_args.args
    assert "Data loop stalled" in text and "17 min" in text
    assert event == dlw.EVT_STALE
    assert svc.state_manager.add_event.call_args.args[1] == dlw.EVT_STALE
    off.send.assert_not_called()

    svc.latest_data["timestamp"] = now[0]
    await watch.check()
    await watch.check()
    assert on.send.call_count == 2
    assert "completing polls again" in on.send.call_args.args[0]
    assert svc.state_manager.add_event.call_args.args[1] == dlw.EVT_RESUMED


async def test_no_sink_enabled_sends_nothing_but_still_records_the_event():
    off = MagicMock(enabled=False)
    svc = _service(5000.0, off)
    watch = dlw.DataLoopWatch(svc, clock=lambda: 5000.0 + dlw.STALE_AFTER_SEC + 1)
    await watch.check()
    off.send.assert_not_called()
    svc.state_manager.add_event.assert_called_once()


async def test_failed_delivery_is_retried_until_a_sink_accepts_it():
    sink = MagicMock(enabled=True, send=MagicMock(side_effect=[False, True]))
    svc = _service(5000.0, sink)
    watch = dlw.DataLoopWatch(svc, clock=lambda: 5000.0 + dlw.STALE_AFTER_SEC + 1)
    await watch.check()
    await watch.check()
    await watch.check()
    assert sink.send.call_count == 2
    svc.state_manager.add_event.assert_called_once()


async def test_recovery_is_sent_with_its_own_event():
    sink = MagicMock(enabled=True)
    svc = _service(5000.0, sink)
    now = [5000.0 + dlw.STALE_AFTER_SEC + 1]
    watch = dlw.DataLoopWatch(svc, clock=lambda: now[0])
    await watch.check()
    svc.latest_data["timestamp"] = now[0]
    await watch.check()
    assert sink.send.call_args.args[1] == dlw.EVT_RESUMED


async def test_run_survives_a_failing_check(monkeypatch):
    sink = MagicMock(enabled=True)
    watch = dlw.DataLoopWatch(_service(5000.0, sink))
    calls = []

    async def check():
        calls.append(1)
        if len(calls) == 1:
            raise RuntimeError("boom")
        raise asyncio.CancelledError

    async def nap(_):
        return None

    monkeypatch.setattr(watch, "check", check)
    monkeypatch.setattr(dlw.asyncio, "sleep", nap)
    with pytest.raises(asyncio.CancelledError):
        await watch.run()
    assert len(calls) == 2
