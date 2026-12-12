#!/usr/bin/env bash
set -uo pipefail
# shellcheck source=tests/os/hil/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
hil_main "$@"
