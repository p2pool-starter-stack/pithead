from contextlib import contextmanager
from unittest.mock import AsyncMock, patch

import pytest

from mining_dashboard.config import config
from mining_dashboard.service.health import tor_heal
from mining_dashboard.service.health.node_alert import build_node_alert, tor_heal_status
from mining_dashboard.service.health.tor_heal import (
    DISRUPTIVE_SPACING_SEC,
    DISRUPTIVE_WINDOW_SEC,
    MAX_DISRUPTIVE_PER_DAY,
    PROBE_INTERVAL_SEC,
)
from mining_dashboard.service.health.tor_heal_history import PEERLESS_TRIGGER_SEC, STALE_RETRY_SEC
from tests.service.health.test_tor_heal_stale_consensus import (
    Host,
    Peers,
    control_channel,  # noqa: F401
    cycle,
    make,
)

RED = {"level": "red", "reasons": ["0 outgoing peers for 30 min"]}


class CooldownHost(Host):
    def __init__(self, now, lock_held=False, tari=None):
        super().__init__(stale=False)
        self.now, self.lock_held, self.tari = now, lock_held, tari
        self.stamp = -STALE_RETRY_SEC
        self.results = {}
        self.recoveries = []

    def submit(self, action, **_):
        self.submits.append(action)
        request_id = f"{action}-{len(self.submits)}"
        answer = {"status": "applied"}
        if action == "tor-newnym":
            answer = {"status": "rejected", "error": "budget or cooldown"}
        elif action == "tor-recover":
            answer = self.recover_now()
        self.results[request_id] = answer
        return request_id

    def write(self, request):
        if request["action"] == "tor-recover":
            return self.submit("tor-recover")
        return super().write(request)

    def recover_now(self):
        left = max(self.stamp + STALE_RETRY_SEC - self.now[0], 0)
        refused = self.lock_held or left > 0
        if not refused:
            self.stamp, left = self.now[0], STALE_RETRY_SEC
            if self.tari is not None:
                self.tari.zero_peers_since, self.tari.peers = None, 3
        self.recoveries.append((self.now[0], "failed" if refused else "applied"))
        return {
            "status": "failed" if refused else "applied",
            "error": "refused by the host" if refused else "",
            "attempted": not refused,
            "cooldown_sec": int(left),
        }

    def result(self, request_id):
        return self.results.get(request_id) or super().result(request_id)


@contextmanager
def serving(host):
    with (
        patch("mining_dashboard.service.control_service.submit", host.submit),
        patch("mining_dashboard.service.control_service.result", host.result),
        patch("mining_dashboard.service.request_spool.write", host.write),
    ):
        yield


async def outage_then_peerless_tari(lock_held, monkeypatch):
    monkeypatch.setattr(tor_heal, "get_container_health", AsyncMock(return_value={}))
    notify = AsyncMock(return_value=True)
    tari = Peers()
    healer, now, _ = make(Host(False), peerless={"tari": tari}, notify=notify)
    host = CooldownHost(now, lock_held=lock_held)
    restarts = []
    healer._restart_tor = AsyncMock(side_effect=lambda at, *_: restarts.append(at))
    healer._probe = lambda: (False, "probe failed")
    with serving(host):
        while not restarts:
            await cycle(healer, now, 1)
        host.lock_held, host.tari = False, tari
        healer._probe = lambda: (True, "probe answered")
        tari.zero_peers_since, tari.peers = now[0], 0
        await cycle(healer, now, 7 * 3600 // PROBE_INTERVAL_SEC)
    return host, healer, restarts[0]


async def test_a_peerless_reset_after_an_outage_waits_for_the_disruptive_spacing(monkeypatch):
    host, healer, restarted = await outage_then_peerless_tari(True, monkeypatch)
    assert [status for _, status in host.recoveries] == ["failed", "applied"]
    waited = host.recoveries[1][0] - restarted
    assert DISRUPTIVE_SPACING_SEC <= waited <= DISRUPTIVE_SPACING_SEC + PROBE_INTERVAL_SEC
    assert healer._peerless_spent == frozenset()


async def test_a_peerless_reset_after_an_outage_waits_for_the_host_cooldown(monkeypatch):
    host, healer, _ = await outage_then_peerless_tari(False, monkeypatch)
    assert [status for _, status in host.recoveries] == ["applied", "applied"]
    waited = host.recoveries[1][0] - host.recoveries[0][0]
    assert STALE_RETRY_SEC <= waited <= STALE_RETRY_SEC + 2 * PROBE_INTERVAL_SEC
    assert healer._peerless_spent == frozenset()


async def test_a_reset_refused_by_an_unknown_cooldown_is_deferred_not_spent():
    tari = Peers(since=0.0, peers=0)
    notify = AsyncMock(return_value=True)
    healer, now, _ = make(Host(False), peerless={"tari": tari}, notify=notify)
    host = CooldownHost(now, tari=tari)
    host.stamp = now[0] - 4 * 3600
    with serving(host):
        await cycle(healer, now, 2)
        assert [status for _, status in host.recoveries] == ["failed"]
        assert healer._peerless_spent == frozenset()
        assert healer._disruptive == []
        assert "was deferred" in notify.await_args.args[0]
        assert "deferred" in tor_heal_status(healer)["cache_reset"]
        await cycle(healer, now, 2 * 3600 // PROBE_INTERVAL_SEC + 1)
    assert [status for _, status in host.recoveries] == ["failed", "applied"]


@pytest.mark.parametrize(
    "stale, peerless, cause",
    [(True, False, "cached consensus 61200 s old"), (False, True, "tari without peers")],
)
async def test_a_trigger_at_the_daily_cap_is_reported_once(stale, peerless, cause):
    host = Host(stale=stale)
    notify = AsyncMock(return_value=True)
    peers = {"tari": Peers(since=0.0, peers=0)} if peerless else {}
    healer, now, patches = make(host, peerless=peers, notify=notify)
    healer._disruptive = [now[0]] * MAX_DISRUPTIVE_PER_DAY
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 150 * 60 // PROBE_INTERVAL_SEC)
        assert host.submits == ["tor-heal-exhausted"]
        assert notify.await_count == 1
        text = notify.await_args.args[0]
        assert "past its cap" in text and cause in text
        alert = build_node_alert(
            {"monero_sync": {"health": RED}, "tor_heal": tor_heal_status(healer)}
        )
        assert len(alert["heal"]) == 1
        assert "has spent its 4 disruptive actions" in alert["heal"][0]
        now[0] += DISRUPTIVE_WINDOW_SEC
        await cycle(healer, now, 1)
    assert host.submits[1].startswith("tor-recover")
    assert tor_heal_status(healer)["cache_reset_capped"] is False


async def test_an_undelivered_cap_report_is_sent_again_without_a_second_audit_record():
    host = Host(stale=False)
    notify = AsyncMock(side_effect=[False, True, True])
    healer, now, patches = make(host, peerless={"tari": Peers(since=0.0, peers=0)}, notify=notify)
    healer._disruptive = [now[0]] * MAX_DISRUPTIVE_PER_DAY
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 6)
    assert notify.await_count == 2
    assert host.submits == ["tor-heal-exhausted"]


async def test_no_peerless_reset_is_requested_while_the_control_channel_is_off(monkeypatch):
    monkeypatch.setattr(config, "DASHBOARD_CONTROL_ENABLED", False)
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(since=0.0, peers=0)})
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 24 * 3600 // PROBE_INTERVAL_SEC)
    assert host.submits == [] and host.requests == []
    assert healer._disruptive == []
    assert healer._peerless_spent == frozenset()


async def test_peerless_time_before_egress_returned_is_not_reported_at_the_cap():
    host = Host(stale=False)
    healer, now, patches = make(host, peerless={"tari": Peers(since=0.0, peers=0)})
    healer._disruptive = [now[0]] * MAX_DISRUPTIVE_PER_DAY
    healer._probe = lambda: (False, "probe failed")
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 1)
        healer._probe = lambda: (True, "probe answered")
        now[0] += 2 * PROBE_INTERVAL_SEC
        await cycle(healer, now, PEERLESS_TRIGGER_SEC // PROBE_INTERVAL_SEC)
        assert host.submits == []
        await cycle(healer, now, 1)
    assert host.submits == ["tor-heal-exhausted"]


@pytest.mark.parametrize(
    "answer, slots",
    [
        ({"status": "failed", "attempted": False, "cooldown_sec": 0}, 0),
        ({"status": "rejected"}, 0),
        ({"status": "failed", "attempted": True, "cooldown_sec": 0}, 1),
    ],
)
async def test_only_a_reset_that_touched_tor_spends_a_slot_and_owns_its_restart(
    answer, slots, monkeypatch, caplog
):
    tor = {"started_at": 100.0, "running": True}
    monkeypatch.setattr(tor_heal, "get_container_health", AsyncMock(return_value={"tor": tor}))
    host = Host(stale=True)
    read = host.result
    host.result = lambda rid: answer if rid == "recover" else read(rid)
    healer, now, patches = make(host)
    with patches[0], patches[1], patches[2], caplog.at_level("INFO", logger="TorHeal"):
        await cycle(healer, now, 2)
        assert host.submits == ["tor-recover"]
        tor["started_at"] = 200.0
        await cycle(healer, now, 2)
    assert len(healer._disruptive) == slots
    outside = [r for r in caplog.records if "outside the self-heal" in r.getMessage()]
    assert bool(outside) is (slots == 0)


async def test_a_reset_with_the_fourth_slot_is_not_reported_as_capped_on_the_old_reading():
    host = Host(stale=True)
    healer, now, patches = make(host)
    healer._disruptive = [now[0] - 2 * DISRUPTIVE_SPACING_SEC] * (MAX_DISRUPTIVE_PER_DAY - 1)
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 2)
        host.stale = False
        await cycle(healer, now, 12)
    assert host.submits == ["tor-recover"]


@pytest.mark.parametrize(
    "recover, peers_after, expected",
    [
        ("failed", 0, "directory-cache reset refused or failed"),
        ("applied", 0, "directory-cache reset applied, monerod still without peers"),
        ("applied", 5, "directory-cache reset applied, monerod reconnected"),
    ],
)
async def test_the_banner_names_the_cache_reset_outcome(recover, peers_after, expected):
    host = Host(stale=False, recover=recover)
    monerod = Peers(since=0.0, peers=0)
    healer, now, patches = make(host, peerless={"monerod": monerod})
    with patches[0], patches[1], patches[2]:
        await cycle(healer, now, 1)
        pending = tor_heal_status(healer)
        assert pending["cache_reset"] == "directory-cache reset requested"
        monerod.peers = peers_after
        await cycle(healer, now, 5)
    status = tor_heal_status(healer)
    assert status["attempts"] == 0
    alert = build_node_alert({"monero_sync": {"health": RED}, "tor_heal": status})
    assert len(alert["heal"]) == 1
    assert alert["heal"][0].startswith(f"Tor auto-heal: {expected}, ")
    assert alert["heal"][0].endswith(
        "min ago (monerod without peers for 20 minutes while clearnet probes pass)."
    )
