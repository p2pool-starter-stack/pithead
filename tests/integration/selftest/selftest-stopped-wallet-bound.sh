#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
echo "== unit: stopped-wallets serial timeout budget pin =="
python3 - "$ROOT" <<'PY'
import re
import sys

root = sys.argv[1]

def read(path):
    with open(f"{root}/{path}", encoding="utf-8") as handle:
        return handle.read()

def first_timeout(path):
    return int(re.search(r"timeout=(\d+)", read(path)).group(1))

monero_timeout = first_timeout("dashboard/mining_dashboard/client/monero/monero_wallet_client.py")
tari_timeout = first_timeout("dashboard/mining_dashboard/client/tari/tari_wallet_client.py")
scenario = read("tests/integration/mini-stack/run-payout-scenario.sh")
budget = float(re.search(r"serial_wallet_timeouts = (\d+(?:\.\d+)?)", scenario).group(1))
bound = re.search(r"down_bound = (.+)", scenario).group(1)
assert monero_timeout + tari_timeout == budget, (monero_timeout, tari_timeout, budget)
assert "debounce + 2 * serial_wallet_timeouts" in bound, bound
assert 'if wallet["reachable"] is False and not wallet["down"]:' in scenario, "stayed-up check must skip a chain already down"
print(f"PASS: stopped-wallets serial timeout budget {budget:g}s matches wallet client deadlines "
      f"{monero_timeout}s + {tari_timeout}s and the bound derives from debounce + 2 * serial_wallet_timeouts")
PY
