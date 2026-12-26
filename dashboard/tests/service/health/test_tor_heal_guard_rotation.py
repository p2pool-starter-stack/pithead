from unittest.mock import AsyncMock

from mining_dashboard.service.health.tor_heal import (
    BROKEN_AFTER_SEC,
    DISRUPTIVE_SPACING_SEC,
    MAX_ATTEMPTS,
    NEWNYM_ATTEMPTS,
    PROBE_INTERVAL_SEC,
    TorEgressHealer,
)
from tests.service.health.test_tor_heal_external_restart import _Rig
from tests.service.health.test_tor_heal_refresh import SATURATED, _heal_patches, _run_rounds


def _fake_probe(outcomes):
    def probe():
        return outcomes[0], "test probe"

    return probe


async def test_guard_rotation_signature_never_restarts_tor(caplog):
    now = [1000.0]
    docker = AsyncMock()
    notify = AsyncMock()
    submits = []
    results = {"tor-newnym": {"status": "applied", "action": "tor-dropguards"}}
    healer = TorEgressHealer(
        docker,
        enabled=True,
        probe=lambda: (False, "test probe"),
        notify=notify,
        clock=lambda: now[0],
    )
    p_submit, p_result = _heal_patches(results, submits)
    with p_submit, p_result, caplog.at_level("WARNING", logger="TorHeal"):
        await healer.check()
        now[0] += BROKEN_AFTER_SEC
        await _run_rounds(healer, now, MAX_ATTEMPTS + 3)
    assert submits.count("tor-newnym") == NEWNYM_ATTEMPTS
    assert healer._guard_rotated is True
    assert healer._disruptive == []
    docker.stop.assert_not_awaited()
    assert "tor-recover" not in submits
    assert any("Not restarting Tor" in r.message for r in caplog.records)


async def test_guard_rotation_on_saturated_history_still_requests_state_recovery_once():
    now = [1000.0]
    submits = []
    results = {
        "tor-newnym": {"status": "applied", "action": "tor-dropguards"},
        "tor-history": SATURATED,
    }
    healer = TorEgressHealer(
        AsyncMock(), enabled=True, probe=lambda: (False, "test probe"), clock=lambda: now[0]
    )
    p_submit, p_result = _heal_patches(results, submits)
    with p_submit, p_result:
        await healer.check()
        now[0] += BROKEN_AFTER_SEC
        await _run_rounds(healer, now, MAX_ATTEMPTS + 3)
    assert submits.count("tor-recover") == 1
    assert healer._guard_rotated is True
    assert len(healer._disruptive) == 1
    healer._docker.stop.assert_not_awaited()


async def test_refused_state_recovery_after_rotation_does_not_promise_a_restart():
    now = [1000.0]
    submits = []
    notify = AsyncMock()
    results = {
        "tor-newnym": {"status": "applied", "action": "tor-dropguards"},
        "tor-history": SATURATED,
        "tor-recover": {"status": "rejected", "error": "cooldown"},
    }
    healer = TorEgressHealer(
        AsyncMock(),
        enabled=True,
        probe=lambda: (False, "test probe"),
        notify=notify,
        clock=lambda: now[0],
    )
    p_submit, p_result = _heal_patches(results, submits)
    with p_submit, p_result:
        await healer.check()
        now[0] += BROKEN_AFTER_SEC
        await _run_rounds(healer, now, MAX_ATTEMPTS + 3)
    messages = [call.args[0] for call in notify.await_args_list]
    refused = [m for m in messages if "refused or failed: cooldown" in m]
    assert refused
    assert all("next heal round restarts Tor" not in m for m in refused)
    assert "Tor is not restarted after a guard rotation." in refused[0]


async def test_failed_state_recovery_after_rotation_that_restarted_tor_does_not_restart_again():
    rig = _Rig()
    rig.saturated = True
    rig.newnym_result = {"status": "applied", "action": "tor-dropguards"}
    rig.recover_result = {"status": "failed", "error": "no outgoing peer"}
    rig.healer._notify = AsyncMock(return_value=True)
    await rig.spend_newnyms()
    assert rig.healer._guard_rotated is True
    await rig.step(False, DISRUPTIVE_SPACING_SEC)
    assert rig.healer._pending_recovery == "tor-recover"
    rig.tor_started += 3600
    await rig.step(False)
    message = rig.healer._notify.await_args.args[0]
    assert "failed after the host restarted Tor: no outgoing peer" in message
    assert "Tor is not restarted again after a guard rotation." in message
    assert "next heal round restarts Tor" not in message
    assert rig.healer._guard_rotated is True
    for _ in range(3):
        await rig.step(False, DISRUPTIVE_SPACING_SEC)
    assert rig.docker.calls == []
    assert rig.healer._guard_rotated is True
    assert rig.healer._attempts > NEWNYM_ATTEMPTS + 1


async def test_refused_state_recovery_with_an_unchanged_tor_start_reports_no_host_restart():
    rig = _Rig()
    rig.saturated = True
    rig.newnym_result = {"status": "applied", "action": "tor-dropguards"}
    rig.recover_result = {"status": "rejected", "error": "cooldown"}
    rig.healer._notify = AsyncMock(return_value=True)
    await rig.spend_newnyms()
    await rig.step(False, DISRUPTIVE_SPACING_SEC)
    assert rig.healer._pending_recovery == "tor-recover"
    await rig.step(False)
    message = rig.healer._notify.await_args.args[0]
    assert "Tor state recovery refused or failed: cooldown." in message
    assert "Tor is not restarted after a guard rotation." in message
    assert "after the host restarted Tor" not in message
    assert rig.docker.calls == []


async def test_recovered_egress_after_rotation_clears_the_restart_ban():
    now = [1000.0]
    ok = [False]
    notify = AsyncMock()
    submits = []
    results = {"tor-newnym": {"status": "applied", "action": "tor-dropguards"}}
    healer = TorEgressHealer(
        AsyncMock(), enabled=True, probe=_fake_probe(ok), notify=notify, clock=lambda: now[0]
    )
    p_submit, p_result = _heal_patches(results, submits)
    with p_submit, p_result:
        await healer.check()
        now[0] += BROKEN_AFTER_SEC
        await healer.check()
        now[0] += PROBE_INTERVAL_SEC
        await healer.check()
        assert healer._guard_rotated is True
        ok[0] = True
        for _ in range(2):
            now[0] += PROBE_INTERVAL_SEC
            await healer.check()
    assert healer._guard_rotated is False
    assert "guard rotation" in notify.await_args.args[0]


async def test_circuits_completing_means_no_action():
    now = [1000.0]
    submits = []
    healer = TorEgressHealer(
        AsyncMock(), enabled=True, probe=lambda: (True, "answered"), clock=lambda: now[0]
    )
    p_submit, p_result = _heal_patches({}, submits)
    with p_submit, p_result:
        await _run_rounds(healer, now, 4)
    assert [s for s in submits if s != "tor-history"] == []
    assert (healer._attempts, healer._failing_since) == (0, None)
    healer._docker.stop.assert_not_awaited()
    assert healer._guard_rotated is False
