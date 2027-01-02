# shellcheck shell=bash
# shellcheck source=/dev/null
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
appliance_engine_contract_leg() {
    local stage baseline payload out rc=0
    stage=$(mktemp -d) || {
        bad "engine contract could not allocate staging"
        return 1
    }
    if baseline=$(git -C "$SCRIPT_DIR/../.." rev-parse '723b1d7200543c09ac8ad1201b213a4625ba66ec^{commit}') &&
        git -C "$SCRIPT_DIR/../.." archive "$baseline" lib/pithead | tar -x -C "$stage" &&
        python3 "$SCRIPT_DIR/engine-contract.py" extract "$stage/lib/pithead" >"$stage/rc3.json" &&
        python3 "$SCRIPT_DIR/engine-contract.py" extract "$SCRIPT_DIR/../../lib/pithead" >"$stage/current.json" &&
        cp "$SCRIPT_DIR/engine-contract.py" "$SCRIPT_DIR/engine-contract-guest.sh" "$stage/" &&
        rm -rf "${stage:?}/lib" &&
        payload=$(tar -czf - -C "$stage" . | base64 | tr -d '\n'); then
        :
    else
        bad "engine contract could not stage required source forms"
        rm -rf "$stage"
        return 1
    fi
    out="$stage/result"
    SSH_TIMEOUT=600 _ssh "exec 2>&1; set -e; export TMPDIR=\${TMPDIR:-/data/tmp}; mkdir -p \"\$TMPDIR\"; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT; printf %s '$payload' | base64 -d | tar -xzf - -C \"\$d\"; bash \"\$d/engine-contract-guest.sh\"" >"$out" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] && grep -Fq 'appliance engine contract: PASS' "$out"; then
        ok "CLI engine forms pass on running and stopped appliance containers; the RC3 census is refused (#3403)"
    else
        [ "$rc" -ne 0 ] || rc=1
        bad "appliance engine contract failed (#3403, exit $rc)"
        cat "$out" "${SSH_ERR:-/dev/null}" 2>/dev/null | os_redact_addr | os_redact_net | tail -n 20
    fi
    rm -rf "$stage"
    return "$rc"
}

_stack_container_restart_leg() {
    local payload out rc=0
    local harness="${BASH_SOURCE[0]%/*}/../integration"
    payload=$({
        cat "$harness/lib/readiness-churn.sh" && sed -n '/^_pred_status_ok() /p' "$harness/lib.sh" &&
            cat "$SCRIPT_DIR/container-restart-leg.sh"
    } | base64 | tr -d '\n')
    out=$(mktemp)
    SSH_TIMEOUT=480 _ssh "printf %s '$payload' | base64 -d | bash 2>&1" >"$out" || rc=$?
    if [ "$rc" -eq 0 ] && grep -Fq 'restart detection leg: PASS' "$out"; then
        ok "status and doctor detect an observed Caddy crash loop and recover after restoration (#3391)"
    else
        [ "$rc" -ne 0 ] || rc=1
        bad "status and doctor did not prove Caddy crash-loop detection and recovery (#3391, exit $rc)"
        os_redact_addr <"$out" | sed 's/\x1b\[[0-9;]*m//g' | os_redact_net | tail -n 20
    fi
    rm -f "$out"
    return "$rc"
}
