from types import SimpleNamespace

import pytest

from mining_dashboard.config import config
from mining_dashboard.web import auth


@pytest.fixture(autouse=True)
def mining_net(monkeypatch):
    monkeypatch.setattr(config, "MINING_NET_CIDR", "172.28.0.0/24")


@pytest.mark.parametrize(
    ("forwarded", "remote", "expected"),
    [
        ("172.28.0.25", "127.0.0.1", True),
        ("::ffff:172.28.0.25", "127.0.0.1", True),
        ("172.28.1.1", "127.0.0.1", False),
        ("192.168.1.20", "127.0.0.1", False),
        ("not-an-address", "127.0.0.1", False),
        (None, "172.28.0.9", True),
        (None, "192.168.1.20", False),
        (None, None, False),
    ],
)
def test_classifies_the_client_address(forwarded, remote, expected):
    headers = {} if forwarded is None else {"X-Forwarded-For": forwarded}
    request = SimpleNamespace(headers=headers, remote=remote)
    assert auth.from_stack_network(request) is expected
