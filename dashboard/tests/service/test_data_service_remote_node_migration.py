"""A node the boot migration refused reads red from the explicit flag, never from connectivity."""

from unittest.mock import MagicMock, patch

import pytest

from mining_dashboard.config.config import remote_node_migrated
from mining_dashboard.service import data_setup
from mining_dashboard.service.data_service import DataService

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


def test_unflagged_monero_keeps_its_own_verdict():
    svc = _svc()
    sync = {"reachable": True, "height": 5, "peers_out": 8}
    with patch.object(data_setup, "remote_node_migrated", lambda n: False):
        svc._observe_monero(sync)
    assert sync["health"]["reasons"] != [REASON]
