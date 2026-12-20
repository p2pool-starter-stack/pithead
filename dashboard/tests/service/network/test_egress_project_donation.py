import itertools
import json

from mining_dashboard.config import config
from mining_dashboard.config.donation_destination import load_destination
from mining_dashboard.service.network import egress, topology
from mining_dashboard.service.network.egress import CLEARNET, INACTIVE, TOR
from mining_dashboard.service.network.topology_graph import (
    PROJECT_DONATION_ONION_UNREACHABLE,
    _project_donation_route,
)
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


def _destination(available, kind="clearnet"):
    return {"available": available, "kind": kind}


def test_route_helper_maps_the_destination_and_the_knobs():
    for kind in ("onion", "clearnet"):
        assert _project_donation_route(_destination(False, kind), True, True) is None
        assert _project_donation_route(_destination(False, kind), False, False) is None
        assert _project_donation_route(_destination(True, kind), False, False) == INACTIVE
        assert _project_donation_route(_destination(True, kind), False, True) == INACTIVE
        assert _project_donation_route(_destination(True, kind), True, True) == TOR
    assert _project_donation_route(_destination(True, "clearnet"), True, False) == CLEARNET
    assert _project_donation_route(_destination(True, "onion"), True, False) == INACTIVE


def test_the_row_follows_the_helper_for_every_knob_combination(_posture):
    for available, enabled, tor in itertools.product((False, True), repeat=3):
        route = _project_donation_route(_destination(available), enabled, tor)
        p = _posture(project_donation_route=route)
        if route is None:
            assert not any(_ROW in c["to"] for c in _proxy_conns(p))
        else:
            assert _conn(p, _ROW)["route"] == route


def _real_destination(tmp_path, kind):
    data = {
        "recipient": "Pithead",
        "project_address": "4" + "A" * 94,
        "endpoint": ("a" * 56 + ".onion:3333") if kind == "onion" else "donation.example:3333",
        "kind": kind,
        "tls_fingerprint": "" if kind == "onion" else "ab" * 32,
    }
    path = tmp_path / f"{kind}.json"
    path.write_text(json.dumps(data), encoding="utf-8")
    destination = load_destination(path)
    assert destination["available"] is True
    return destination


def _live(monkeypatch, destination, enabled, tor):
    monkeypatch.setattr(egress, "load_destination", lambda: destination)
    monkeypatch.setattr(config, "DONATION_ENABLED", enabled)
    monkeypatch.setattr(config, "DONATION_TOR_ENABLED", tor)
    posture = egress.egress_posture_from_config()
    edges = [e for e in topology.topology_from_config()["edges"] if e["label"].startswith(_EDGE)]
    return posture, edges


def test_the_live_builders_read_the_destination_and_the_donation_knobs(monkeypatch, tmp_path):
    clearnet = _real_destination(tmp_path, "clearnet")
    onion = _real_destination(tmp_path, "onion")
    unavailable = load_destination(tmp_path / "missing.json")
    for destination, enabled, tor, route in (
        (unavailable, True, True, None),
        (clearnet, False, False, INACTIVE),
        (onion, False, False, INACTIVE),
        (clearnet, True, True, TOR),
        (onion, True, True, TOR),
        (clearnet, True, False, CLEARNET),
    ):
        posture, edges = _live(monkeypatch, destination, enabled, tor)
        if route is None:
            assert not any(_ROW in c["to"] for c in _proxy_conns(posture))
            assert edges == []
            continue
        assert _conn(posture, _ROW)["route"] == route
        assert _conn(posture, _ROW)["to"] == _ROW
        (edge,) = edges
        assert (edge["route"], edge["label"]) == (route, _EDGE)
    posture, edges = _live(monkeypatch, clearnet, True, False)
    assert edges[0]["to"] == "internet" and edges[0]["chosen_clearnet"] is True
    assert _LABEL in posture["summary"]["label"]


def test_an_onion_destination_without_tor_is_unreachable_never_a_clearnet_exposure(
    monkeypatch, tmp_path
):
    posture, edges = _live(monkeypatch, _real_destination(tmp_path, "onion"), True, False)
    conn = _conn(posture, _ROW)
    assert conn["route"] == INACTIVE
    assert conn["to"] == f"{_ROW} ({PROJECT_DONATION_ONION_UNREACHABLE})"
    assert "chosen_clearnet" not in conn
    (edge,) = edges
    assert edge["to"] == "tor" and edge["route"] == INACTIVE
    assert edge["label"] == f"{_EDGE} ({PROJECT_DONATION_ONION_UNREACHABLE})"
    assert "chosen_clearnet" not in edge and not edge.get("leak")
    assert "Project donation over clearnet" not in posture["summary"]["label"]
    assert posture["summary"]["all_tor"] is True
