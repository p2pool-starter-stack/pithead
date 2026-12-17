#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
case "${ORACLE_IMPL:-bash}" in
bash) export PITHEAD_IMPL=bash ;;
*) export PITHEAD_IMPL="$ORACLE_IMPL" ;;
esac
if [ "${1:-}" = compose ]; then export PITHEAD_ENV_FILE="${ORACLE_FILE:-${ORACLE_SCRATCH:?}/missing.env}"; fi
# shellcheck source=/dev/null
source "$ROOT/pithead" >/dev/null 2>&1 || exit 9

env_pairs() {
    local key value
    while IFS= read -r -d '' key && IFS= read -r -d '' value; do
        printf '%s=%s\n' "$key" "$(dotenv_render_value "$value")"
    done
}

compose_identity() {
    local out rc err="${ORACLE_SCRATCH:?}/compose.err"
    if [ "${ORACLE_OVERRIDE+x}" = x ]; then export COMPOSE_PROJECT_NAME="$ORACLE_OVERRIDE"; else unset COMPOSE_PROJECT_NAME; fi
    rc=0
    out=$(compose_project_name 2>"$err") || rc=$?
    printf '%s\0%s\0%s\0' "$out" "$rc" "$(cat "$err")"
}

case "${1:-}" in
env) env_pairs ;;
compose) compose_identity ;;
*)
    echo "usage: env_oracle.sh env|compose" >&2
    exit 2
    ;;
esac
