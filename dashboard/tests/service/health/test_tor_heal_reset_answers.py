from unittest.mock import AsyncMock

import pytest

from mining_dashboard.service.health import tor_heal
from mining_dashboard.service.health.node_alert import build_node_alert, tor_heal_status
from mining_dashboard.service.health.tor_heal import (
    COOLDOWN_SEC,
    DISRUPTIVE_SPACING_SEC,
    MAX_DISRUPTIVE_PER_DAY,
    PROBE_INTERVAL_SEC,
)
from mining_dashboard.service.health.tor_heal_history import PEERLESS_TRIGGER_SEC
from tests.service.health.test_tor_heal_shared_limits import CooldownHost, serving
from tests.service.health.test_tor_heal_stale_consensus import (
    Host,
    Peers,
    control_channel,  # noqa: F401
    cycle,
    make,
)

RESTARTS = "The next heal round restarts Tor."
SPENT = "so Tor is not restarted until one of them is a day old."
LOST = object()


@pytest.fixture(autouse=True)
def tor(monkeypatch):
    state = {"started_at": 100.0, "running": True}
    monkeypatch.setattr(tor_heal, "get_container_health", AsyncMock(return_value={"tor": state}))
    return state


class ReadingHost(CooldownHost):
    answer = None

    def write(self, request):
        request_id = super().write(request)
        if request["action"] == "tor-history":
            self.results[request_id] = Host.result(self, request_id)
        return request_id

    def recover_now(self):
        if self.answer not in (None, LOST):
            self.recoveries.append((self.now[0], self.answer["status"]))
            return self.answer
        answer = super().recover_now()
        if answer["attempted"]:
            self.stale = False
        return answer

    def result(self, request_id):
        if self.answer is LOST and request_id.startswith("tor-recover"):
            return None
        return super().result(request_id)


async def outage_after_three_peerless_resets(answer=None):
    tari, notify = Peers(), AsyncMock(return_value=True)
    healer, now, _ = make(Host(False), peerless={"tari": tari}, notify=notify)
    host = ReadingHost(now, tari=tari)
    restarts = []
    healer._restart_tor = AsyncMock(
        side_effect=lambda at, *_: restarts.append((at, list(host.submits)))
    )
    with serving(host):
        for hours in (7, 7, 1):
            tari.zero_peers_since, tari.peers = now[0], 0
            await cycle(healer, now, hours * 3600 // PROBE_INTERVAL_SEC)
        assert [status for _, status in host.recoveries] == ["applied"] * 3
        notify.reset_mock()
        host.answer = answer
        healer._probe = lambda: (False, "probe failed")
        while healer._pending_recovery is None:
            await cycle(healer, now, 1)
        while healer._pending_recovery is not None:
            await cycle(healer, now, 1)
    return host, healer, now, notify, restarts


async def test_an_outage_reset_refused_for_the_cooldown_leaves_its_slot_to_the_restart():
    host, healer, now, notify, restarts = await outage_after_three_peerless_resets()
    refused_at, status = host.recoveries[-1]
    assert status == "failed"
    assert RESTARTS in notify.await_args.args[0]
    assert len(healer._disruptive) == MAX_DISRUPTIVE_PER_DAY - 1
    alert = build_node_alert({"tor_heal": tor_heal_status(healer)})
    assert alert["heal"][0].startswith("Tor auto-heal last action: refused Tor state recovery, ")
    left = (refused_at + COOLDOWN_SEC - now[0]) // 60
    assert alert["heal"][1] == f"Next action after a {left:.0f} min cooldown."
    with serving(host):
        await cycle(healer, now, 2 * 3600 // PROBE_INTERVAL_SEC)
    assert [at for at, _ in restarts] == [refused_at + COOLDOWN_SEC]
    assert "tor-heal-exhausted" not in restarts[0][1]
    assert len(healer._disruptive) == MAX_DISRUPTIVE_PER_DAY


@pytest.mark.parametrize(
    "answer, kept, follow_up",
    [
        ({"status": "failed", "error": "host", "attempted": False}, 3, RESTARTS),
        ({"status": "rejected", "error": "host"}, 3, RESTARTS),
        ({"status": "failed", "error": "host", "attempted": True}, 4, SPENT),
        (LOST, 4, SPENT),
    ],
)
async def test_the_outage_ladder_does_what_its_reset_notice_says(answer, kept, follow_up):
    host, healer, now, notify, restarts = await outage_after_three_peerless_resets(answer)
    assert notify.await_args.args[0].endswith(follow_up)
    assert len(healer._disruptive) == kept
    with serving(host):
        await cycle(healer, now, 2 * 3600 // PROBE_INTERVAL_SEC)
    assert bool(restarts) is (follow_up == RESTARTS)


@pytest.mark.parametrize(
    "attempted, attempts, text",
    [
        (False, 0, "Tor started outside the self-heal meanwhile, so a new outage window begins."),
        (True, 3, "failed after the host restarted Tor: host."),
    ],
)
async def test_a_tor_start_during_a_reset_belongs_to_the_host_only_if_it_was_attempted(
    attempted, attempts, text, tor
):
    notify = AsyncMock(return_value=True)
    healer, now, _ = make(Host(False), notify=notify)
    host = ReadingHost(now)
    host.answer = {"status": "failed", "error": "host", "attempted": attempted}
    healer._probe = lambda: (False, "probe failed")
    with serving(host):
        while healer._pending_recovery is None:
            await cycle(healer, now, 1)
        assert tor_heal_status(healer)["last_action"] == "requested Tor state recovery"
        tor["started_at"] = 200.0
        await cycle(healer, now, 1)
    assert text in notify.await_args.args[0]
    assert ("after the host restarted Tor" in notify.await_args.args[0]) is attempted
    assert healer._attempts == attempts
    step = "Tor state recovery unconfirmed" if attempted else None
    assert tor_heal_status(healer)["last_action"] == step


@pytest.mark.parametrize("answer", [None, LOST])
async def test_a_reading_from_before_a_reset_never_reports_a_spent_cap(answer):
    tari, notify = Peers(since=0.0, peers=0), AsyncMock(return_value=True)
    healer, now, _ = make(Host(False), peerless={"tari": tari}, notify=notify)
    host = ReadingHost(now, tari=tari)
    host.stale, host.answer = True, answer
    healer._disruptive = [now[0] - 2 * DISRUPTIVE_SPACING_SEC] * (MAX_DISRUPTIVE_PER_DAY - 1)
    with serving(host):
        await cycle(healer, now, 1)
        assert healer._pending_history and healer._pending_recovery
        await cycle(healer, now, PEERLESS_TRIGGER_SEC // PROBE_INTERVAL_SEC + 8)
    assert len(host.requests) > 1
    assert host.submits == ["tor-recover"]
    assert all("past its cap" not in call.args[0] for call in notify.await_args_list)


@pytest.mark.parametrize("read_first", [False, True])
async def test_a_reading_from_before_an_outside_tor_start_requests_no_reset(read_first, tor):
    healer, now, _ = make(Host(True))
    host = ReadingHost(now)
    host.stale = True
    healer._jitter = lambda low, high: PROBE_INTERVAL_SEC
    with serving(host):
        await cycle(healer, now, 1 + read_first)
        assert healer.consensus_stale is read_first
        tor["started_at"], host.stale = 200.0, False
        await cycle(healer, now, 12)
    assert host.submits == []
