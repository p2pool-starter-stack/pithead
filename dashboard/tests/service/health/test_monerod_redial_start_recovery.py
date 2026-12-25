import pytest

from mining_dashboard.service.health import monerod_redial as mr
from tests.service.health.test_monerod_redial import TARGET, _no_sleep, _Rig


@pytest.mark.asyncio
async def test_failed_starts_are_retried_until_monerod_runs(monkeypatch):
    rig = _Rig(monkeypatch)
    starts = iter([False, False, False, True])

    async def stop(container, **kwargs):
        rig.docker.calls.append(("stop", container))
        rig.monerod["running"] = False
        return True

    async def start(container, **kwargs):
        rig.docker.calls.append(("start", container))
        result = next(starts, True)
        if result:
            rig.monerod["running"] = True
        return result

    rig.docker.stop = stop
    rig.docker.start = start
    monkeypatch.setattr(f"{TARGET}.asyncio.sleep", _no_sleep)
    await rig.run(mr.WATCHDOG_GRACE_SEC + mr.CHECK_INTERVAL_SEC * 2, peers_out=0, peerless=True)
    assert rig.docker.calls.count(("start", "monerod")) == mr.MONEROD_START_ATTEMPTS + 1
    assert rig.audits == [("peerless", "failed"), ("peerless", "applied")]


@pytest.mark.asyncio
async def test_failed_start_retry_stops_after_the_recovery_window(monkeypatch):
    rig = _Rig(monkeypatch, ok=False)

    async def stop(container, **kwargs):
        rig.docker.calls.append(("stop", container))
        rig.monerod["running"] = False
        return True

    rig.docker.stop = stop
    monkeypatch.setattr(f"{TARGET}.asyncio.sleep", _no_sleep)
    await rig.run(mr.WATCHDOG_GRACE_SEC + mr.CHECK_INTERVAL_SEC * 2, peers_out=0, peerless=True)
    assert rig.docker.calls.count(("start", "monerod")) > mr.MONEROD_START_ATTEMPTS
    await rig.run(
        mr.MONEROD_START_RECOVERY_SEC + mr.CHECK_INTERVAL_SEC * 2, peers_out=0, peerless=True
    )
    starts_at_bound = rig.docker.calls.count(("start", "monerod"))
    assert starts_at_bound > mr.MONEROD_START_ATTEMPTS
    await rig.run(mr.CHECK_INTERVAL_SEC * 5, peers_out=0, peerless=True)
    assert rig.docker.calls.count(("start", "monerod")) == starts_at_bound


@pytest.mark.asyncio
async def test_unconfirmed_stop_does_not_set_up_start_retries(monkeypatch):
    rig = _Rig(monkeypatch)

    async def stop(container, **kwargs):
        rig.docker.calls.append(("stop", container))
        rig.monerod["running"] = False
        return False

    async def start(container, **kwargs):
        rig.docker.calls.append(("start", container))
        return False

    rig.docker.stop = stop
    rig.docker.start = start
    monkeypatch.setattr(f"{TARGET}.asyncio.sleep", _no_sleep)
    await rig.run(mr.WATCHDOG_GRACE_SEC + mr.CHECK_INTERVAL_SEC * 2, peers_out=0, peerless=True)
    assert rig.docker.calls.count(("start", "monerod")) == mr.MONEROD_START_ATTEMPTS


@pytest.mark.parametrize("seen_running", [True, False])
@pytest.mark.asyncio
async def test_monerod_that_ran_again_ends_the_start_retries(monkeypatch, seen_running):
    rig = _Rig(monkeypatch)

    async def stop(container, **kwargs):
        rig.docker.calls.append(("stop", container))
        rig.monerod["running"] = False
        return True

    async def start(container, **kwargs):
        rig.docker.calls.append(("start", container))
        return False

    rig.docker.stop = stop
    rig.docker.start = start
    monkeypatch.setattr(f"{TARGET}.asyncio.sleep", _no_sleep)
    await rig.run(mr.WATCHDOG_GRACE_SEC + mr.CHECK_INTERVAL_SEC, peers_out=0, peerless=True)
    assert rig.audits == [("peerless", "failed")]
    starts = rig.docker.calls.count(("start", "monerod"))
    rig.monerod.update(running=seen_running, started_at=900.0)
    await rig.step(peers_out=8)
    assert rig.audits == [("peerless", "failed"), ("peerless", "applied")]
    rig.monerod["running"] = False
    await rig.run(mr.CHECK_INTERVAL_SEC * 5, peers_out=0, peerless=True)
    assert rig.docker.calls.count(("start", "monerod")) == starts
