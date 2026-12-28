import asyncio
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

from mining_dashboard import wizard_node_probe

_OS_TESTS = Path(__file__).resolve().parents[3] / "tests" / "os"


@pytest.mark.parametrize("host", ["172.28.0.26", "::ffff:172.28.0.26", "172.28.0.1"])
def test_the_stacks_own_network_is_refused_as_an_address(host):
    assert wizard_node_probe._resolved_address(host)[0] == "address"


@pytest.mark.parametrize(
    ("cfg", "refused", "allowed"),
    [
        ({}, "172.28.0.200", "172.28.1.5"),
        ({"network": {"subnet": "10.77.0.0/24"}}, "10.77.0.5", "172.28.0.26"),
        ({"network": {"subnet": "10.77.0.0/16"}}, "172.28.0.26", "10.77.0.5"),
    ],
)
def test_the_stack_network_is_the_configured_subnet_like_the_cli(cfg, refused, allowed):
    assert wizard_node_probe._resolved_address(refused, cfg)[0] == "address"
    assert wizard_node_probe._resolved_address(allowed, cfg) == allowed


@pytest.mark.parametrize("cfg", [None, {}, {"network": {"tor_egress_firewall": True}}])
@pytest.mark.parametrize("host", ["fd12:3456::1", "::ffff:10.1.2.3"])
def test_an_ipv6_node_is_refused_while_the_egress_firewall_is_on(host, cfg):
    reason, detail = wizard_node_probe._resolved_address(host, cfg)
    assert reason == "address"
    assert "private IPv4 address" in detail
    assert wizard_node_probe._resolved_address("10.1.2.3", cfg) == "10.1.2.3"


@pytest.mark.parametrize("host", ["fc00::1", "fd12:3456::1", "::ffff:10.1.2.3"])
def test_a_private_ipv6_node_is_accepted_while_the_egress_firewall_is_off(host):
    cfg = {"network": {"tor_egress_firewall": False}}
    assert wizard_node_probe._resolved_address(host, cfg) == host


@pytest.mark.skipif(not _OS_TESTS.is_dir(), reason="needs the repo checkout's tests/os")
async def test_the_kvm_preflight_rows_expect_what_the_probe_answers():
    phase = (_OS_TESTS / "phases" / "provision-initial.sh").read_text(encoding="utf-8")
    call = r'provision_node_preflight "\$ip" "\$jar" (\S+) (\S+) \\\n\s+"([^"]+)"'
    rows = {host: (reason, text) for host, reason, text in re.findall(call, phase)}
    assert set(rows) == {'"$ip"', "127.0.0.1"}

    closed = await asyncio.start_server(lambda _r, w: w.close(), "127.0.0.1", 0)
    port = closed.sockets[0].getsockname()[1]
    closed.close()
    await closed.wait_closed()
    _, *unanswered = await wizard_node_probe._tari_grpc("127.0.0.1", port)
    for (reason, detail), row in (
        (unanswered, '"$ip"'),
        (wizard_node_probe._resolved_address("127.0.0.1"), "127.0.0.1"),
    ):
        assert reason == rows[row][0]
        assert rows[row][1] in detail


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
