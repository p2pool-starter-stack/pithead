import os
import subprocess
import sys

import pytest

from mining_dashboard import wizard_node_probe


@pytest.mark.parametrize("host", ["172.28.0.26", "::ffff:172.28.0.26", "172.28.0.1"])
def test_the_stacks_own_network_is_refused_as_an_address(host):
    assert wizard_node_probe._resolved_address(host)[0] == "address"


def test_the_stack_network_comes_from_the_environment(monkeypatch):
    monkeypatch.setenv("MINING_NET_CIDR", "10.77.0.0/16")
    assert wizard_node_probe._resolved_address("10.77.0.5")[0] == "address"
    assert wizard_node_probe._resolved_address("172.28.0.26") == "172.28.0.26"


def test_the_wizard_imports_without_the_dashboard_tor_settings():
    env = {k: v for k, v in os.environ.items() if k != "TOR_SOCKS_PROXY"}
    result = subprocess.run(
        [sys.executable, "-c", "import mining_dashboard.wizard.server"],
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert result.returncode == 0, result.stderr
