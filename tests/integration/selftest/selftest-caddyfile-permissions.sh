#!/usr/bin/env bash
set -euo pipefail
echo "== live Caddyfile permission probe failure controls =="
python3 "${BASH_SOURCE[0]%/*}/selftest_caddyfile_permissions.py"
