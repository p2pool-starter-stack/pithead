from mining_dashboard.service.network.egress import CLEARNET, INACTIVE, TOR, UNKNOWN

_ROW = "Project donation"
_LABEL = "Project donation over clearnet by your choice: your IP is visible to the project endpoint"


def _edges_of(topo):
    return [e for e in topo["edges"] if e["label"] == _ROW]


def test_empty_destination_constants_draw_no_project_edge(_topo):
    topo = _topo()
    assert _edges_of(topo) == []
    assert not any(e.get("leak") or e.get("blocked_by_firewall") for e in topo["edges"])
    assert topo["summary"]["all_tor"] is True


def test_available_and_off_draws_an_inactive_edge_to_the_hub(_topo):
    (edge,) = _edges_of(_topo(project_donation_route=INACTIVE))
    assert (edge["from"], edge["to"], edge["route"], edge["kind"]) == (
        "xmrig-proxy",
        "tor",
        INACTIVE,
        "egress",
    )
    assert not edge.get("leak")
    assert not edge.get("blocked_by_firewall")
    assert "chosen_clearnet" not in edge


def test_enabled_with_tor_draws_the_edge_to_the_hub(_topo):
    (edge,) = _edges_of(_topo(project_donation_route=TOR))
    assert edge["to"] == "tor" and edge["route"] == TOR
    assert not any(e.get("leak") for e in _topo(project_donation_route=TOR)["edges"])


def test_enabled_without_tor_bypasses_to_internet_as_a_choice(_topo):
    for firewall in (False, True):
        topo = _topo(project_donation_route=CLEARNET, firewall=firewall)
        (edge,) = _edges_of(topo)
        assert edge["to"] == "internet" and edge["route"] == CLEARNET
        assert edge["chosen_clearnet"] is True
        assert not edge.get("leak")
        assert not edge.get("blocked_by_firewall")
        assert topo["summary"]["leaks"] == 0
        assert topo["summary"]["all_tor"] is False
        assert _LABEL in topo["summary"]["label"]


def test_the_project_edge_is_placeable_and_the_views_agree(_posture, _topo):
    for route in (INACTIVE, TOR, CLEARNET):
        topo = _topo(project_donation_route=route)
        node_ids = {n["id"] for n in topo["nodes"]}
        (edge,) = _edges_of(topo)
        assert edge["from"] in node_ids and edge["to"] in node_ids
        assert topo["summary"] == _posture(project_donation_route=route)["summary"]


_MIXED = (
    (
        {"monero_route": UNKNOWN},
        ("Project donation over clearnet by your choice", "2 path(s) unverified"),
    ),
    (
        {"tari_route": CLEARNET},
        (
            "clearnet egress path(s) exposing your IP",
            "Project donation over clearnet by your choice",
        ),
    ),
)


def test_mixed_states_keep_every_warning_and_choice_in_both_views(_posture, _topo):
    for overrides, expected in _MIXED:
        posture = _posture(project_donation_route=CLEARNET, **overrides)
        topo = _topo(project_donation_route=CLEARNET, **overrides)
        for summary in (posture["summary"], topo["summary"]):
            for fragment in expected:
                assert fragment in summary["label"], (overrides, summary["label"])
            assert summary["level"] == "warn"
