#!/usr/bin/env bash
# shellcheck disable=SC2034 # fixture globals are consumed by the sourced restore
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
INTEGRATION_RUN_SUITE=1
source "$HERE/../lib/run-rotate-onion.sh"
echo "== a failed onion restore names its step =="
named_failure() {
    FAIL_AT="$1"
    (
        ROTATE_ONION_RESTORE_ARMED=1 ROTATE_ONION_HS_DIR=/fixture/dashboard
        ROTATE_ONION_BACKUP_DIR=/fixture/preserve ROTATE_ONION_ENV_BACKUP=/fixture/env
        ROTATE_ONION_OLD_ADDRESS=old.onion ROTATE_ONION_OLD_KEY_FP=keys ROTATE_ONION_OLD_ENV_FP=envs
        rx() {
            case "$1" in
            *"sudo -n cat"*) printf 'old.onion\n' ;;
            *"docker compose up -d tor"*)
                local script="$1" work rc
                [ "$FAIL_AT" = env ] || script="${script//'if [ 1 = 1 ]'/'if false'}"
                work=$(mktemp -d) || exit 1
                (cd "$work" && FAIL_AT="$FAIL_AT" bash -c 'sudo() { return 1; }; docker() { [ "$FAIL_AT" != tor ]; }; eval "$1"' _ "$script")
                rc=$?
                rmdir "$work" || echo "leftover temporary file" >&2
                return "$rc"
                ;;
            "rm -f"*) [ "$FAIL_AT" != cleanup ] ;;
            esac
        }
        rotate_onion_key_fingerprint() { if [ "$FAIL_AT" = keys ]; then printf 'other\n'; else printf 'keys\n'; fi; }
        rotate_onion_env_fingerprint() { printf 'envs\n'; }
        pithead() { :; }
        wait_status_ok() { [ "$FAIL_AT" != status ]; }
        _onion_reachable_external() { [ "$FAIL_AT" != probe ] || return 2; }
        rotate_onion_restore
    ) 2>&1
}
for fail_row in 'status|status wait' 'probe|external onion probe (exit 2,' 'cleanup|snapshot removal' 'tor|remote stage: start tor' 'keys|hidden-service key fingerprint'; do
    assert_contains "a failed restore names its step: ${fail_row#*|} (#5072)" "$(named_failure "${fail_row%%|*}")" "${fail_row#*|}"
done
output=$(named_failure env)
assert_contains "a failed env restore names its stage (#5072)" "$output" "remote stage: restore env lines"
assert_eq "a failed env restore removes its temporary file (#5072)" "$(grep -c 'leftover temporary file' <<<"$output")" 0

[ "$IT_FAIL" -eq 0 ] || exit 1
