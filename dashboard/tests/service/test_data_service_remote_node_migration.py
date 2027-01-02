from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from mining_dashboard.config.remote_node_migration import remote_node_migrated
from mining_dashboard.service import data_setup
from mining_dashboard.service.data_service import DataService
from mining_dashboard.service.health.node_alert import REFUSED_TITLE, build_node_alert

REASON = "hostname no longer allowed, use an IP literal (a private address only)"


def _svc():
    sm = MagicMock()
    sm.load_snapshot.return_value = None
    return DataService(sm, MagicMock(), MagicMock())


@pytest.mark.parametrize(
    ("value", "node", "expected"),
    [
        ("", "monero", False),
        ("monero", "monero", True),
        ("monero", "tari", False),
        ("monero,tari", "tari", True),
        ("tarix", "tari", False),
    ],
)
def test_flag_names_the_refused_nodes(monkeypatch, value, node, expected):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", value)
    assert remote_node_migrated(node) is expected


def test_monero_verdict_is_red_with_the_migration_text_even_when_reachable():
    svc = _svc()
    sync = {"reachable": True, "height": 5, "peers_out": 8}
    with patch.object(data_setup, "remote_node_migrated", lambda n: n == "monero"):
        svc._observe_monero(sync)
    assert sync["health"]["level"] == "red"
    assert sync["health"]["reasons"] == [REASON]


async def test_tari_verdict_is_red_with_the_migration_text_even_when_reachable():
    svc = _svc()
    sync = {"reachable": True, "is_syncing": False}
    with patch.object(data_setup, "remote_node_migrated", lambda n: n == "tari"):
        down = await svc._observe_tari(MagicMock(), sync)
    assert down is False
    assert sync["health"]["level"] == "red"
    assert sync["health"]["reasons"] == [REASON]


@pytest.mark.parametrize(("flag", "calls"), [("tari", 0), ("monero", 1), ("", 1)])
async def test_the_tari_client_is_never_called_for_a_flagged_node(monkeypatch, flag, calls):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", flag)
    client = MagicMock()
    client.get_sync_status = AsyncMock(return_value={"reachable": True, "is_syncing": False})
    reading = await _svc()._read_tari(client)
    assert client.get_sync_status.await_count == calls
    assert reading["reachable"] is (calls == 1)
    assert reading.get("refused", False) is (calls == 0)


def test_unflagged_monero_keeps_its_own_verdict():
    svc = _svc()
    sync = {"reachable": True, "height": 5, "peers_out": 8}
    with patch.object(data_setup, "remote_node_migrated", lambda n: False):
        svc._observe_monero(sync)
    assert sync["health"]["reasons"] != [REASON]


@pytest.mark.parametrize(
    ("flag", "health", "nodes", "extra"),
    [
        ("tari", {"level": "green"}, ["tari"], []),
        ("monero,tari", {}, ["monero", "tari"], []),
        ("tari", {"level": "red", "reasons": ["no peers"]}, ["tari"], ["no peers"]),
    ],
)
def test_the_banner_names_each_refused_node(monkeypatch, flag, health, nodes, extra):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", flag)
    alert = build_node_alert({"monero_sync": {"health": health}})
    assert alert["title"] == REFUSED_TITLE
    assert [r.split(".")[0] for r in alert["reasons"][: len(nodes)]] == nodes
    assert alert["reasons"][len(nodes) :] == extra
