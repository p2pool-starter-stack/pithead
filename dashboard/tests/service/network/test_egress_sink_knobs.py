import pytest

from mining_dashboard.config import config
from mining_dashboard.service.network.egress import _shared_knobs


@pytest.mark.parametrize(
    ("urls", "enabled", "tor"),
    [
        (["http://192.168.1.5/hook"], True, False),
        (["http://nas.lan/hook"], True, True),
        (["http://192.168.1.5/hook", "https://example.com/hook"], True, True),
        ([], False, True),
    ],
)
def test_sinks_ride_tor_unless_every_url_is_a_private_literal(monkeypatch, urls, enabled, tor):
    monkeypatch.setattr(config, "NTFY_URL", "")
    monkeypatch.setattr(config, "NOTIFY_WEBHOOK_URLS", urls)
    knobs = _shared_knobs()
    assert knobs["notify_sinks_enabled"] is enabled
    assert knobs["notify_tor"] is tor
    assert knobs["notify_sinks_private"] is (not tor)
