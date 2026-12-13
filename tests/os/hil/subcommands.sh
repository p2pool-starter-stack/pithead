#!/usr/bin/env bash

hil_run_update_cut() {
    local pct="$1" slot_before slot_after deadline raw written total base pc="" boot_before
    slot_before=$(hil_probe_once "$HIL_SLOT_CMD") && [ -n "$slot_before" ] || {
        hil_fail "cut@$pct: cannot read the booted slot before the update"
        return
    }
    boot_before=$(hil_boot_id "$(($(date +%s) + HIL_PROBE_TIMEOUT))") || {
        hil_fail "cut@$pct: cannot read the boot id before the update"
        return
    }
    raw=$(hil_progress_raw "$(($(date +%s) + HIL_PROBE_TIMEOUT))") || {
        hil_fail "cut@$pct: cannot read the slot write counter before the update"
        return
    }
    base="${raw%% *}"
    trap 'hil_stop_update; exit 130' INT TERM
    hil_start_update
    deadline=$(($(date +%s) + HIL_WRITE_TIMEOUT))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if raw=$(hil_progress_raw "$deadline"); then
            written="${raw%% *}"
            total="${raw##* }"
            [ "$written" -ge "$base" ] || {
                hil_stop_update
                trap - INT TERM
                hil_fail "cut@$pct: the slot write counter went backwards; no cut made"
                return
            }
            pc=$(((written - base) * 100 / total))
            [ "$pc" -ge "$pct" ] && break
            pc=""
        fi
        sleep "$HIL_POLL_SLEEP"
    done
    if [ -z "$pc" ]; then
        hil_stop_update
        trap - INT TERM
        hil_fail "cut@$pct: the slot write never reached $pct percent; no cut made; check the slot state before another run"
        return
    fi
    if ! kill -0 "$HIL_UPDATE_PID" 2>/dev/null || ! hil_probe_once "$HIL_WRITING_CMD" >/dev/null; then
        hil_stop_update
        trap - INT TERM
        hil_fail "cut@$pct: the install is no longer writing (observed ${pc}%); no mid-write cut was made"
        return
    fi
    raw=$(hil_progress_raw "$(($(date +%s) + HIL_PROBE_TIMEOUT))") || raw=""
    if [ -z "$raw" ] || [ "${raw%% *}" -lt "$base" ]; then
        hil_stop_update
        trap - INT TERM
        hil_fail "cut@$pct: cannot re-read the slot write counter before the cut; no cut made"
        return
    fi
    pc=$(((${raw%% *} - base) * 100 / ${raw##* }))
    if [ "$pc" -ge 100 ]; then
        hil_stop_update
        trap - INT TERM
        hil_fail "cut@$pct: the slot write had completed (observed ${pc}%); no mid-write cut was made"
        return
    fi
    if [ "$pc" -gt $((pct + HIL_CUT_SLACK)) ]; then
        hil_stop_update
        trap - INT TERM
        hil_fail "cut@$pct: missed the cut point (observed ${pc}%, slack ${HIL_CUT_SLACK}); no cut made"
        return
    fi
    hil_cut_and_restore || {
        hil_fail "cut@$pct: the outlet did not switch off"
        return
    }
    hil_wait_new_boot "$boot_before" || {
        hil_no_new_boot "cut@$pct"
        return
    }
    hil_wait_back || {
        hil_fail "cut@$pct: dashboard did not answer within ${HIL_BOOT_TIMEOUT}s of restore"
        return
    }
    slot_after=$(hil_probe_once "$HIL_SLOT_CMD") || slot_after=""
    [ -n "$slot_after" ] && [ "$slot_after" = "$slot_before" ] || {
        hil_fail "cut@$pct: booted slot changed from '$slot_before' to '${slot_after:-unreadable}'"
        return
    }
    hil_pass "cut@$pct (observed ${pc}%): rebooted, old slot '$slot_after' booted and the dashboard answers"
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
    h=$(hil_probe_once "$HIL_HEIGHT_CMD") || return 1
    h=$(printf '%s' "$h" | tr -d '\r\n')
    [[ "$h" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "$h"
}

hil_wait_mining() {
    local deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT)) hs
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if hs=$(hil_probe "$deadline" "$HIL_MINING_CMD"); then
            hs=$(printf '%s' "$hs" | tr -d '\r\n')
            hil_positive "$hs" && return 0
        fi
        sleep "$HIL_POLL_SLEEP"
    done
    return 1
}

hil_cmd_mining_cut() {
    local before="" after="" boot_before
    hil_wait_mining || {
        hil_fail "mining-cut: the target was not hashing before the cut"
        return
    }
    if [ "$HIL_ROLE" = appliance ]; then
        before=$(hil_height) || {
            hil_fail "mining-cut: cannot read the height before the cut"
            return
        }
    fi
    boot_before=$(hil_boot_id "$(($(date +%s) + HIL_PROBE_TIMEOUT))") || {
        hil_fail "mining-cut: cannot read the boot id before the cut"
        return
    }
    hil_cut_and_restore || {
        hil_fail "mining-cut: the outlet did not switch off"
        return
    }
    hil_wait_new_boot "$boot_before" || {
        hil_no_new_boot "mining-cut"
        return
    }
    hil_wait_mining || {
        hil_fail "mining-cut: not hashing again within ${HIL_BOOT_TIMEOUT}s of restore"
        return
    }
    if [ "$HIL_ROLE" = appliance ]; then
        after=$(hil_height) || {
            hil_fail "mining-cut: cannot read the height after recovery"
            return
        }
        [ "$after" -ge "$before" ] || {
            hil_fail "mining-cut: height regressed from $before to $after"
            return
        }
    fi
    hil_pass "mining-cut: rebooted and hashing again unaided${before:+, height $before -> $after}"
}

hil_baseline_for() {
    awk -v m="$1" -v d="$HIL_TOLERANCE_PCT" '$0 !~ /^[[:space:]]*#/ && $1 == m {print $2, ($3 == "" ? d : $3); exit}' "$HIL_BASELINE_FILE"
}

hil_cmd_rig_check() {
    local json hp bad base tol rate lo hi
    json=$(hil_probe_once "$HIL_DOCTOR_CMD") || true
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
    if hil_probe_once "$HIL_MSR_CMD" >/dev/null; then
        hil_pass "rig-check: the MSR probe succeeded"
    else
        hil_fail "rig-check: the MSR probe failed"
    fi
    [ -r "$HIL_BASELINE_FILE" ] || {
        hil_fail "rig-check: HIL_BASELINE_FILE is not readable"
        return
    }
    read -r base tol <<<"$(hil_baseline_for "$HIL_RIG_MODEL")"
    hil_is_number "${tol:-}" && awk -v t="$tol" 'BEGIN{exit !(t + 0 < 100)}' || {
        hil_fail "rig-check: invalid tolerance '${tol:-}' for model '$HIL_RIG_MODEL'"
        return
    }
    hil_positive "${base:-}" || {
        hil_fail "rig-check: no positive baseline recorded for model '$HIL_RIG_MODEL'"
        return
    }
    rate=$(hil_probe_once "$HIL_HASHRATE_CMD") || {
        hil_fail "rig-check: the hashrate command failed"
        return
    }
    rate=$(printf '%s' "$rate" | tr -d '\r\n')
    hil_is_number "$rate" || {
        hil_fail "rig-check: the hashrate command printed no number"
        return
    }
    lo=$(awk -v b="$base" -v t="$tol" 'BEGIN{print b*(100-t)/100}')
    hi=$(awk -v b="$base" -v t="$tol" 'BEGIN{print b*(100+t)/100}')
    if awk -v r="$rate" -v l="$lo" -v h="$hi" 'BEGIN{exit !(r>=l && r<=h)}'; then
        hil_pass "rig-check: hashrate $rate within ${tol}% of baseline $base"
    else
        hil_fail "rig-check: hashrate $rate outside [$lo, $hi] (baseline $base)"
    fi
}
