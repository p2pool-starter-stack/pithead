#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/rigforge-upgrade.sh
source "$HERE/../lib/rigforge-upgrade.sh"
# shellcheck source=tests/integration/lib/rigforge-restart.sh
source "${MUT_LEG:-$HERE/../lib/rigforge-restart.sh}"

sleep() { :; }
IT_UPGRADE_SETTLE_TIMEOUT=2
IT_RESTART_SETTLE_TIMEOUT=2

VER_F="$(mktemp)"
SUP_F="$(mktemp)"
STATUS_F="$(mktemp)"
POSTQ="$(mktemp)"
RESQ="$(mktemp)"
POST_LOG="$(mktemp)"
trap 'rm -f "$VER_F" "$SUP_F" "$STATUS_F" "$POSTQ" "$RESQ" "$POST_LOG"' EXIT

_dequeue() {
    local n
    n="$(head -1 "$1")"
    tail -n +2 "$1" >"$1.next" && mv "$1.next" "$1"
    printf '%s' "$n"
}

rx() {
    case "$1" in
    *"/api/state"*)
        printf '{"workers":[{"name":"rig1","status":"%s","rigforge":{"version":"%s"}}]}' "$(cat "$STATUS_F")" "$(cat "$VER_F")"
        ;;
    *"/api/worker"*"name=rig1"*)
        printf '{"restart_supported":%s}' "$(cat "$SUP_F")"
        ;;
    *"worker-restart"*)
        printf '%s\n' "$1" >>"$POST_LOG"
        _dequeue "$POSTQ"
        ;;
    *"control/result"*)
        local next
        next="$(_dequeue "$RESQ")"
        [ -n "$next" ] && printf '{"status":"%s"}' "$next"
        ;;
    *) ;;
    esac
}

CASES=0
BAD=0
P0=0 F0=0 S0=0 SM0=0 SD0=0
snap() {
    P0=$IT_PASS F0=$IT_FAIL S0=$IT_SKIPPED_LEGS SM0=$IT_SKIPPED_MISSING SD0=$IT_SKIPPED_BY_DESIGN
    : >"$POST_LOG"
    printf '1.21.0' >"$VER_F"
    printf 'true' >"$SUP_F"
    printf 'online' >"$STATUS_F"
    printf '%s\n' '{"id":"r-1","status":"pending"}' >"$POSTQ"
    printf '%s\n' applied >"$RESQ"
}
want() {
    CASES=$((CASES + 1))
    local d="$1" gp=$((IT_PASS - P0)) gf=$((IT_FAIL - F0)) gs=$((IT_SKIPPED_LEGS - S0))
    local gm=$((IT_SKIPPED_MISSING - SM0)) gd=$((IT_SKIPPED_BY_DESIGN - SD0))
    if [ "$gp" = "$2" ] && [ "$gf" = "$3" ] && [ "$gs" = "$4" ] && [ "$gm" = "$5" ] && [ "$gd" = "$6" ]; then
        printf '  ok   %s\n' "$d"
    else
        BAD=$((BAD + 1))
        printf '  FAIL %s\n       want pass/fail/skip/missing/by-design=%s/%s/%s/%s/%s got %s/%s/%s/%s/%s\n' \
            "$d" "$2" "$3" "$4" "$5" "$6" "$gp" "$gf" "$gs" "$gm" "$gd"
    fi
}
check_posts() { # <desc> <expected-count>
    CASES=$((CASES + 1))
    local n
    n="$(grep -c . "$POST_LOG")"
    if [ "$n" = "$2" ]; then
        printf '  ok   %s\n' "$1"
    else
        BAD=$((BAD + 1))
        printf '  FAIL %s (posts: %s, want %s)\n' "$1" "$n" "$2"
    fi
}

echo "== rigforge-restart.sh — the one-click restart leg (#3825) =="

snap
printf '' >"$VER_F"
run_rigforge_restart rig1 >/dev/null 2>&1
want "a worker with no RigForge version -> by-design skip" 0 0 1 0 1
check_posts "and it POSTed nothing" 0

snap
printf 'false' >"$SUP_F"
run_rigforge_restart rig1 >/dev/null 2>&1
want "a rig the dashboard does not offer a restart -> skip classified missing" 0 0 1 1 0
check_posts "and it POSTed nothing" 0

snap
run_rigforge_restart rig1 >/dev/null 2>&1
want "supported rig: hand-off, applied terminal, back online" 3 0 0 0 0
check_posts "and it POSTed exactly once" 1
CASES=$((CASES + 1))
if grep -q 'worker.*rig1' "$POST_LOG"; then printf '  ok   and the request named the rig\n'; else
    BAD=$((BAD + 1))
    printf '  FAIL and the request named the rig\n'
fi

snap
printf '%s\n' '{"status":"pending"}' >"$POSTQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "pending with no id -> FAIL" 0 1 0 0 0

snap
printf '%s\n' '{"error":"This rig does not report a RigForge release that offers a restart."}' >"$POSTQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "a refused restart (no status, no id) -> FAIL" 0 1 0 0 0

snap
printf '%s\n' rejected >"$RESQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "rejected terminal -> exactly one FAIL after the hand-off pass" 1 1 0 0 0

snap
printf '%s\n' failed >"$RESQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "failed terminal -> exactly one FAIL after the hand-off pass" 1 1 0 0 0

snap
printf '%s\n' throttled >"$RESQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "the rig's own cooldown -> by-design skip after the hand-off pass" 1 0 1 0 1

snap
printf '%s\n' accepted >"$RESQ"
run_rigforge_restart rig1 >/dev/null 2>&1
want "accepted (host poll cap) settles to applied against the rig being online" 3 0 0 0 0

snap
printf '%s\n' accepted >"$RESQ"
printf 'offline' >"$STATUS_F"
run_rigforge_restart rig1 >/dev/null 2>&1
want "accepted and the rig never comes back -> FAIL, not a pass" 1 1 0 0 0

snap
printf 'offline' >"$STATUS_F"
run_rigforge_restart rig1 >/dev/null 2>&1
want "applied but the rig never reports online -> FAIL" 2 1 0 0 0

printf '\n%s: %d case(s), %d bad\n' "$([ "$BAD" -eq 0 ] && echo PASS || echo FAIL)" "$CASES" "$BAD"
[ "$BAD" -eq 0 ]
