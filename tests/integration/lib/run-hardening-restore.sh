# shellcheck shell=bash
# shellcheck disable=SC2034

_hardening_wait_control_idle() {
    rx 'command -v systemctl >/dev/null 2>&1 || exit 0
        sudo systemctl stop pithead-control.path >/dev/null 2>&1 || true
        for _ in $(seq 1 120); do
            case "$(systemctl show -p ActiveState --value pithead-control.service 2>/dev/null)" in
            activating | active | deactivating | reloading) sleep 5 ;;
            *) exit 0 ;;
            esac
        done
        exit 1'
}

_hardening_baseline_recovered() {
    local filter='.dashboard | {auth, control}' live
    live="$(rx "jq -cS $(quote_arg "$filter") config.json && test \"\$(stat -c %a Caddyfile)\" = 644")" || return 1
    [ "$live" = "$(jq -cS "$filter" <<<"$BASELINE_CONFIG")" ]
}

_hardening_restore_baseline() {
    HARDENING_BASELINE_LOST=1
    if ! _hardening_wait_control_idle; then
        it_fail "control runner idle before the baseline restore (#3418)" "pithead-control.service did not finish"
    elif ! printf '%s\n' "$BASELINE_CONFIG" | rx 'cd -P . && lock="$(bash -c "source ./pithead >/dev/null 2>&1 && mutation_lock_path")" &&
        flock -w 600 "$lock" tee config.json >/dev/null' --stdin; then
        it_fail "baseline config written under the mutation lock (#3418)" "lock busy or write failed"
    elif ! pithead apply -y >/dev/null 2>&1; then
        it_fail "baseline apply after the hardening phase (#3418)" "apply failed"
    elif ! _hardening_baseline_recovered; then
        it_fail "baseline login and Caddyfile recovered after the hardening phase (#3418)" "temporary settings remain"
    else
        HARDENING_BASELINE_LOST=0
    fi
    wait_status_ok 240 || it_fail "stack healthy after the baseline restore (#3418)" "status did not settle within 240 s"
    if _remove_control_units; then
        it_pass "control systemd units removed after the hardening phase (#477)"
    else
        it_warn "pithead-control units survived teardown — remove them by hand on the box (sudo unavailable?)"
    fi
}
