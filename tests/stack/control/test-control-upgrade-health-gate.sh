# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

stub_inspect_line() {
    case "$1" in
    healthy | starting | unhealthy) echo "running $1 $2" ;;
    exited | restarting | created) echo "$1 none $2" ;;
    stale) echo "exited healthy $2" ;;
    esac
}

curl() { return 7; }

upg_stub_common() {
    require_env() { :; }
    ensure_onion_password() { :; }
    parse_and_validate_config() { :; }
    load_preserved_state() { :; }
    ensure_directories() { :; }
    resolve_dashboard_host() { :; }
    render_env() { [ -n "${1:-}" ] && : >"$1"; }
    provision_node_onions() { :; }
    inject_service_configs() { :; }
    generate_caddyfile() { :; }
    migrate_compose_project() { :; }
    apply_tor_egress_firewall() { :; }
    migrate_dashboard_data() { :; }
    is_source_checkout() { return 1; }
    log() { :; }
    warn() { echo "WARN: $*"; }
    verify_release_images() { echo verify; }
    compose_up_checked() { echo compose; }
    update_current_symlink() { echo symlink; }
    provision_control_runner() { echo provision; }
    mutation_lock_acquire() { :; }
    mutation_lock_release() { :; }
}

echo "== black-box: a crash-looping service aborts the upgrade before moving \`current ->\` (#4393) =="
upg_step_order_unhealthy() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        upg_stub_common
        wait_services_healthy() { return 1; }
        stack_upgrade
    ) | grep -xE 'verify|compose|symlink|provision' | tr '\n' ','
}
assert_eq "unhealthy service aborts upgrade before moving \`current ->\` (#4393)" \
    "$(upg_step_order_unhealthy)" "verify,compose,"

upg_fake_previous_release() {
    mkdir -p "$1"
    cat >"$1/pithead" <<'FAKE'
#!/usr/bin/env bash
echo "rollback:$(pwd -P):$*:STACK_VERSION=${STACK_VERSION-unset}:PULL=${PITHEAD_PULL-unset}:LOCK=${PITHEAD_LOCK_HELD-unset}"
exit "${FAKE_PREV_RC:-0}"
FAKE
    chmod +x "$1/pithead"
}

echo "== black-box: a stubbed unhealthy dashboard aborts the versioned upgrade with rc=1, restores the previous stack through its own CLI, and never runs the symlink step (#4393) =="
upg_abort_versioned() {
    local out rc step
    out=$(
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current
        mkdir -p pithead-v9.9.9
        upg_fake_previous_release pithead-v9.9.8
        ln -sfn pithead-v9.9.8 current
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        upg_stub_common
        sleep() { :; }
        export STACK_VERSION=v9.9.9 PITHEAD_LOCK_HELD=1234 FAKE_PREV_RC="$1"
        docker() {
            if [ "$1" = compose ] && [ "$2" = ps ]; then
                echo "cid-$5"
                return 0
            fi
            if [ "$1" = inspect ]; then
                if [ "$4" = cid-dashboard ]; then
                    echo "running unhealthy 2 0 0"
                else
                    echo "running healthy 60 30 3"
                fi
                return 0
            fi
            echo "bare-docker:$*"
        }
        stack_upgrade
    )
    rc=$?
    step=$(printf '%s\n' "$out" | grep -xE 'verify|compose|symlink|provision|WARN: .*|rollback:[^ ]*|bare-docker:.*' | sed "s|$SANDBOX|SB|g" | tr '\n' ',')
    printf '%src=%s' "$step" "$rc"
}
assert_eq "real gate aborts an unhealthy dashboard: rc=1, previous release's own up runs with its own tag and no pull, no symlink step (#4393)" \
    "$(upg_abort_versioned 0)" \
    "verify,compose,WARN: Upgrade: dashboard did not become healthy within 120s (status: unhealthy).,rollback:SB/pithead-v9.9.8:up:STACK_VERSION=unset:PULL=never:LOCK=1234,rc=1"
assert_contains "a failing previous-stack restart is reported with the exact recovery command (#4393)" \
    "$(upg_abort_versioned 1)" "cd SB/pithead-v9.9.8 && ./pithead up"

echo "== black-box: a failed compose startup restores the previous stack before the CLI exits (#4393) =="
upg_compose_fails() {
    local out rc
    out=$(
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current
        mkdir -p pithead-v9.9.9
        upg_fake_previous_release pithead-v9.9.8
        ln -sfn pithead-v9.9.8 current
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        upg_stub_common
        compose_up_checked() {
            echo compose-fails
            return 1
        }
        wait_services_healthy() { echo gate-ran; }
        error() {
            echo "ERROR: $*"
            exit 1
        }
        stack_upgrade
    )
    rc=$?
    printf '%s\n' "$out" | grep -xE 'verify|compose-fails|gate-ran|symlink|provision|ERROR: .*|rollback:[^ ]*' | sed "s|$SANDBOX|SB|g" | tr '\n' ','
    printf 'rc=%s' "$rc"
}
assert_eq "compose up failing midway routes through versioned recovery, skips the gate and the symlink (#4393)" \
    "$(upg_compose_fails)" \
    "verify,compose-fails,rollback:SB/pithead-v9.9.8:up:STACK_VERSION=unset:PULL=never:LOCK=unset,ERROR: Upgrade failed during 'docker compose up': see the error above.,rc=1"

echo "== black-box: the 2000-byte result tail names what failed after a long previous-release restart (#4393) =="
upg_abort_tail() {
    (
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current
        mkdir -p pithead-v9.9.9
        upg_fake_previous_release pithead-v9.9.8
        printf '%s\n' 'for i in $(seq 80); do echo "previous release restart progress line $i"; done' >"$SANDBOX/noise"
        sed -i.bak "1r $SANDBOX/noise" pithead-v9.9.8/pithead
        ln -sfn pithead-v9.9.8 current
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        real_compose_up_checked=$(declare -f compose_up_checked)
        upg_stub_common
        sleep() { :; }
        docker() {
            case "$1 $2" in
            "compose ps") echo "cid-$5" ;;
            "inspect --format")
                case "$4" in
                cid-tor) echo "restarting starting 600 30 5" ;;
                cid-p2pool) echo "restarting starting 2 0 0" ;;
                *) echo "running unhealthy 2 0 0" ;;
                esac
                ;;
            esac
        }
        if [ "$1" = compose ]; then
            eval "$real_compose_up_checked"
            remove_deactivated_profile_containers() { :; }
            resolve_pull_policy() { echo never; }
            compose_up() {
                printf 'Container p2pool Started\ndependency failed to start: container \033[31mtor\033[0m is unhealthy\n\n Container monerod Started\n\033[1;33m[WARNING]\033[0m rename tor\n0123456789ab\n'
                return 1
            }
        fi
        stack_upgrade
    ) >"$SANDBOX/abort-tail.log" 2>&1
    tail -c 2000 "$SANDBOX/abort-tail.log"
}
abort_tail=$(upg_abort_tail gate)
assert_contains "the abort's result tail names the services that timed out, and apart from them the one still inside its own limit (#4393)" "$abort_tail" \
    "Upgrade aborted: not healthy within the time limit: dashboard (status: unhealthy), p2pool (status: restarting); still within its own limit: tor (status: restarting)."
assert_not_contains "the previous release's output pushed the gate's own warning out of the tail (#4393)" "$abort_tail" "WARN: Upgrade:"
abort_tail=$(upg_abort_tail compose)
assert_contains "a failed compose start keeps Compose's own reason in the result tail (#4393)" "$abort_tail" \
    "Upgrade failed during 'docker compose up': dependency failed to start: container [31mtor[0m is unhealthy"
assert_not_contains "the previous release's output pushed Compose's own line out of the tail (#4393)" "$abort_tail" "Container p2pool Started"

echo "== black-box: a caddy restart failing after the onion capture restores the previous stack (#4393) =="
upg_caddy_restart_fails() {
    local out rc
    out=$(
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current
        mkdir -p pithead-v9.9.9
        upg_fake_previous_release pithead-v9.9.8
        ln -sfn pithead-v9.9.8 current
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        upg_stub_common
        # shellcheck disable=SC2034
        DASHBOARD_ONION_ENABLED=true
        render_env() { [ -z "${1:-}" ] || : >"$1"; }
        onion_missing() { return 0; }
        provision_dashboard_onion() { :; }
        wait_services_healthy() { echo gate-ran; }
        docker() { [ "$1 $2" = "compose restart" ] && return 1; }
        error() {
            echo "ERROR: $*"
            exit 1
        }
        stack_upgrade
    )
    rc=$?
    printf '%s\n' "$out" | grep -xE 'gate-ran|symlink|provision|ERROR: .*|rollback:[^ ]*' | sed "s|$SANDBOX|SB|g" | tr '\n' ','
    printf 'rc=%s' "$rc"
}
assert_eq "a failed caddy restart after the onion capture restores the previous stack and never promotes (#4393)" \
    "$(upg_caddy_restart_fails)" \
    "rollback:SB/pithead-v9.9.8:up:STACK_VERSION=unset:PULL=never:LOCK=unset,ERROR: Upgrade failed restarting caddy after the onion address was captured — see the error above.,rc=1"

echo "== unit: restore_previous_stack resolves and validates the install \`current\` really points at (#4393) =="
upg_restore_case() {
    (
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 pithead-v9.9.7 other current
        mkdir -p pithead-v9.9.9
        eval "$1"
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        log() { :; }
        warn() { echo "WARN: $*"; }
        restore_previous_stack
        echo "rc=$?"
    ) | sed "s|$SANDBOX|SB|g" | tr '\n' ','
}
assert_eq "an alias chain resolves to the real previous dir, not the alias's own name (#4393)" \
    "$(upg_restore_case 'upg_fake_previous_release pithead-v9.9.7; ln -sfn pithead-v9.9.7 pithead-v9.9.8; ln -sfn pithead-v9.9.8 current')" \
    "rollback:SB/pithead-v9.9.7:up:STACK_VERSION=unset:PULL=never:LOCK=unset,rc=0,"
assert_eq "a current pointing outside the deploy root is refused, never started (#4393)" \
    "$(upg_restore_case 'mkdir -p other/pithead-v9.9.8; ln -sfn "$SANDBOX/other/pithead-v9.9.8" current')" \
    "WARN: SB/current does not resolve to a previous pithead-vX.Y.Z install under SB, so the previous stack was not restored — restart it from its own directory with ./pithead up.,rc=0,"
assert_eq "a current resolving to a non-versioned directory is refused (#4393)" \
    "$(upg_restore_case 'upg_fake_previous_release other; ln -sfn other current')" \
    "WARN: SB/current does not resolve to a previous pithead-vX.Y.Z install under SB, so the previous stack was not restored — restart it from its own directory with ./pithead up.,rc=0,"
assert_eq "a current pointing at the running dir restores nothing (#4393)" \
    "$(upg_restore_case 'ln -sfn pithead-v9.9.9 current')" "rc=0,"
assert_eq "no current at all restores nothing and says so (#4393)" \
    "$(upg_restore_case ':')" "WARN: SB has no current symlink, so there is no previous release to restore — the new stack is left as it is.,rc=0,"

echo "== unit: capture_tor_pre_upgrade_state records tor's status and health before the rebuild (#5029) =="
capture_tor_pre_upgrade_case() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        docker() {
            if [ "$1" = compose ]; then
                echo "cid-$5"
                return 0
            fi
            echo "running starting"
        }
        capture_tor_pre_upgrade_state
        printf 'captured=%s' "$TOR_PRE_UPGRADE_STATE"
    )
}
assert_eq "the pre-upgrade tor state is captured for the health gate to compare against" \
    "$(capture_tor_pre_upgrade_case)" \
    "captured=running starting"

echo "== unit: the health gate sizes its bound on the container's own start_period, interval and retries (#4393) =="
health_wait_stubbed() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        sleep() { :; }
        log() { :; }
        warn() { echo "WARN: $*"; }
        TOR_PRE_UPGRADE_STATE="${PRE_TOR_STATE:-}"
        if [ -n "${CURL_BODY:-}" ]; then
            curl() { printf '%s' "$CURL_BODY"; }
        fi
        TOR_SPEC="$1"
        TOR_UNTIL="$2"
        OTHER_SPEC="$3"
        OTHER_ST="$4"
        TORCNT="$SANDBOX/tor-count.$$"
        : >"$TORCNT"
        docker() {
            if [ "$1" = compose ]; then
                echo "cid-$5"
                return 0
            fi
            local svc="${4#cid-}" st spec
            if [ "$svc" = tor ]; then
                echo $(($(cat "$TORCNT") + 1)) >"$TORCNT"
                if [ "$(cat "$TORCNT")" -le "$TOR_UNTIL" ]; then st=starting; else st=healthy; fi
                spec="$TOR_SPEC"
            else
                st="$OTHER_ST"
                spec="$OTHER_SPEC"
            fi
            stub_inspect_line "$st" "$spec"
        }
        wait_services_healthy
        echo "rc=$?"
    )
}
assert_eq "a tor bootstrap ending at 500s passes the bound its 600s start_period sets (#4393)" \
    "$(health_wait_stubbed "600 30 5" 250 "60 30 3" healthy | tr -d '\n')" "rc=0"
assert_eq "a tor bootstrap ending at 712s — inside Docker's own 750s mark — still passes the bound (#4393)" \
    "$(health_wait_stubbed "600 30 5" 355 "60 30 3" healthy | tr -d '\n')" "rc=0"
assert_eq "a never-healthy tor times out at 600+30*5+60=810s and returns non-zero (#4393)" \
    "$(health_wait_stubbed "600 30 5" 999999 "60 30 3" healthy | tr -d '\n')" \
    "WARN: Upgrade: tor did not become healthy within 810s (status: starting).rc=1"
assert_eq "an unhealthy dashboard exits non-zero at its 60+30*3+60=210s bound, naming only itself while a running p2pool may still wait for monerod (#4393)" \
    "$(health_wait_stubbed "60 30 3" 0 "60 30 3" unhealthy | tr -d '\n')" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: unhealthy).rc=1"
assert_eq "an exited dashboard and p2pool abort the gate naming both and their bound (#4393)" \
    "$(health_wait_stubbed "60 30 3" 0 "60 30 3" exited | tr -d '\n')" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: exited).WARN: Upgrade: p2pool did not become healthy within 210s (status: exited).rc=1"

health_wait_p2pool_case() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        sleep() { :; }
        log() { echo "LOG: $*"; }
        warn() { echo "WARN: $*"; }
        TOR_PRE_UPGRADE_STATE="${PRE_TOR_STATE:-}"
        curl() { printf '%s' "${CURL_BODY:-}"; }
        docker() {
            if [ "$1" = compose ]; then
                echo "cid-$5"
                return 0
            fi
            local svc="${4#cid-}" st
            if [ "$svc" = p2pool ]; then
                st="$P2POOL_ST"
            else
                st=healthy
            fi
            stub_inspect_line "$st" "60 30 3"
        }
        wait_services_healthy
        echo "rc=$?"
    )
}

assert_eq "a running unhealthy p2pool passes when the Monero node is syncing, and says P2Pool waits for the node (#5029)" \
    "$(P2POOL_ST=unhealthy CURL_BODY='{"monero_sync":{"is_syncing":true}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool is unhealthy because the Monero node is not ready (syncing, down, or not synchronized) — keeping the new version; P2Pool waits for the node. Check './pithead doctor' and the dashboard Monero sync; if P2Pool does not recover after the node syncs, run './pithead upgrade' again.LOG: Upgrade completed with deferred services: p2pool (status: unhealthy).rc=0"
assert_eq "a running unhealthy p2pool passes when the Monero node reports not synchronized (#5029)" \
    "$(P2POOL_ST=unhealthy CURL_BODY='{"monero_sync":{"synchronized":false}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool is unhealthy because the Monero node is not ready (syncing, down, or not synchronized) — keeping the new version; P2Pool waits for the node. Check './pithead doctor' and the dashboard Monero sync; if P2Pool does not recover after the node syncs, run './pithead upgrade' again.LOG: Upgrade completed with deferred services: p2pool (status: unhealthy).rc=0"
assert_eq "a running unhealthy p2pool passes when the Monero node is unreachable (#5029)" \
    "$(P2POOL_ST=unhealthy CURL_BODY='{"monero_sync":{"reachable":false}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool is unhealthy because the Monero node is not ready (syncing, down, or not synchronized) — keeping the new version; P2Pool waits for the node. Check './pithead doctor' and the dashboard Monero sync; if P2Pool does not recover after the node syncs, run './pithead upgrade' again.LOG: Upgrade completed with deferred services: p2pool (status: unhealthy).rc=0"
assert_eq "a running unhealthy p2pool still fails when the Monero node is ready (#5029)" \
    "$(P2POOL_ST=unhealthy CURL_BODY='{"monero_sync":{"is_syncing":false,"synchronized":true,"reachable":true}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool did not become healthy within 810s (status: unhealthy).rc=1"
assert_eq "a restarting p2pool still fails even when the Monero node is syncing (#5029)" \
    "$(P2POOL_ST=restarting CURL_BODY='{"monero_sync":{"is_syncing":true}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool did not become healthy within 210s (status: restarting).rc=1"
assert_eq "an exited p2pool still fails even when the Monero node is syncing (#5029)" \
    "$(P2POOL_ST=exited CURL_BODY='{"monero_sync":{"is_syncing":true}}' health_wait_p2pool_case | tr -d '\n')" \
    "WARN: Upgrade: p2pool did not become healthy within 210s (status: exited).rc=1"
assert_eq "a tor still starting passes when it was already starting before the upgrade, and says what to do next (#5029)" \
    "$(PRE_TOR_STATE='running starting' health_wait_stubbed "60 30 3" 999999 "60 30 3" healthy | tr -d '\n')" \
    "WARN: Upgrade: tor was already running starting before the upgrade and is still starting — keeping the new version. Wait for Tor to finish bootstrapping, then run './pithead doctor'; if Tor stays stuck, run './pithead restart tor'.rc=0"
assert_eq "a tor still starting fails when it was healthy before the upgrade (#5029)" \
    "$(PRE_TOR_STATE='running healthy' health_wait_stubbed "60 30 3" 999999 "60 30 3" healthy | tr -d '\n')" \
    "WARN: Upgrade: tor did not become healthy within 210s (status: starting).rc=1"
health_wait_tor_restarting() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        sleep() { :; }
        log() { :; }
        warn() { echo "WARN: $*"; }
        TOR_PRE_UPGRADE_STATE="running starting"
        docker() {
            if [ "$1" = compose ]; then
                echo "cid-$5"
                return 0
            fi
            local svc="${4#cid-}" st=healthy
            [ "$svc" = tor ] && st=restarting
            stub_inspect_line "$st" "60 30 3"
        }
        wait_services_healthy
        echo "rc=$?"
    ) | tr -d '\n'
}
assert_eq "a tor that started restarting fails even when it was already starting before the upgrade (#5029)" \
    "$(health_wait_tor_restarting)" \
    "WARN: Upgrade: tor did not become healthy within 210s (status: restarting).rc=1"

echo "== unit: the gate promotes only when dashboard, p2pool and tor are all healthy in one pass, and never on an unknown probe (#4393) =="
health_sequence() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        sleep() { SECONDS=$((SECONDS + ${SLEEP_ADVANCE:-0})); }
        log() { :; }
        warn() { echo "WARN: $*"; }
        # shellcheck disable=SC2034
        SEQ_dashboard="$1"
        # shellcheck disable=SC2034
        SEQ_p2pool="$2"
        # shellcheck disable=SC2034
        SEQ_tor="$3"
        CNT="$SANDBOX/seq-count.$$"
        mkdir -p "$CNT"
        : >"$CNT/dashboard"
        : >"$CNT/p2pool"
        : >"$CNT/tor"
        seq_token() {
            local var="SEQ_$1" n tokens
            read -r -a tokens <<<"${!var}"
            n=$(($(wc -l <"$CNT/$1") - 1))
            [ "$n" -ge "${#tokens[@]}" ] && n=$((${#tokens[@]} - 1))
            printf '%s' "${tokens[$n]}"
        }
        docker() {
            local svc tok
            if [ "$1" = compose ]; then
                svc="$5"
                echo x >>"$CNT/$svc"
                tok=$(seq_token "$svc")
                [ "$tok" = PSFAIL ] && return 1
                [ "$tok" = NOID ] && return 0
                echo "cid-$svc"
                return 0
            fi
            svc="${4#cid-}"
            tok=$(seq_token "$svc")
            [ "$tok" = INSPFAIL ] && return 1
            stub_inspect_line "$tok" "60 30 3"
        }
        wait_services_healthy
        echo "rc=$?"
        [ -z "${SLEEP_ADVANCE:-}" ] || echo "dashboard-polls=$(wc -l <"$CNT/dashboard")"
        rm -rf "$CNT"
    ) | tr -d '\n'
}
assert_eq "all three healthy passes (#4393)" "$(health_sequence healthy healthy healthy)" "rc=0"
assert_eq "a failed compose ps for the dashboard aborts, naming it as unknown (#4393)" \
    "$(health_sequence PSFAIL healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 120s (status: unknown).rc=1"
assert_eq "an empty dashboard container id aborts, naming it as unknown (#4393)" \
    "$(health_sequence NOID healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 120s (status: unknown).rc=1"
assert_eq "a failed inspect on p2pool aborts, naming it as unknown (#4393)" \
    "$(health_sequence healthy INSPFAIL healthy)" \
    "WARN: Upgrade: p2pool did not become healthy within 120s (status: unknown).rc=1"
assert_eq "a missing tor container aborts, naming it as unknown (#4393)" \
    "$(health_sequence healthy healthy NOID)" \
    "WARN: Upgrade: tor did not become healthy within 120s (status: unknown).rc=1"
assert_eq "a probe that fails briefly and then reads healthy within the bound passes (#4393)" \
    "$(health_sequence 'PSFAIL NOID INSPFAIL healthy' healthy healthy)" "rc=0"
assert_eq "a dashboard that went unhealthy while p2pool was still starting is not promoted on its earlier healthy read (#4393)" \
    "$(health_sequence 'healthy unhealthy' 'starting starting healthy' healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: unhealthy).rc=1"
assert_eq "a dashboard that recovers before the bound passes once all three read healthy together (#4393)" \
    "$(health_sequence 'healthy unhealthy unhealthy healthy' 'starting starting starting starting healthy' healthy)" "rc=0"
assert_eq "the bound counts elapsed wall-clock seconds, not only the 2s sleeps (#4393)" \
    "$(SLEEP_ADVANCE=100 health_sequence PSFAIL healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 120s (status: unknown).rc=1dashboard-polls=3"
assert_eq "a running p2pool passes when its port opens 600s after monerod was recreated and fails at 210+600=810s when it never does (#4393)" \
    "$(health_sequence healthy "$(printf 'unhealthy %.0s' $(seq 300))healthy" healthy),$(health_sequence healthy unhealthy healthy)" \
    "rc=0,WARN: Upgrade: p2pool did not become healthy within 810s (status: unhealthy).rc=1"
assert_eq "a restarting p2pool is a crash loop and fails the gate naming it (#4393)" \
    "$(health_sequence healthy restarting healthy)" \
    "WARN: Upgrade: p2pool did not become healthy within 210s (status: restarting).rc=1"
assert_eq "an exited dashboard is never a deliberate hold and fails the gate (#4393)" \
    "$(health_sequence exited healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: exited).rc=1"
assert_eq "an exited tor fails the gate (#4393)" \
    "$(health_sequence healthy healthy exited)" \
    "WARN: Upgrade: tor did not become healthy within 210s (status: exited).rc=1"
assert_eq "an exited container with a leftover healthy Health.Status is not promoted (#4393)" \
    "$(health_sequence stale healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: exited).rc=1"
assert_eq "a service that turns healthy on the poll at its bound is still promoted (#4393)" \
    "$(health_sequence "$(printf 'starting %.0s' $(seq 105))healthy" healthy healthy)" "rc=0"
assert_eq "a service still starting on the poll at its bound is aborted (#4393)" \
    "$(health_sequence "$(printf 'starting %.0s' $(seq 106))healthy" healthy healthy)" \
    "WARN: Upgrade: dashboard did not become healthy within 210s (status: starting).rc=1"
unset -f curl
