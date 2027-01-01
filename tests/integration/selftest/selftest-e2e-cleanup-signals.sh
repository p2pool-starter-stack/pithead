#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "== a TERM during EXIT restoration cannot cut the wallet proof short (#3067) =="
exec python3 "$HERE/test-e2e-cleanup-signals.py"
