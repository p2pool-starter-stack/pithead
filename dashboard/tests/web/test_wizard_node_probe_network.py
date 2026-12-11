import pytest

from mining_dashboard import wizard_node_probe


@pytest.mark.parametrize("host", ["172.28.0.26", "::ffff:172.28.0.26", "172.28.0.1"])
def test_the_stacks_own_network_is_refused_as_an_address(host):
    assert wizard_node_probe._resolved_address(host)[0] == "address"
