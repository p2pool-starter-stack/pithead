from unittest.mock import patch

from mining_dashboard.web.views.views import build_pool_network


class TestMoneroCardView:
    def test_monero_health_fields_for_the_card(self, _metrics):
        # #2499: peers, the age of the last height change, and the reason text with the numbers.
        health = {
            "level": "red",
            "peers_visible": True,
            "peers_out": 0,
            "peers_in": 2,
            "advance_age_sec": 125,
            "reasons": ["0 outgoing peers for 11 min"],
            "advice": "restart monerod",
        }
        m = build_pool_network({"monero_sync": {"health": health}}, _metrics())["monero"]["health"]
        assert m["level"] == "red"
        assert m["status"] == "0 outgoing peers for 11 min"
        assert m["peers"] == "0 out / 2 in"
        assert m["moved"] == "2m 5s ago"
        assert "30 minutes" in m["tooltip"]
        health.update(level="green", reasons=[], advice="", peers_out=8)
        ok = build_pool_network({"monero_sync": {"health": health}}, _metrics())["monero"]["health"]
        assert ok["status"] == "At tip, with peers" and ok["peers"] == "8 out / 2 in"

    def test_monero_health_remote_or_absent_says_peers_not_visible(self, _metrics):
        for sync in ({"health": {"level": "unknown", "peers_visible": False}}, {}):
            h = build_pool_network({"monero_sync": sync}, _metrics())["monero"]["health"]
            assert h["level"] == "unknown" and h["peers"] == "—"
            assert "Peers not visible" in h["status"]

    def test_unreachable_node_says_so_instead_of_claiming_peers_are_hidden(self, _metrics):
        unreachable = {"level": "unknown", "peers_visible": False, "reachable": False}
        h = build_pool_network({"monero_sync": {"health": unreachable}}, _metrics())["monero"][
            "health"
        ]
        assert h["level"] == "unknown" and "not answering" in h["status"]

    def test_a_refused_node_address_says_what_to_change(self, _metrics):
        from mining_dashboard.service.health.monero_health import MoneroChainHealth

        refused = {"is_syncing": False, "reachable": True, "refused": True}
        verdict = MoneroChainHealth().observe(refused, local=False)
        h = build_pool_network({"monero_sync": {"health": verdict}}, _metrics())["monero"]["health"]
        assert h["level"] == "unknown"
        assert "monero.remote.host is not a private IP address" in h["status"]

    async def test_a_down_private_node_never_reads_as_a_refused_address(self, _metrics):
        import mining_dashboard.collector.logs as logs
        from mining_dashboard.service.health.monero_health import MoneroChainHealth

        with (
            patch.object(logs, "MONERO_NODE_HOST", "192.168.50.10"),
            patch.object(logs, "MONERO_RPC_URL", "http://192.168.50.10:18081"),
            patch.object(logs._monero_client, "get_sync_status", return_value=None),
        ):
            down = await logs.get_monero_sync_status()
        verdict = MoneroChainHealth().observe(down, local=False)
        h = build_pool_network({"monero_sync": {"health": verdict}}, _metrics())["monero"]["health"]
        assert "Node not answering" in h["status"]
        assert "Not read" not in h["status"]


def test_syncing_health_never_claims_at_tip_and_keeps_peer_numbers():
    from mining_dashboard.service.health.monero_health import MoneroChainHealth
    from mining_dashboard.web.views.monero_view import _health

    verdict = MoneroChainHealth().observe(
        {"height": 100, "peers_out": 8, "peers_in": 2, "is_syncing": True}
    )
    card = _health(verdict)
    assert card["level"] == "unknown" and card["status"] == "Node is syncing — no at-tip verdict"
    assert card["peers"] == "8 out / 2 in" and card["advice"] == ""
