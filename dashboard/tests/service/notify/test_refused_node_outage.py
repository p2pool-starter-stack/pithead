from unittest.mock import AsyncMock, patch

import pytest

from mining_dashboard.collector import logs
from mining_dashboard.config.config import NODE_DOWN_AFTER_SEC, NODE_RECOVERY_AFTER_SEC
from mining_dashboard.config.remote_node_migration import refused_node_message
from mining_dashboard.service.health.node_health import NodeHealthMonitor
from mining_dashboard.service.metrics import _sync_metric
from mining_dashboard.service.notify import telegram_formatters as tc
from tests.service.notify._alert_service_support import (
    _PROCESS_SIGNALS,
    AlertService,
    _ev,
    _FakeNotifier,
    _keys,
    _svc,
)
from tests.service.notify._telegram_commands_support import _metrics


@pytest.mark.parametrize(
    ("host", "flag", "refused"),
    [
        ("node.example", "", True),
        ("9.9.9.9", "", True),
        ("127.0.0.1", "monero", True),
        ("192.168.50.10", "", False),
    ],
)
async def test_each_address_kind_through_telegram_and_alert(monkeypatch, host, flag, refused):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", flag)
    with (
        patch.object(logs, "MONERO_NODE_HOST", host),
        patch.object(logs, "MONERO_RPC_URL", f"http://{host}:18081"),
        patch.object(logs._monero_client, "get_sync_status", return_value=None),
        patch.object(
            logs, "_get_remote_monero_sync_status", AsyncMock(return_value={"is_syncing": False})
        ),
    ):
        reading = await logs.get_monero_sync_status()
    assert bool(reading.get("refused")) is refused
    assert reading["reachable"] is False
    now = [0.0]
    health = NodeHealthMonitor(clock=lambda: now[0], ever_up=True)
    svc = _svc()

    def step(at):
        now[0] = at
        down = health.update(reading["reachable"])
        return down, _ev(
            svc,
            monero_down=down,
            monero_refused=reading.get("refused", False),
            workers_rejected=down,
        )

    assert step(0) == (False, [])
    assert step(NODE_DOWN_AFTER_SEC - 1) == (False, [])
    down, alerts = step(NODE_DOWN_AFTER_SEC)
    assert _keys(alerts) == [AlertService.EVT_NODE_DOWN]
    assert "Monero node is DOWN" in alerts[0][1]
    assert (refused_node_message("monero") in alerts[0][1]) is refused
    assert step(NODE_DOWN_AFTER_SEC + 3600) == (True, [])

    metrics = _metrics(monero=_sync_metric({**reading, "down": down}))
    status = tc.format_status(metrics, mining_active=False)
    sync = tc.format_sync(metrics)
    assert "synced" not in sync.split("Tari")[0]
    if refused:
        assert "Monero node: ⚠️ not read" in status and "Monero: ⚠️ node not read" in sync
    else:
        assert "Monero node: 🔴 down" in status and "Monero: 🔴 node down" in sync


@pytest.mark.parametrize("required", [True, False])
@pytest.mark.parametrize("refused", [True, False])
def test_a_refused_tari_node_is_named_in_its_down_alert(refused, required):
    svc = _svc()
    _ev(svc, tari_refused=refused, tari_required=required)
    outage = dict(
        tari_down=True, tari_refused=refused, tari_required=required, workers_rejected=required
    )
    alerts = _ev(svc, **outage)
    assert _keys(alerts) == [AlertService.EVT_NODE_DOWN]
    assert "Tari node is DOWN" in alerts[0][1]
    assert (refused_node_message("tari") in alerts[0][1]) is refused
    assert _ev(svc, **outage) == []


class _Dashboard:
    def __init__(self, store, node="monero", notifier=None):
        self.node = node
        self.now = 0.0
        self.health = NodeHealthMonitor(clock=lambda: self.now, ever_up=True)
        self.svc = _svc(notifier, kv_get=store.get, kv_set=store.__setitem__)

    async def run(self, seconds, refused=False, reachable=None, **extra):
        reachable = not refused if reachable is None else reachable
        notifier = self.svc.notifier
        already = len(notifier.sent_events)
        for _ in range(0, seconds, 30):
            down = self.health.update(reachable)
            signals = {
                **_PROCESS_SIGNALS,
                "monero_down": False,
                "egress_firewall": None,
                "watchdog": None,
                f"{self.node}_down": down,
                f"{self.node}_refused": refused,
                f"{self.node}_healthy": self.health.healthy,
                "workers_rejected": down,
                **extra,
            }
            await self.svc.process(**signals)
            self.now += 30
        return notifier.sent_events[already:]


DOWN, RECOVERED = [AlertService.EVT_NODE_DOWN], [AlertService.EVT_NODE_RECOVERED]


@pytest.mark.parametrize("node", ["monero", "tari"])
async def test_one_alert_and_one_recovery_across_dashboard_restarts(node):
    store = {}
    for _ in range(2):
        assert await _Dashboard(store, node).run(3600, refused=True) == DOWN
        assert await _Dashboard(store, node).run(3600, refused=True) == []
        fixed = _Dashboard(store, node)
        assert await fixed.run(NODE_RECOVERY_AFTER_SEC) == []
        assert await fixed.run(3600) == RECOVERED
        assert await _Dashboard(store, node).run(3600) == []


@pytest.mark.parametrize("hold", [{"miner_released": False}, {"workers_rejected": True}])
async def test_monero_recovery_waits_for_the_workers(hold):
    store = {}
    await _Dashboard(store).run(3600, refused=True)
    fixed = _Dashboard(store)
    assert await fixed.run(3600, **hold) == []
    fixed.svc._prev_released = True
    assert await fixed.run(60) == RECOVERED


async def test_monero_failing_again_while_the_workers_wait_alerts_as_a_new_outage():
    store = {}
    await _Dashboard(store).run(3600, refused=True)
    fixed = _Dashboard(store)
    assert await fixed.run(3600, workers_rejected=True) == []
    assert await fixed.run(3600, reachable=False) == DOWN
    assert refused_node_message("monero") not in fixed.svc.notifier.sent[-1]
    assert await fixed.run(3600) == RECOVERED


@pytest.mark.parametrize("node", ["monero", "tari"])
async def test_a_wrong_private_address_first_continues_the_same_outage(node):
    store = {}
    assert await _Dashboard(store, node).run(3600, refused=True) == DOWN
    wrong = _Dashboard(store, node)
    assert await wrong.run(3600, reachable=False) == []
    assert await wrong.run(30, reachable=True) == []
    assert await wrong.run(3600, reachable=False) == []
    assert await _Dashboard(store, node).run(3600) == RECOVERED


async def test_an_undelivered_alert_is_sent_after_a_restart():
    store = {}
    offline = _FakeNotifier()
    with patch.object(offline, "send", return_value=False) as send:
        await _Dashboard(store, notifier=offline).run(3600, refused=True)
    assert send.called
    assert await _Dashboard(store).run(3600, refused=True) == DOWN


async def test_an_alert_that_is_switched_off_is_sent_once_switched_on():
    store = {}
    muted = _FakeNotifier(allow=set())
    assert await _Dashboard(store, notifier=muted).run(3600, refused=True) == []
    assert await _Dashboard(store).run(3600, refused=True) == DOWN


async def test_notifications_off_forget_the_outage():
    store = {}
    await _Dashboard(store).run(3600, refused=True)
    await _Dashboard(store, notifier=_FakeNotifier(enabled=False)).run(60, refused=True)
    assert await _Dashboard(store).run(3600) == []


@pytest.mark.parametrize("failing", ["_wallet_edges", "_drop_latches"])
async def test_notifications_off_run_each_update_when_another_one_fails(failing, caplog):
    store = {}
    await _Dashboard(store).run(3600, refused=True)
    off = _Dashboard(store, notifier=_FakeNotifier(enabled=False))
    updates = {
        name: patch.object(off.svc, name, side_effect=getattr(off.svc, name))
        for name in ("_wallet_edges", "_drop_latches")
    }
    updates[failing] = patch.object(off.svc, failing, side_effect=RuntimeError)
    with updates["_wallet_edges"] as wallet, updates["_drop_latches"] as latches:
        with caplog.at_level("DEBUG"):
            await off.run(30, refused=True)
    assert wallet.called and latches.called
    message = {
        "_wallet_edges": "Wallet baseline update failed (RuntimeError)",
        "_drop_latches": "Refused-node latch drop failed (RuntimeError)",
    }
    assert [r.getMessage() for r in caplog.records if "failed" in r.getMessage()] == [
        message[failing]
    ]


async def test_turning_tari_off_ends_its_outage_without_a_recovery_message():
    store = {}
    await _Dashboard(store, "tari").run(3600, refused=True)
    assert await _Dashboard(store, "tari").run(3600, tari_healthy=None) == []
    assert await _Dashboard(store, "tari").run(3600, refused=True) == DOWN


async def test_an_ordinary_outage_is_not_carried_over_a_restart():
    store = {}
    first = _Dashboard(store)
    assert await first.run(30) == []
    assert await first.run(3600, reachable=False) == DOWN
    assert await _Dashboard(store).run(3600) == []
