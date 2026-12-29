from unittest.mock import AsyncMock, patch

import pytest

from mining_dashboard.collector import logs
from mining_dashboard.config.config import NODE_DOWN_AFTER_SEC, P2POOL_ZMQ_STALE_SEC
from mining_dashboard.service.health.mining_guard import MiningGuard, p2pool_triggers
from mining_dashboard.service.health.node_health import NodeHealthMonitor
from mining_dashboard.service.metrics import _sync_metric
from mining_dashboard.service.notify import telegram_formatters as tc
from tests.service.notify._alert_service_support import AlertService, _ev, _keys, _svc
from tests.service.notify._telegram_commands_support import _metrics

_ZMQ_DEAD = {"p2pool_zmq": {"label": "P2Pool has received no ZMQ messages for 11 min", "since": 0}}


def _alert(svc, *, refused=True, guard=None, rejected=False):
    return _ev(svc, monero_refused=refused, guard_active=guard or {}, workers_rejected=rejected)


def test_latch_survives_a_dashboard_restart():
    store = {}
    kv = {"kv_get": store.get, "kv_set": store.__setitem__}
    assert _keys(_alert(_svc(**kv), guard=_ZMQ_DEAD, rejected=True)) == [AlertService.EVT_NODE_DOWN]
    restarted = _svc(**kv)
    assert _alert(restarted, guard=_ZMQ_DEAD, rejected=True) == []
    assert _keys(_alert(_svc(**kv), rejected=False)) == [AlertService.EVT_NODE_RECOVERED]
    assert _alert(_svc(**kv), rejected=False) == []


def test_fail_closed_hold_is_not_blamed_on_the_node():
    svc = _svc()
    stopped = {"p2pool_container": {"label": "P2Pool container is not running", "since": 0}}

    def step(guard, held):
        return _ev(
            svc,
            monero_refused=True,
            guard_active=guard,
            workers_rejected=True,
            fail_closed_held=held,
        )

    assert step({}, True) == []
    assert step(stopped, True) == []
    assert step(stopped, False) == []
    assert step({}, False) == []
    assert _keys(step(stopped, False)) == [AlertService.EVT_NODE_DOWN]


def test_refused_address_alone_raises_no_alert():
    svc = _svc()
    for _ in range(3):
        assert _alert(svc) == []


def test_dead_refused_node_alerts_when_workers_are_rejected_once_per_outage():
    now = [0.0]
    guard = MiningGuard(clock=lambda: now[0], wall=lambda: now[0], recovery_after=60)
    svc = _svc()

    def step(at, zmq_age, rejected):
        now[0] = at
        guard.update(p2pool_triggers({"uptime": 1, "out_peers": 1, "zmq_active": zmq_age}))
        return _alert(svc, guard=guard.active, rejected=rejected)

    assert step(0, 1, False) == []
    dead = P2POOL_ZMQ_STALE_SEC + 60
    assert step(3600, dead, False) == []
    assert guard.active == {}
    assert step(3600 + NODE_DOWN_AFTER_SEC - 1, dead, False) == []
    alerts = step(3600 + NODE_DOWN_AFTER_SEC, dead, True)
    assert _keys(alerts) == [AlertService.EVT_NODE_DOWN]
    assert "Mining stopped, workers rejected: P2Pool has received no ZMQ" in alerts[0][1]
    assert "monero.remote.host" in alerts[0][1] and "private IP" in alerts[0][1]
    assert step(7200, dead, True) == []
    assert step(7300, 1, True) == []
    assert step(7400, 1, True) == []
    recovered = step(7500, 1, False)
    assert _keys(recovered) == [AlertService.EVT_NODE_RECOVERED]
    assert "workers readmitted" in recovered[0][1]
    step(8000, dead, False)
    again = step(8000 + NODE_DOWN_AFTER_SEC, dead, True)
    assert _keys(again) == [AlertService.EVT_NODE_DOWN]


@pytest.mark.parametrize(
    ("refused", "guard", "rejected"),
    [
        (True, _ZMQ_DEAD, False),
        (True, {}, True),
        (True, {"tor_container": {"label": "Tor container is restarting", "since": 0}}, True),
        (False, _ZMQ_DEAD, True),
    ],
)
def test_no_refused_outage_alert_without_a_node_caused_rejection(refused, guard, rejected):
    assert _alert(_svc(), refused=refused, guard=guard, rejected=rejected) == []


@pytest.mark.parametrize("key", ["p2pool_monerod", "p2pool_container"])
def test_other_node_symptoms_also_name_the_refused_node(key):
    guard = {key: {"label": "symptom", "since": 0}}
    text = _alert(_svc(), guard=guard, rejected=True)[0][1]
    assert "symptom" in text and "private IP" in text


@pytest.mark.parametrize(
    ("host", "refused"),
    [("node.example", True), ("9.9.9.9", True), ("192.168.50.10", False)],
)
async def test_each_address_kind_through_telegram_and_alert(host, refused):
    with (
        patch.object(logs, "MONERO_NODE_HOST", host),
        patch.object(logs, "MONERO_RPC_URL", f"http://{host}:18081"),
        patch.object(logs._monero_client, "get_sync_status", return_value=None),
        patch.object(
            logs, "_get_remote_monero_sync_status", AsyncMock(return_value={"is_syncing": False})
        ),
    ):
        reading = await logs.get_monero_sync_status()
    now = [0.0]
    health = NodeHealthMonitor(clock=lambda: now[0], ever_up=True)
    health.update(reading["reachable"])
    now[0] = NODE_DOWN_AFTER_SEC
    down = health.update(reading["reachable"])
    metrics = _metrics(monero=_sync_metric({**reading, "down": down}))
    status = tc.format_status(metrics, mining_active=False)
    sync = tc.format_sync(metrics)
    svc = _svc()
    _ev(svc)
    alerts = _ev(
        svc,
        monero_down=down,
        monero_refused=reading.get("refused", False),
        guard_active=_ZMQ_DEAD,
        workers_rejected=True,
    )
    assert _keys(alerts) == [AlertService.EVT_NODE_DOWN]
    assert "synced" not in sync.split("Tari")[0]
    if refused:
        assert "Monero node: ⚠️ not read" in status and "Monero: ⚠️ node not read" in sync
        assert "private IP" in alerts[0][1]
    else:
        assert "Monero node: 🔴 down" in status and "Monero: 🔴 node down" in sync
        assert "Monero node is DOWN" in alerts[0][1] and "private IP" not in alerts[0][1]
