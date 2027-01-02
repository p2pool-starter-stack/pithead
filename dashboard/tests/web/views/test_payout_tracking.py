import pytest

from mining_dashboard.config import config
from mining_dashboard.web.views.payout_tracking import add_tracking_details, unavailable_reason

ON = {"enabled": True, "reachable": True, "address_match": True}
OFF = {"enabled": False}


@pytest.mark.parametrize(
    ("chain", "summary", "tari_mode", "profile", "node", "code"),
    [
        ("monero", OFF, "local", "balance", "local", "no_view_key"),
        ("monero", OFF, "local", "privacy", "192.168.1.5", "privacy_profile_refused"),
        ("monero", OFF, "local", "privacy", "node.lan", "privacy_profile_refused"),
        ("monero", OFF, "local", "privacy", "node.example.org", "no_view_key"),
        ("monero", OFF, "local", "balance", "192.168.1.5", "no_view_key"),
        ("tari", OFF, "local", "balance", "local", "no_view_key"),
        ("tari", OFF, "remote", "balance", "local", "node_mode_unsupported"),
        ("monero", {**ON, "address_match": False}, "local", "balance", "local", "address_mismatch"),
        ("monero", {**ON, "reachable": False}, "local", "balance", "local", "wallet_unavailable"),
        ("tari", {**ON, "down": True}, "local", "balance", "local", "wallet_unavailable"),
        (
            "monero",
            {**ON, "tracking": {"complete": False}},
            "local",
            "balance",
            "local",
            "wallet_unavailable",
        ),
        ("monero", ON, "local", "balance", "local", None),
    ],
)
def test_each_reason_code(monkeypatch, chain, summary, tari_mode, profile, node, code):
    monkeypatch.setattr(config, "TARI_MODE", tari_mode)
    monkeypatch.setattr(config, "PITHEAD_PROFILE", profile)
    host = config.LOCAL_MONERO_HOST if node == "local" else node
    monkeypatch.setattr(config, "MONERO_NODE_HOST", host)
    assert unavailable_reason(chain, summary) == code


def test_both_chain_summaries_carry_the_code(monkeypatch):
    monkeypatch.setattr(config, "PAYOUT_CONFIRM_ENABLED", False)
    monkeypatch.setattr(config, "TARI_PAYOUT_CONFIRM_ENABLED", False)
    monkeypatch.setattr(config, "TARI_MODE", "local")
    earnings = {"confirmed": dict(OFF), "tari_confirmed": dict(OFF)}
    add_tracking_details(earnings, None)
    assert {s["tracking_unavailable_reason"] for s in earnings.values()} == {"no_view_key"}
