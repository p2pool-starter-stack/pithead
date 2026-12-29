#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../../.."
echo "== hardening onion provisioning and restoration =="
python3 "$HERE/hardening_onion.py" --selftest
python3 "$HERE/test_hardening_onion_state.py"
python3 "$HERE/test_hardening_onion_scope.py"
python3 "$HERE/test_hardening_onion_exit_hook.py"
