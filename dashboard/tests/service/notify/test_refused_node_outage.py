from unittest.mock import AsyncMock, patch

import pytest

from mining_dashboard.collector import logs
from mining_dashboard.config.config import NODE_DOWN_AFTER_SEC
from mining_dashboard.config.remote_node_migration import refused_node_message
from mining_dashboard.service.health.node_health import NodeHealthMonitor
from mining_dashboard.service.metrics import _sync_metric
from mining_dashboard.service.notify import telegram_formatters as tc
from tests.service.notify._alert_service_support import AlertService, _ev, _keys, _svc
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
