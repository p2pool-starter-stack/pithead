import itertools

from mining_dashboard.config import config
from mining_dashboard.service.network import egress, topology
from mining_dashboard.service.network.egress import CLEARNET, INACTIVE, TOR
from mining_dashboard.service.network.topology_graph import _project_donation_route
from mining_dashboard.web.views.views import _egress_badge

_ROW = "Pithead project donation"
_EDGE = "Project donation"
_FEE_ROW = "xmrig-proxy built-in fee"
_LABEL = "Project donation over clearnet by your choice: your IP is visible to the project endpoint"


def _proxy_conns(posture):
    return next(c for c in posture["components"] if c["name"] == "xmrig-proxy")["conns"]


def _conn(posture, needle):
    return next(c for c in _proxy_conns(posture) if needle in c["to"])


def test_empty_destination_constants_show_no_project_row_and_keep_the_renamed_fee_row(_posture):
    p = _posture()
    assert not any(_ROW in c["to"] for c in _proxy_conns(p))
    assert _conn(p, _FEE_ROW)["route"] == INACTIVE


def test_available_and_off_is_inactive(_posture):
    p = _posture(project_donation_route=INACTIVE)
    assert _conn(p, _ROW)["route"] == INACTIVE
    assert "chosen_clearnet" not in _conn(p, _ROW)
    assert p["summary"]["leaks"] == 0
    assert p["summary"]["all_tor"] is True


def test_enabled_with_tor_rides_tor(_posture):
    p = _posture(project_donation_route=TOR)
    assert _conn(p, _ROW)["route"] == TOR
    assert p["summary"]["leaks"] == 0
    assert p["summary"]["all_tor"] is True


def test_enabled_without_tor_is_a_chosen_clearnet_route_never_a_leak(_posture):
    for firewall in (False, True):
        p = _posture(project_donation_route=CLEARNET, firewall=firewall)
        conn = _conn(p, _ROW)
        assert conn["route"] == CLEARNET
        assert conn["chosen_clearnet"] is True
        assert "blocked_by_firewall" not in conn
        assert p["summary"]["leaks"] == 0
        assert p["summary"]["all_tor"] is False
        assert p["summary"]["level"] == "warn"
        assert _LABEL in p["summary"]["label"]
        assert _egress_badge(p["summary"])["variant"] == "warn"


def test_the_project_route_is_classified_exactly_like_the_xvb_one(_posture):
    for firewall in (False, True):
        p = _posture(firewall=firewall, xvb_tor=False, project_donation_route=CLEARNET)
        xvb = _conn(p, "XvB donation pool")
        project = _conn(p, _ROW)
        assert set(xvb) == set(project) == {"to", "route", "chosen_clearnet"}
        assert xvb["chosen_clearnet"] is True and project["chosen_clearnet"] is True
        assert p["summary"]["leaks"] == 0
        assert "XvB clearnet by your choice" in p["summary"]["label"]
        assert _LABEL in p["summary"]["label"]


def test_route_helper_maps_the_destination_and_the_knobs():
    assert _project_donation_route(False, True, True) is None
    assert _project_donation_route(False, False, False) is None
    assert _project_donation_route(True, False, False) == INACTIVE
    assert _project_donation_route(True, False, True) == INACTIVE
    assert _project_donation_route(True, True, True) == TOR
    assert _project_donation_route(True, True, False) == CLEARNET


def test_the_row_follows_the_helper_for_every_knob_combination(_posture):
    for available, enabled, tor in itertools.product((False, True), repeat=3):
        route = _project_donation_route(available, enabled, tor)
        p = _posture(project_donation_route=route)
        if route is None:
            assert not any(_ROW in c["to"] for c in _proxy_conns(p))
        else:
            assert _conn(p, _ROW)["route"] == route


def test_the_live_builders_read_the_destination_and_the_donation_knobs(monkeypatch):
    for available, enabled, tor in (
        (False, True, True),
        (True, False, False),
        (True, True, True),
        (True, True, False),
    ):
        route = _project_donation_route(available, enabled, tor)
        monkeypatch.setattr(egress, "load_destination", lambda a=available: {"available": a})
        monkeypatch.setattr(topology, "load_destination", lambda a=available: {"available": a})
        monkeypatch.setattr(config, "DONATION_ENABLED", enabled)
        monkeypatch.setattr(config, "DONATION_TOR_ENABLED", tor)
        posture = egress.egress_posture_from_config()
        conns = _proxy_conns(posture)
        edges = [e for e in topology.topology_from_config()["edges"] if e["label"] == _EDGE]
        if route is None:
            assert not any(_ROW in c["to"] for c in conns)
            assert edges == []
        else:
            assert _conn(posture, _ROW)["route"] == route
            assert edges[0]["route"] == route
