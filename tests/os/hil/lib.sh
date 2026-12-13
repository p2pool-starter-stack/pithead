#!/usr/bin/env bash

hil_die() {
    printf 'hil: %s\n' "$*" >&2
    exit 2
}
hil_log() { printf 'hil: %s\n' "$*"; }
hil_fail() {
    printf 'FAIL: %s\n' "$*" >&2
    HIL_FAILED=1
}
hil_pass() { printf 'PASS: %s\n' "$*"; }
HIL_FAILED=0

HIL_POLL_SLEEP="${HIL_POLL_SLEEP:-2}"
HIL_BOOT_TIMEOUT="${HIL_BOOT_TIMEOUT:-600}"
HIL_CUT_SECONDS="${HIL_CUT_SECONDS:-10}"
HIL_WRITE_TIMEOUT="${HIL_WRITE_TIMEOUT:-1800}"
HIL_CUT_PERCENTS="${HIL_CUT_PERCENTS:-60 85 99}"
HIL_TOLERANCE_PCT="${HIL_TOLERANCE_PCT:-10}"
HIL_SSH_OPTS="${HIL_SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes}"

hil_ssh() {
    # shellcheck disable=SC2086
    # shellcheck disable=SC2029
    ssh $HIL_SSH_OPTS ${HIL_SSH_EXTRA:-} -- "$HIL_TARGET" "$@"
}

hil_outlet_key() {
    case "${HIL_OUTLET_BACKEND:-}" in
    shelly) printf '%s/%s\n' "${HIL_OUTLET_HOST:-}" "${HIL_OUTLET_CHANNEL:-0}" ;;
    cmd) printf 'cmd:%s\n' "$(printf '%s\n%s\n' "${HIL_OUTLET_OFF_CMD:-}" "${HIL_OUTLET_ON_CMD:-}" | sha256sum | cut -c1-16)" ;;
    fake) printf 'fake\n' ;;
    *) if declare -F "outlet_${HIL_OUTLET_BACKEND:-}_key" >/dev/null; then "outlet_${HIL_OUTLET_BACKEND}_key"; fi ;;
    esac
}

hil_check_ssh_route() {
    local host resolved g
    case "$HIL_TARGET" in -* | '') hil_die "invalid HIL_TARGET" ;; esac
    case " $HIL_SSH_OPTS" in
    *[Pp]roxy* | *[Hh]ost[Nn]ame* | *' -J'*) hil_die "HIL_SSH_OPTS may not redirect the connection" ;;
    esac
    host=$(printf '%s' "${HIL_TARGET##*@}" | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2086
    g=$(ssh -G $HIL_SSH_OPTS -- "$HIL_TARGET" 2>/dev/null) || hil_die "ssh -G failed for the target"
    resolved=$(awk '$1 == "hostname" {print $2; exit}' <<<"$g")
    [ "$resolved" = "$host" ] || hil_die "ssh resolves the target to '${resolved:-nothing}', not '$host'; refusing"
    awk 'tolower($1) ~ /^proxy(jump|command)$/ && tolower($2) != "none" {f = 1} END {exit !f}' <<<"$g" &&
        hil_die "ssh config routes the target through a proxy; refusing"
    return 0
}

hil_check_target() {
    local allowlist="${HIL_ALLOWLIST_ENV:-}" key
    [ -n "${HIL_TARGET:-}" ] || hil_die "HIL_TARGET is not set"
    [ "${HIL_ACK_ENV:-}" = yes ] || hil_die "set HIL_ACK_TEST_HARDWARE=yes in the environment: this run cuts power"
    [ -n "$allowlist" ] && [ -r "$allowlist" ] || hil_die "set HIL_ALLOWLIST in the environment to a readable allowlist file"
    [ -n "${HIL_OUTLET_BACKEND:-}" ] || hil_die "HIL_OUTLET_BACKEND is not set"
    key=$(hil_outlet_key)
    [ -n "$key" ] || hil_die "outlet backend '$HIL_OUTLET_BACKEND' defines no outlet key"
    grep -v '^[[:space:]]*#' "$allowlist" | awk -v t="$HIL_TARGET" -v k="$key" '$1 == t && $2 == k {f = 1} END {exit !f}' ||
        hil_die "target and outlet '$key' are not an allowlist pair; refusing"
    case "$HIL_CUT_PERCENTS" in '' | *[!0-9\ ]*) hil_die "HIL_CUT_PERCENTS must be a list of integers" ;; esac
    [ -n "${HIL_CUT_PERCENTS// /}" ] || hil_die "HIL_CUT_PERCENTS is empty"
    hil_check_ssh_route
}

hil_restore_outlet() {
    hil_stop_update
    trap - EXIT INT TERM
    for _ in 1 2 3; do
        outlet_on 2>/dev/null && return 0
        sleep "$HIL_POLL_SLEEP"
    done
    printf 'hil: OUTLET STILL OFF: switch it on by hand before anything else\n' >&2
    exit 2
}

outlet_off() { "outlet_${HIL_OUTLET_BACKEND}_off"; }
outlet_on() { "outlet_${HIL_OUTLET_BACKEND}_on"; }

outlet_shelly_off() { curl -fsS --max-time 10 "http://${HIL_OUTLET_HOST}/relay/${HIL_OUTLET_CHANNEL:-0}?turn=off" >/dev/null; }
outlet_shelly_on() { curl -fsS --max-time 10 "http://${HIL_OUTLET_HOST}/relay/${HIL_OUTLET_CHANNEL:-0}?turn=on" >/dev/null; }

outlet_cmd_off() { bash -c "$HIL_OUTLET_OFF_CMD"; }
outlet_cmd_on() { bash -c "$HIL_OUTLET_ON_CMD"; }

hil_wait_back() {
    local deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT)) code
    while [ "$(date +%s)" -lt "$deadline" ]; do
        code=$(curl -ksS -o /dev/null -w '%{http_code}' --max-time 10 "$HIL_DASHBOARD_URL" 2>/dev/null || true)
        [ "$code" = 200 ] && return 0
        sleep "$HIL_POLL_SLEEP"
    done
    return 1
}

hil_wait_ssh() {
    local deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        hil_ssh true 2>/dev/null && return 0
        sleep "$HIL_POLL_SLEEP"
    done
    return 1
}

hil_progress_pct() {
    local out written total
    out=$(hil_ssh "$HIL_PROGRESS_CMD" 2>/dev/null) || return 1
    read -r written total <<<"$out"
    case "$written$total" in '' | *[!0-9]*) return 1 ;; esac
    [ "$total" -gt 0 ] || return 1
    echo $((written * 100 / total))
}

hil_cut_and_restore() {
    local rc=0
    trap hil_restore_outlet EXIT
    trap 'hil_stop_update; hil_restore_outlet; exit 130' INT TERM
    outlet_off || rc=1
    sleep "$HIL_CUT_SECONDS"
    hil_restore_outlet
    return "$rc"
}

hil_start_update() {
    # shellcheck disable=SC2086,SC2029
    (exec ssh $HIL_SSH_OPTS -tt -- "$HIL_TARGET" "$HIL_UPDATE_CMD") >/dev/null 2>&1 &
    HIL_UPDATE_PID=$!
}

hil_stop_update() {
    if [ -n "${HIL_UPDATE_PID:-}" ]; then
        kill "$HIL_UPDATE_PID" 2>/dev/null
        wait "$HIL_UPDATE_PID" 2>/dev/null
    fi
    HIL_UPDATE_PID=""
    trap - INT TERM
}

hil_run_update_cut() {
    local pct="$1" slot_before slot_after pc deadline got=0
    slot_before=$(hil_ssh "$HIL_SLOT_CMD" 2>/dev/null) && [ -n "$slot_before" ] || {
        hil_fail "cut@$pct: cannot read the booted slot before the update"
        return
    }
    hil_start_update
    trap 'hil_stop_update; exit 130' INT TERM
    deadline=$(($(date +%s) + HIL_WRITE_TIMEOUT))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        pc=$(hil_progress_pct) && [ "$pc" -ge "$pct" ] && {
            got=1
            break
        }
        sleep "$HIL_POLL_SLEEP"
    done
    if [ "$got" != 1 ]; then
        hil_stop_update
        hil_fail "cut@$pct: the slot write never reached $pct percent; no cut made; check the slot state before another run"
        return
    fi
    kill -0 "$HIL_UPDATE_PID" 2>/dev/null || {
        hil_stop_update
        hil_fail "cut@$pct: the update finished before the cut point; no mid-write cut was made"
        return
    }
    hil_cut_and_restore || {
        hil_stop_update
        hil_fail "cut@$pct: the outlet did not switch off and on"
        return
    }
    hil_stop_update
    hil_wait_ssh || {
        hil_fail "cut@$pct: no SSH after power restore within ${HIL_BOOT_TIMEOUT}s (brick or no power-on-by-itself)"
        return
    }
    hil_wait_back || {
        hil_fail "cut@$pct: dashboard did not serve within ${HIL_BOOT_TIMEOUT}s of restore"
        return
    }
    slot_after=$(hil_ssh "$HIL_SLOT_CMD" 2>/dev/null) || slot_after=""
    [ -n "$slot_after" ] && [ "$slot_after" = "$slot_before" ] || {
        hil_fail "cut@$pct: booted slot changed from '$slot_before' to '${slot_after:-unreadable}'"
        return
    }
    hil_pass "cut@$pct: old slot '$slot_after' booted and the dashboard serves"
}

hil_cmd_update_cuts() {
    local pct
    for pct in $HIL_CUT_PERCENTS; do
        hil_run_update_cut "$pct"
        [ "$HIL_FAILED" = 0 ] || break
    done
}

hil_height() {
    local h
    h=$(hil_ssh "$HIL_HEIGHT_CMD" 2>/dev/null) || return 1
    case "$h" in '' | *[!0-9]*) return 1 ;; esac
    echo "$h"
}

hil_wait_mining() {
    local deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        hil_ssh "$HIL_MINING_CMD" >/dev/null 2>&1 && return 0
        sleep "$HIL_POLL_SLEEP"
    done
    return 1
}

hil_cmd_mining_cut() {
    local before="" after=""
    hil_wait_mining || {
        hil_fail "mining-cut: the target was not mining before the cut"
        return
    }
    if [ -n "${HIL_HEIGHT_CMD:-}" ]; then
        before=$(hil_height) || {
            hil_fail "mining-cut: cannot read the height before the cut"
            return
        }
    fi
    hil_cut_and_restore || {
        hil_fail "mining-cut: the outlet did not switch off and on"
        return
    }
    hil_wait_ssh || {
        hil_fail "mining-cut: no SSH after power restore within ${HIL_BOOT_TIMEOUT}s"
        return
    }
    hil_wait_mining || {
        hil_fail "mining-cut: not mining again within ${HIL_BOOT_TIMEOUT}s of restore"
        return
    }
    if [ -n "$before" ]; then
        after=$(hil_height) || {
            hil_fail "mining-cut: cannot read the height after recovery"
            return
        }
        [ "$after" -ge "$before" ] || {
            hil_fail "mining-cut: height regressed from $before to $after"
            return
        }
    fi
    hil_pass "mining-cut: mining again unaided${before:+, height $before -> $after}"
}

hil_baseline_for() {
    awk -v m="$1" -v d="$HIL_TOLERANCE_PCT" '$0 !~ /^[[:space:]]*#/ && $1 == m {print $2, ($3 == "" ? d : $3); exit}' "$HIL_BASELINE_FILE"
}

hil_cmd_rig_check() {
    local json hp bad base rate lo hi
    json=$(hil_ssh "$HIL_DOCTOR_CMD" 2>/dev/null) || true
    printf '%s' "$json" | jq -e '.checks' >/dev/null 2>&1 || {
        hil_fail "rig-check: doctor --json produced no checks"
        return
    }
    hp=$(printf '%s' "$json" | jq -r '[.checks[] | select(.status == "ok" and (.message | test("HugePages reserved")))] | length')
    if [ "$hp" -ge 1 ]; then
        hil_pass "rig-check: doctor reports HugePages reserved"
    else
        hil_fail "rig-check: doctor does not report HugePages reserved"
    fi
    bad=$(printf '%s' "$json" | jq -r '.summary.fail')
    [ "$bad" = 0 ] || hil_fail "rig-check: doctor reports $bad failing check(s)"
    if hil_ssh "$HIL_MSR_CMD" >/dev/null 2>&1; then
        hil_pass "rig-check: the MSR probe succeeded"
    else
        hil_fail "rig-check: the MSR probe failed"
    fi
    [ -r "${HIL_BASELINE_FILE:-}" ] || {
        hil_fail "rig-check: HIL_BASELINE_FILE is not readable"
        return
    }
    read -r base tol <<<"$(hil_baseline_for "${HIL_RIG_MODEL:-}")"
    awk -v t="${tol:-}" 'BEGIN{exit !(t ~ /^[0-9]+(\.[0-9]+)?$/ && t + 0 < 100)}' || {
        hil_fail "rig-check: invalid tolerance '${tol:-}' for model '${HIL_RIG_MODEL:-}'"
        return
    }
    awk -v b="$base" 'BEGIN{exit !(b ~ /^[0-9]+(\.[0-9]+)?$/ && b + 0 > 0)}' || {
        hil_fail "rig-check: no positive baseline recorded for model '${HIL_RIG_MODEL:-}'"
        return
    }
    rate=$(hil_ssh "$HIL_HASHRATE_CMD" 2>/dev/null)
    case "$rate" in '' | *[!0-9.]*)
        hil_fail "rig-check: cannot read the hashrate"
        return
        ;;
    esac
    lo=$(awk -v b="$base" -v t="$tol" 'BEGIN{print b*(100-t)/100}')
    hi=$(awk -v b="$base" -v t="$tol" 'BEGIN{print b*(100+t)/100}')
    if awk -v r="$rate" -v l="$lo" -v h="$hi" 'BEGIN{exit !(r>=l && r<=h)}'; then
        hil_pass "rig-check: hashrate $rate within ${tol}% of baseline $base"
    else
        hil_fail "rig-check: hashrate $rate outside [$lo, $hi] (baseline $base)"
    fi
}

hil_required_vars() {
    case "$1" in
    update-cuts) echo HIL_DASHBOARD_URL HIL_SLOT_CMD HIL_UPDATE_CMD HIL_PROGRESS_CMD ;;
    mining-cut) echo HIL_MINING_CMD ;;
    rig-check) echo HIL_DOCTOR_CMD HIL_MSR_CMD HIL_HASHRATE_CMD HIL_BASELINE_FILE HIL_RIG_MODEL ;;
    esac
}

hil_main() {
    local cmd="${1:-}" conf="${2:-}"
    case "$cmd" in update-cuts | mining-cut | rig-check) ;; *) hil_die "usage: power-loss.sh update-cuts|mining-cut|rig-check CONFIG" ;; esac
    [ -r "$conf" ] || hil_die "config file not readable: $conf"
    HIL_ALLOWLIST_ENV="${HIL_ALLOWLIST:-}"
    HIL_ACK_ENV="${HIL_ACK_TEST_HARDWARE:-}"
    readonly HIL_ALLOWLIST_ENV HIL_ACK_ENV
    # shellcheck disable=SC1090
    . "$conf"
    HIL_SSH_EXTRA=""
    hil_check_target
    local v
    for v in $(hil_required_vars "$cmd"); do
        [ -n "${!v:-}" ] || hil_die "$v is not set in the config"
    done
    "hil_cmd_${cmd//-/_}"
    if [ "$HIL_FAILED" != 0 ]; then
        printf 'RESULT: FAIL (%s)\n' "$cmd"
        return 1
    fi
    printf 'RESULT: PASS (%s)\n' "$cmd"
}
