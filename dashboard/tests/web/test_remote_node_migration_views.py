from types import SimpleNamespace

from mining_dashboard.web.views.infra_views import build_tari
from mining_dashboard.web.views.monero_view import build_monero

REASON = "hostname no longer allowed, use an IP literal"


def test_monero_card_reports_the_migration_before_the_poll_loop_sets_a_verdict(monkeypatch):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", "monero")
    health = build_monero({}, SimpleNamespace(monero_mode="remote"))["health"]
    assert health["level"] == "red"
    assert health["reasons"][0].startswith(REASON)


def test_monero_card_keeps_the_loop_verdict_without_a_migration(monkeypatch):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", "tari")
    health = build_monero({}, SimpleNamespace(monero_mode="remote"))["health"]
    assert health["level"] == "unknown"


def test_tari_card_reports_the_migration_before_the_poll_loop_sets_a_verdict(monkeypatch):
    monkeypatch.setenv("REMOTE_NODE_MIGRATION", "monero,tari")
    health = build_tari({})["health"]
    assert health["level"] == "red"
    assert health["reasons"][0].startswith(REASON)


def test_tari_card_keeps_the_loop_verdict_without_a_migration(monkeypatch):
    monkeypatch.delenv("REMOTE_NODE_MIGRATION", raising=False)
    assert build_tari({"tari_sync": {"health": {"level": "green"}}})["health"] == {"level": "green"}
