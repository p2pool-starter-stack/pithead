# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

_lan_check_journal() { rx 'sudo journalctl -u pithead-lan-check.service --since -10min --no-pager 2>/dev/null'; }

assert_lan_guard_self_restart() {
    local p c containers="" up rc=0 deadline journal
    for p in "$@"; do
        c=$(rx "bash -c 'source ./pithead && lan_guard_container $p'")
        [[ " $containers " == *" $c "* ]] || containers="$containers $c"
    done
    for c in $containers; do
        assert_eq "$c is stopped after the guard closed its port (#4086)" "$(rx "docker inspect -f '{{.State.Running}}' $c")" false
    done
    assert_contains "the scheduled check's warning reaches the journal (#4086)" "$(_lan_check_journal)" "lan-guard:rule-or-marker-lost"
    rx "bash -c 'source ./pithead && apply_lan_guard'" >/dev/null 2>&1 || rc=$?
    assert_rc "the rule and marker are restored without starting a container (#4086)" "$rc" 0
    deadline=$(($(date +%s) + 150))
    for c in $containers; do
        up=false
        while [ "$(date +%s)" -lt "$deadline" ]; do
            up=$(rx "docker inspect -f '{{.State.Running}}' $c" 2>/dev/null)
            [ "$up" = true ] && break
            sleep 5
        done
        assert_eq "the timer starts $c again, which the guard had stopped (#4086)" "$up" true
    done
    journal=$(_lan_check_journal)
    for c in $containers; do
        assert_contains "the restart of $c is logged with its reason (#4086)" "$journal" "lan-guard:node-restarted — $c was stopped by the LAN guard"
    done
}
