import fcntl
from unittest.mock import AsyncMock, patch

import pytest

from mining_dashboard.config import config
from mining_dashboard.service.health import tor_heal_history
from mining_dashboard.service.health.tor_heal import PROBE_INTERVAL_SEC, TorEgressHealer
from mining_dashboard.service.health.tor_heal_history import (
    MAX_DISRUPTIVE_PER_DAY,
    OBSERVE_INTERVAL_SEC,
    RECONNECT_SEC,
    STALE_RETRY_SEC,
    local_peer_health,
)


@pytest.fixture(autouse=True)
def control_channel(monkeypatch):
    monkeypatch.setattr(config, "DASHBOARD_CONTROL_ENABLED", True)


class Host:
    def __init__(self, stale, recover="applied"):
        self.stale = stale
        self.recover = recover
        self.requests = []
        self.submits = []

    def write(self, request):
        if request["action"] == "tor-recover":
            self.submits.append(f"tor-recover:{request['peerless']}")
            return "recover"
        self.requests.append(request)
        return f"read-{len(self.requests)}"

    def submit(self, action, **_):
        self.submits.append(action)
        return "recover"

    def result(self, request_id):
        if request_id == "recover":
            return {"status": self.recover, "error": "refused by the host"}
        return {
            "status": "applied",
            "saturated": False,
            "consensus_stale": self.stale,
            "consensus_age_sec": 61200 if self.stale else 600,
        }


class Peers:
    def __init__(self, since=None, peers=None):
        self.zero_peers_since = since
        self.peers = peers


def make(host, peerless=None, notify=None):
    now = [1000.0]
    healer = TorEgressHealer(
        AsyncMock(),
        enabled=True,
        restart_monerod=False,
        probe=lambda: (True, "probe answered"),
        notify=notify,
        clock=lambda: now[0],
    )
    healer._jitter = lambda low, high: 0
    healer._peer_health = peerless or {}
    healer._observe_next = 0
    healer._host_lock_free = lambda: True
    patches = (
        patch("mining_dashboard.service.control_service.submit", host.submit),
        patch("mining_dashboard.service.control_service.result", host.result),
        patch("mining_dashboard.service.request_spool.write", host.write),
    )
    return healer, now, patches


async def cycle(healer, now, count):
    for _ in range(count):
        now[0] += PROBE_INTERVAL_SEC
        await healer.check()


async def test_stale_consensus_requests_one_recovery_within_the_cooldown(caplog):
    host = Host(stale=True)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2], caplog.at_level("WARNING", logger="TorHeal"):
        await cycle(healer, now, 6)
    assert host.submits == ["tor-recover"]
    assert host.requests[0]["outage"] == ""
    assert healer._attempts == 0
    assert any("61200 s old" in r.getMessage() for r in caplog.records)


async def test_fresh_consensus_never_requests_recovery():
    host = Host(stale=False)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 6)
    assert host.submits == []
    assert host.requests


async def test_stale_consensus_retries_only_after_the_host_cooldown():
    host = Host(stale=True)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
        now[0] += STALE_RETRY_SEC
        await cycle(healer, now, 3)
    assert host.submits == ["tor-recover", "tor-recover"]


async def test_stale_consensus_honours_the_daily_disruptive_cap():
    host = Host(stale=True)
    healer, now, patches = make(host)
    healer._disruptive = [now[0]] * MAX_DISRUPTIVE_PER_DAY
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
    assert host.submits == ["tor-heal-exhausted"]


async def test_stale_consensus_waits_for_its_jitter():
    host = Host(stale=True)
    healer, now, patches = make(host)
    healer._jitter = lambda low, high: 2 * PROBE_INTERVAL_SEC
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2)
        assert host.submits == []
        await cycle(healer, now, 2)
    assert host.submits == ["tor-recover"]


async def test_peerless_tari_with_passing_probes_requests_recovery_without_a_cache_reading(caplog):
    host = Host(stale=False)
    tari = Peers(since=0.0, peers=0)
    healer, now, patches = make(host, peerless={"tari": tari})
    healer._observe_next = None
    with patches[0], patches[1], patches[2], caplog.at_level("WARNING", logger="TorHeal"):
        await cycle(healer, now, 1)
    assert host.requests == []
    assert host.submits == ["tor-recover:tari"]
    messages = [r.getMessage() for r in caplog.records if "has had no peers" in r.getMessage()]
    assert len(messages) == 1
    assert "tari" in messages[0] and "unknown" in messages[0]


async def test_a_short_peerless_stretch_is_not_a_trigger():
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(since=now_minus(1))})
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 1)
    assert host.submits == []


def now_minus(seconds):
    return 1000.0 + PROBE_INTERVAL_SEC - seconds


async def test_peerless_monerod_names_monerod_to_the_host():
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(), "monerod": Peers(since=0.0)})
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 1)
    assert host.submits == ["tor-recover:monerod"]


async def test_the_peerless_service_must_reconnect_before_success_is_reported():
    host = Host(stale=False)
    tari = Peers(since=0.0, peers=0)
    notify = AsyncMock(return_value=True)
    healer, now, patches = make(host, peerless={"tari": tari}, notify=notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
        notify.assert_not_awaited()
        assert host.submits == ["tor-recover:tari"]
        tari.zero_peers_since, tari.peers = None, 4
        await cycle(healer, now, 1)
    text = notify.await_args.args[0]
    assert "directory cache" in text and "tari reconnected" in text


async def test_a_service_that_stays_peerless_is_reported_after_the_reconnect_window():
    host = Host(stale=False)
    tari = Peers(since=0.0, peers=0)
    notify = AsyncMock(return_value=True)
    healer, now, patches = make(host, peerless={"tari": tari}, notify=notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2)
        tari.zero_peers_since = None
        tari.peers = None
        await cycle(healer, now, 1)
        notify.assert_not_awaited()
        now[0] += RECONNECT_SEC
        await cycle(healer, now, 1)
    text = notify.await_args.args[0]
    assert "tari still has no peers" in text
    assert host.submits == ["tor-recover:tari"]


async def test_stale_consensus_success_names_the_directory_cache():
    host = Host(stale=True)
    notify = AsyncMock(return_value=True)
    healer, now, patches = make(host, notify=notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
    text = notify.await_args.args[0]
    assert "directory cache" in text and "61200 s old" in text


async def test_a_refused_stale_consensus_recovery_does_not_promise_a_restart():
    host = Host(stale=True, recover="failed")
    notify = AsyncMock(return_value=True)
    healer, now, patches = make(host, notify=notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
    text = notify.await_args.args[0]
    assert "refused by the host" in text
    assert "no heal round follows" in text
    assert "restarts Tor" not in text
    assert healer._own_restart is False


async def test_healthy_probes_read_the_cache_age_once_per_observe_interval():
    host = Host(stale=False)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, OBSERVE_INTERVAL_SEC // PROBE_INTERVAL_SEC)
        assert len(host.requests) == 1
        await cycle(healer, now, 1)
    assert len(host.requests) == 2


async def test_the_first_observation_waits_one_interval_after_start():
    host = Host(stale=True)
    healer, now, patches = make(host)
    healer._observe_next = None
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 1)
        assert host.requests == []
        await cycle(healer, now, OBSERVE_INTERVAL_SEC // PROBE_INTERVAL_SEC)
    assert len(host.requests) == 1


def _hold(path):
    path.write_bytes(b"")
    held = path.open("rb")
    fcntl.flock(held, fcntl.LOCK_EX)
    return held


async def test_a_held_host_lock_defers_the_observation(tmp_path):
    lock_path = tmp_path / "lock"
    held = _hold(lock_path)
    host = Host(stale=False)
    healer, now, patches = make(host)
    del healer._host_lock_free
    with (
        patches[0],
        patches[1],
        patches[2],
        patch.object(tor_heal_history, "HOST_LOCK_FILE", str(lock_path)),
    ):
        await cycle(healer, now, 1)
        assert host.requests == []
        held.close()
        await cycle(healer, now, 1)
    assert len(host.requests) == 1


def test_only_local_nodes_can_trigger_a_peerless_reset():
    tari, monero = Peers(), Peers()
    assert local_peer_health(tari, True, monero, True) == {"tari": tari, "monerod": monero}
    assert local_peer_health(tari, False, monero, True) == {"monerod": monero}
    assert local_peer_health(tari, None, monero, False) == {}


async def test_a_held_host_lock_defers_the_peerless_reset():
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(since=0.0, peers=0)})
    healer._host_lock_free = lambda: False
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2)
        assert host.submits == []
        healer._host_lock_free = lambda: True
        await cycle(healer, now, 1)
    assert host.submits == ["tor-recover:tari"]


class RestartingHost(Host):
    def __init__(self, tari):
        super().__init__(stale=False)
        self.tari, self.now = tari, None

    def write(self, request):
        if request["action"] == "tor-recover":
            self.tari.zero_peers_since = self.now[0]
        return super().write(request)


def chronic_tari(notify=None, recover="applied"):
    tari = Peers(since=0.0, peers=0)
    host = RestartingHost(tari)
    host.recover = recover
    healer, now, patches = make(host, peerless={"tari": tari}, notify=notify)
    host.now = now
    return host, tari, healer, now, patches


async def test_a_node_that_stays_peerless_gets_one_reset_per_episode():
    notify = AsyncMock(return_value=True)
    host, tari, healer, now, patches = chronic_tari(notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 20 * 3600 // PROBE_INTERVAL_SEC)
        assert len(healer._disruptive) == 1
        await cycle(healer, now, 52 * 3600 // PROBE_INTERVAL_SEC)
    assert host.submits == ["tor-recover:tari"]
    texts = [call.args[0] for call in notify.await_args_list]
    assert len(texts) == 1 and "No further automatic reset" in texts[0]


async def test_a_spent_node_is_reset_again_after_it_has_reported_peers():
    host, tari, healer, now, patches = chronic_tari()
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2 * STALE_RETRY_SEC // PROBE_INTERVAL_SEC)
        tari.zero_peers_since, tari.peers = None, 3
        await cycle(healer, now, 1)
        tari.zero_peers_since, tari.peers = now[0], 0
        await cycle(healer, now, 2 * STALE_RETRY_SEC // PROBE_INTERVAL_SEC)
    assert host.submits == ["tor-recover:tari", "tor-recover:tari"]


async def outage_after_a_day(peer_health):
    host, tari, healer, now, patches = chronic_tari()
    healer._peer_health = peer_health(tari)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 20 * 3600 // PROBE_INTERVAL_SEC)
        before = len(host.submits)
        healer._probe = lambda: (False, "probe failed")
        await cycle(healer, now, 6 * 3600 // PROBE_INTERVAL_SEC)
    return host.submits[:before], host.submits[before:], healer._attempts


async def test_a_chronic_peerless_node_leaves_the_outage_ladder_its_budget():
    _, baseline, baseline_attempts = await outage_after_a_day(lambda tari: {})
    earlier, ladder, attempts = await outage_after_a_day(lambda tari: {"tari": tari})
    assert earlier == ["tor-recover:tari"]
    assert ladder == baseline
    assert attempts == baseline_attempts


async def test_the_peerless_trigger_stays_quiet_while_probes_fail():
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(since=0.0, peers=0)})
    healer._probe = lambda: (False, "probe failed")
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 3)
    assert "tor-recover:tari" not in host.submits


async def test_a_refused_peerless_reset_is_not_retried_until_the_node_has_peers():
    notify = AsyncMock(return_value=True)
    host, tari, healer, now, patches = chronic_tari(notify, recover="failed")
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 72 * 3600 // PROBE_INTERVAL_SEC)
        assert host.submits == ["tor-recover:tari"]
        assert "no further automatic reset follows for tari" in notify.await_args.args[0]
        healer._probe = lambda: (False, "probe failed")
        tari.zero_peers_since, tari.peers = None, 2
        await cycle(healer, now, 1)
        healer._probe = lambda: (True, "probe answered")
        tari.zero_peers_since, tari.peers = now[0], 0
        await cycle(healer, now, 2 * STALE_RETRY_SEC // PROBE_INTERVAL_SEC)
    assert host.submits.count("tor-recover:tari") == 2


async def test_two_spent_nodes_are_named_together_in_one_alert():
    host = Host(stale=False, recover="failed")
    notify = AsyncMock(return_value=True)
    peers = {"tari": Peers(since=0.0, peers=0), "monerod": Peers(since=0.0, peers=0)}
    healer, now, patches = make(host, peerless=peers, notify=notify)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2 * STALE_RETRY_SEC // PROBE_INTERVAL_SEC)
    assert host.submits == ["tor-recover:tari"]
    assert "for tari and monerod until each reports peers again" in notify.await_args.args[0]
