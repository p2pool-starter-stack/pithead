import fcntl
from unittest.mock import AsyncMock

import pytest

from mining_dashboard.client.docker import docker_control as dc
from mining_dashboard.service.health import monerod_redial as mr
from tests.service.health.test_monerod_redial import TARGET, _Rig

PAST_RESTART = mr.WATCHDOG_GRACE_SEC + mr.CHECK_INTERVAL_SEC * 2


class _Node:
    def __init__(self, monkeypatch, stopped=True):
        self.rig = rig = _Rig(monkeypatch)
        self.up = False
        self.starts = 0
        monkeypatch.setattr(f"{TARGET}.asyncio.sleep", AsyncMock())

        async def stop(container, **kwargs):
            rig.monerod["running"] = False
            return stopped

        async def start(container, only_if=None, **kwargs):
            if only_if is not None and not await only_if():
                return False
            self.starts += 1
            rig.monerod["running"] = rig.monerod["running"] or self.up
            return self.up

        rig.docker.stop = stop
        rig.docker.start = start

    async def fail_restart(self):
        await self.rig.run(PAST_RESTART, peers_out=0, peerless=True)

    async def more(self, seconds=mr.CHECK_INTERVAL_SEC * 3):
        before = self.starts
        await self.rig.run(seconds, peers_out=0, peerless=True)
        return self.starts - before


async def test_a_failed_start_is_retried_until_monerod_runs(monkeypatch):
    node = _Node(monkeypatch)
    await node.fail_restart()
    assert await node.more() > 0
    node.up = True
    await node.more()
    assert node.rig.monerod["running"]
    assert node.rig.audits == [("peerless", "failed"), ("peerless", "applied")]
    assert await node.more() == 0


async def test_the_retries_stop_after_the_window(monkeypatch):
    node = _Node(monkeypatch)
    await node.fail_restart()
    assert await node.more(mr.MONEROD_START_RECOVERY_SEC) > 0
    assert await node.more() == 0


async def test_an_unconfirmed_stop_arms_no_retry(monkeypatch):
    node = _Node(monkeypatch, stopped=False)
    await node.fail_restart()
    assert node.starts == mr.MONEROD_START_ATTEMPTS
    assert await node.more() == 0


@pytest.mark.parametrize("seen_running", [True, False])
async def test_a_monerod_that_ran_again_is_not_started_later(monkeypatch, seen_running):
    node = _Node(monkeypatch)
    await node.fail_restart()
    node.rig.monerod.update(running=seen_running, started_at=900.0)
    await node.rig.step(peers_out=8)
    node.rig.monerod["running"] = False
    assert await node.more() == 0


async def test_a_guard_held_node_is_not_started_later(monkeypatch):
    node = _Node(monkeypatch)
    node.rig.monerod["unsupervised"] = True
    await node.fail_restart()
    assert await node.more() == 0


async def test_an_unreadable_state_sends_no_start(monkeypatch):
    node = _Node(monkeypatch)
    await node.fail_restart()

    async def health():
        return {"tor": node.rig.tor}

    monkeypatch.setattr(f"{TARGET}.get_container_health", health)
    assert await node.more() == 0


async def test_an_operator_start_during_the_retry_delay_ends_the_attempts(monkeypatch):
    node = _Node(monkeypatch)

    async def ran_and_was_stopped(_):
        node.rig.monerod["started_at"] = 900.0

    monkeypatch.setattr(f"{TARGET}.asyncio.sleep", ran_and_was_stopped)
    await node.fail_restart()
    assert node.starts == 1


async def test_the_tor_heal_cycle_is_retried_by_the_redial(monkeypatch):
    node = _Node(monkeypatch)
    await node.rig.redial._budget.cycle_after_tor_restart(node.rig.docker, node.rig.t, 50.0)
    assert node.starts == mr.MONEROD_START_ATTEMPTS
    node.up = True
    await node.rig.step(peers_out=8)
    assert node.rig.monerod["running"]
    assert node.rig.audits == [("tor-heal", "applied")]


async def test_a_queued_start_is_revalidated_when_the_lock_frees(tmp_path, monkeypatch):
    monkeypatch.setattr(dc, "LOCK_WAIT_SECONDS", 0.05)
    lock = tmp_path / "lock"
    lock.touch()
    control = dc.DockerControl(lock_file=str(lock))
    session = AsyncMock(side_effect=AssertionError("posted"))
    monkeypatch.setattr(dc.aiohttp, "ClientSession", session)
    wanted = True

    async def only_if():
        return wanted

    with lock.open() as holder:
        fcntl.flock(holder, fcntl.LOCK_EX)
        assert not await control.start("monerod", queue_if_busy=True, only_if=only_if)
        queued = control._pending_starts["monerod"]
        wanted = False
    assert await queued is False
    session.assert_not_called()
