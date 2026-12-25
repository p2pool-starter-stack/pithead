import pytest

from mining_dashboard.config import config
from mining_dashboard.service.network.egress import _shared_knobs


@pytest.mark.parametrize(
    ("urls", "enabled", "private"),
    [
        (["http://192.168.1.5/hook"], True, True),
        (["http://nas.lan/hook"], True, False),
        (["http://192.168.1.5/hook", "https://example.com/hook"], True, False),
        ([], False, False),
    ],
)
def test_sinks_ride_tor_unless_every_url_is_a_private_literal(monkeypatch, urls, enabled, private):
    monkeypatch.setattr(config, "NTFY_URL", "")
    monkeypatch.setattr(config, "NOTIFY_WEBHOOK_URLS", urls)
    knobs = _shared_knobs()
    assert knobs["notify_sinks_enabled"] is enabled
    assert "notify_tor" not in knobs
    assert knobs["notify_sinks_private"] is private
