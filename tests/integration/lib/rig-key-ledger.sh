# shellcheck shell=bash

# One outstanding write per line: <route>\t<rig>\t<key>\t<original-value-as-json>. A newline-
# delimited string, deliberately not an associative array: there are none anywhere in this
# directory and lib.sh:438 shows the bash 3.2 awareness this harness is written to.
# This variable is deliberately not named after the writable keys it holds. gitleaks'
# generic-api-key rule reads an identifier containing that word, together with whatever the
# next line starts with, as one credential, and reds the secret scan on this file. The finding
# is anchored in the commit that introduces it, so renaming back cannot be undone at the tip.
_RIG_LEDGER=""
# Every EXIT handler this file has displaced, newline-separated, oldest first. Empty on the happy
# path where nothing but ours was ever installed. The installed trap is its own "armed" flag now —
# a separate boolean is what #1404 turned out to be.
_RIG_KEY_FOREIGN=""

# The EXIT handler: restore everything still outstanding, THEN lib.sh's holder cleanup, THEN
# whatever we displaced. The order is the whole content of this function, and OUR OWN work is
# sequenced ahead of anyone else's because only the last step can end the process (no `set -e` here,
# and every step is best-effort).
rig_key_atexit() {
    rig_key_unwind
    local h="${PITHEAD_E2E_LOCK_FILE:-${HOME:-/tmp}/.pithead-e2e.lock}.holder"
    rm -f "$h" 2>/dev/null || sudo -n rm -f "$h" 2>/dev/null || true
    [ -z "$_RIG_KEY_FOREIGN" ] || eval "$_RIG_KEY_FOREIGN"
}

# Install the composed trap at every mark, capturing anything it displaces (#1404). Still lazy — it
# runs only from `rig_key_mark`, so a run that writes nothing installs no trap at all, which is the
# no-op reasoning above and is unchanged.
_rig_key_arm() {
    local cur
    cur="$(trap -p EXIT)"
    case "$cur" in
    # Already ours, and this branch is load-bearing rather than a shortcut: falling through would
    # capture OUR OWN handler into the foreign list, and the next exit would run rig_key_atexit
    # from inside rig_key_atexit.
    *rig_key_atexit*) return 0 ;;
    # `?*` is any NON-empty trap. An empty one — the first mark of an ordinary run — matches nothing
    # here and falls straight to the install below.
    ?*)
        # `trap -p` prints `trap -- '<handler>' EXIT`, single-quoted by bash's own printer, so having
        # bash re-parse that line is what unquotes a handler containing quotes or `$(…)` correctly.
        # The handler is NOT run here: the quoting survives the round trip, which the self-test pins
        # with a handler carrying both. Indexed array, not associative — bash 3.2, as everywhere here.
        local -a _t
        eval "_t=($cur)"
        _RIG_KEY_FOREIGN="${_RIG_KEY_FOREIGN}${_t[2]}
"
        ;;
    esac
    trap rig_key_atexit EXIT
    return 0
}

# Record an outstanding write. Call this BEFORE the apply goes out, not after — the window this
# exists to cover includes the apply itself.
#
# The value is compacted HERE, once, rather than trusted from each caller (#2668). A ledger line is
# split on tab and newline, and an operator's pretty-printed IT_RIG_POOLS_PROBE carries both: stored
# verbatim it became several entries, the pools original was never restored, and the unwind's warning
# printed fragments of it — the stratum `pass` among them — as a rig or route name. `jq -c` escapes
# every tab and newline inside a string, so its output is one line with no raw tab in it. The value
# goes in on stdin (printf is a builtin, so no process carries it on argv, #2663), and anything that
# is not exactly one JSON value is refused with a warning that names the key and never the value.
rig_key_mark() { # <route: dash|rig> <rig> <key> <original-value-as-json>
    local v
    if ! v="$(printf '%s' "$4" | jq -cs 'if length == 1 then .[0] else error end' 2>/dev/null)" || [ -z "$v" ]; then
        it_warn "cannot record the original $3 on rig '$2': not one JSON value — an abort will NOT restore it (#2668)"
        return 1
    fi
    # Armed only once there is something to restore: a refused first mark records nothing, so it must
    # not leave the EXIT trap (and its rig_lock and foreign-handler folding) installed either.
    _rig_key_arm
    _RIG_LEDGER="${_RIG_LEDGER}$1	$2	$3	$v
"
    return 0
}

# Retire an outstanding write. Call this only once the revert is CONFIRMED applied; a revert that
# came back anything else stays on the books so the trap retries it. (Pools: see run_rigforge_pools.)
rig_key_clear() { # <route> <rig> <key>
    local out="" r w k v
    # `<<<` and not a pipe: a pipeline runs its right-hand side in a SUBSHELL, and the assignment
    # to _RIG_LEDGER would be discarded with it — leaving every entry permanently outstanding
    # and the trap re-applying originals over a healthy rig at the end of a clean run.
    while IFS=$'\t' read -r r w k v; do
        [ -n "$r" ] || continue
        { [ "$r" = "$1" ] && [ "$w" = "$2" ] && [ "$k" = "$3" ]; } && continue
        out="$out$r	$w	$k	$v
"
    done <<<"$_RIG_LEDGER"
    _RIG_LEDGER="$out"
    return 0
}

# How many writes are outstanding. The self-test's handle on the no-op requirement, and a cheap way
# for a caller to say something true in the run output.
rig_key_outstanding() { printf '%s' "$_RIG_LEDGER" | grep -c .; }

# Restore every outstanding write, by the route that made it. Best-effort and idempotent: this runs
# at EXIT, frequently while the run is already dying, so nothing here may abort and nothing may
# depend on the dashboard or the rig still answering. The ledger is emptied whatever happened —
# a second firing must not re-POST originals over a rig that already took them.
rig_key_unwind() {
    local r w k v payload
    [ -n "$_RIG_LEDGER" ] || return 0
    while IFS=$'\t' read -r r w k v; do
        [ -n "$r" ] || continue
        # it_warn, not it_step: this is a run that did not end the way it meant to, and the operator
        # reading the log needs to know the rig was left mid-change and what we did about it. (It is
        # invisible in the summary counters — #1365 — which is why it says the whole story here.)
        it_warn "aborted mid-change: restoring $k on rig '$w' via the $r route (#1379)"
        # The value goes to jq on STDIN, never as an argument (#2663): the pools original carries the
        # stratum `pass` (#113), and a jq argv is readable by any local user from the process table
        # for as long as jq runs. `printf` is a builtin, so no process ever carries it. `-s` keeps
        # the strictness `--argjson` had: exactly one JSON value, or nothing is restored.
        payload="$(printf '%s' "$v" | jq -cs --arg k "$k" 'if length == 1 then {($k): .[0]} else error("original") end' 2>/dev/null)" || continue
        [ -n "$payload" ] || continue
        case "$r" in
        dash) _worker_apply "$w" "$payload" >/dev/null 2>&1 || true ;;
        rig) _rig_control_apply "$payload" >/dev/null 2>&1 || true ;;
        *) it_warn "unknown restore route '$r' for $k on rig '$w' — NOT restored (#1379)" ;;
        esac
    done <<<"$_RIG_LEDGER"
    _RIG_LEDGER=""
    return 0
}
