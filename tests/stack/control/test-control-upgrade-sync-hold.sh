# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== black-box: an upgrade during the initial chain sync restarts the held p2pool and still completes (#4393) =="
upg_sync_hold() {
    (
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current polls
        mkdir -p pithead-v9.9.9 pithead-v9.9.8
        printf '#!/bin/sh\n' >pithead-v9.9.8/pithead
        chmod +x pithead-v9.9.8/pithead
        ln -sfn pithead-v9.9.8 current
        : >polls
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        for step in require_env ensure_onion_password parse_and_validate_config load_preserved_state \
            ensure_directories resolve_dashboard_host tari_upgrade_space_precheck provision_node_onions \
            inject_service_configs generate_caddyfile provision_ssh_access provision_console_login \
            migrate_compose_project apply_tor_egress_firewall migrate_dashboard_data verify_release_images \
            provision_control_runner provision_egress_check_units provision_lan_guard_check_units \
            mutation_lock_acquire mutation_lock_release sleep; do
            eval "$step() { :; }"
        done
        printf 'DASHBOARD_PROXY_SECRET=hold-secret\n' >.env
        render_env() { [ -z "${1:-}" ] || cp .env "$1"; }
        is_source_checkout() { return 1; }
        compose_up_checked() { p2pool_states=("${p2pool_after[@]}"); }
        polled() { wc -l <"$SANDBOX/polls"; }
        curl() {
            [[ "$*" == *"--header @- http://127.0.0.1:8000/api/state"* ]] &&
                [ "$(cat)" = "X-Pithead-Proxy-Secret: hold-secret" ] || return 22
            [ "$(polled)" -le "$hold_published_after" ] || [ "$(polled)" -gt "${API_FAILS_AFTER:-999}" ] ||
                printf '%s' "$api_state"
        }
        docker() {
            case "$1 $2 ${4:-}" in
            "compose ps "*) echo "cid-$5" ;;
            "inspect --format cid-p2pool")
                echo "${p2pool_states[$(($(polled) % ${#p2pool_states[@]}))]} 60 30 3"
                echo poll >>"$SANDBOX/polls"
                ;;
            "inspect --format cid-dashboard") echo "$dashboard_after 60 30 3" ;;
            "inspect --format cid-tor")
                if [ "$(polled)" -le "${TOR_STARTS_FOR:-0}" ]; then
                    echo "running starting 600 30 5"
                else
                    echo "running healthy 600 30 5"
                fi
                ;;
            esac
        }
        api_state=$1 hold_published_after=$2 dashboard_after=$3
        p2pool_after=("${@:4}") p2pool_states=("exited none")
        stack_upgrade
    ) >"$SANDBOX/sync-hold.log" 2>&1
    echo "rc=$?,current=$(basename "$(readlink "$SANDBOX/current")"),$(grep -oE 'within the time limit: .*' "$SANDBOX/sync-hold.log")"
}
held='{"syncing":true,"miner_held":true}'
moved="rc=0,current=pithead-v9.9.9,"
kept="rc=1,current=pithead-v9.9.8,within the time limit:"
starting="running starting"
assert_eq "p2pool exited before the up, then starting and unhealthy after it while the dashboard holds it: exit 0 and current moves (#4393)" \
    "$(upg_sync_hold "$held" 0 "running healthy" "$starting" "$starting" "$starting" "running unhealthy")" "$moved"
assert_eq "a hold the new dashboard publishes only after p2pool turned unhealthy still lets the upgrade complete (#4393)" \
    "$(upg_sync_hold "$held" 80 "running healthy" "running unhealthy")" "$moved"
assert_eq "a dashboard that stops answering after it reported the hold does not abort the upgrade while tor bootstraps (#4393)" \
    "$(API_FAILS_AFTER=90 TOR_STARTS_FOR=200 upg_sync_hold "$held" 80 "running healthy" "running unhealthy")" "$moved"
assert_eq "a held p2pool that is stopped again does not fail the upgrade (#4393)" \
    "$(upg_sync_hold "$held" 0 "running healthy" "exited none")" "$moved"
unheld() {
    for state in '{"syncing":true,"miner_held":false}' '{"syncing":true}' ''; do
        upg_sync_hold "$state" 0 "running healthy" "$1"
    done | uniq
}
assert_eq "an unhealthy p2pool aborts when /api/state says no hold, omits it or does not answer (#4393)" \
    "$(unheld "running unhealthy")" "$kept p2pool (status: unhealthy)."
assert_eq "an exited p2pool aborts when /api/state says no hold, omits it or does not answer (#4393)" \
    "$(unheld "exited none")" "$kept p2pool (status: exited)."
assert_eq "a p2pool that crashes and restarts between polls aborts even while the dashboard holds the miner (#4393)" \
    "$(upg_sync_hold "$held" 0 "running healthy" "$starting" "restarting starting")" "$kept p2pool (status: restarting)."
assert_eq "the hold excuses p2pool only: an unhealthy dashboard still aborts and is the only one named (#4393)" \
    "$(upg_sync_hold "$held" 0 "running unhealthy" "running unhealthy")" "$kept dashboard (status: unhealthy)."
unset held moved kept starting
