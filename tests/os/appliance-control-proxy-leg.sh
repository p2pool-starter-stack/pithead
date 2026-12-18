#!/usr/bin/env bash
phase_provision_control_proxy_proof() {
    local payload out rc=0 line
    payload=$({
        printf 'CONTROL_PROXY_UNIT_AWK_B64=%s\n' "$(base64 <"$SCRIPT_DIR/control-proxy-unit.awk" | tr -d '\n')"
        cat "$SCRIPT_DIR/appliance-control-proxy-proof.sh"
    } | base64 | tr -d '\n')
    out=$(mktemp)
    SSH_TIMEOUT=1200 _ssh "printf %s '$payload' | base64 -d | bash" >"$out" 2>&1 || rc=$?
    while IFS= read -r line; do
        case "$line" in PASS:*) ok "${line#PASS: } (#4770)" ;; esac
    done <"$out"
    if [ "$rc" -ne 0 ] || ! grep -qxF 'PASS: control-proxy allow-set proof complete' "$out"; then
        bad "control-proxy allow-set proof did not complete (exit $rc, #4770)"
        bash "$SCRIPT_DIR/../../scripts/sanitize-test-log.sh" --lines 40 "$out"
    fi
    rm -f "$out"
}
