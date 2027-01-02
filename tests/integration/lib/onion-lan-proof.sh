# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

_proof_env_onions() {
    local s out=""
    for s in "$@"; do out+="$s=$(env_on_box "${s^^}_ONION_ADDRESS") "; done
    printf '%s' "$out"
}

_proof_served_onions() {
    local dir="$1" s out=""
    shift
    for s in "$@"; do out+="$s=$(rx "sudo -n cat $(quote_arg "$dir/$s/hostname")" 2>/dev/null) "; done
    printf '%s' "$out"
}

_proof_tari_node_onion() {
    local onion line
    onion="$(rx "sudo -n cat $(quote_arg "$1/tari/hostname")" 2>/dev/null)"
    line="$(rx "docker exec tari grep ^public_addresses /tmp/tari-runtime-config.toml")"
    if [ -n "$onion" ] && [[ "$line" == *"/onion3/${onion%.onion}:18189"* ]]; then
        it_pass "$2"
    else
        it_fail "$2" "the running node's public address differs from the served hostname"
    fi
}

_proof_pithead() {
    local log="$OUT_DIR/$1"
    shift
    pithead "$@" 2>&1 | redact >"$log"
    return "${PIPESTATUS[0]}"
}

_proof_settle() {
    wait_for 750 5 "xmrig-proxy running after the recreate (#2951)" _pred_proxy_running || true
    wait_status_ok 600 || true
}

_proof_lan_fixture() {
    local dir=/run/systemd/system/pithead-lan-check.service.d
    if [ "$1" = clear ]; then
        rx "sudo chattr -i data/lan-guard && sudo rm -rf -- $dir && sudo systemctl daemon-reload && sudo systemctl stop itest-lan-unmark.timer && sudo systemctl start pithead-lan.timer"
        return
    fi
    _lan_timer_pause || return 1
    rx "sudo mkdir -p $dir && printf '[Unit]\\nConditionPathExists=/nonexistent\\n' | sudo tee $dir/itest.conf >/dev/null && sudo systemctl daemon-reload && sudo systemd-run --quiet --collect --on-active=30min --unit=itest-lan-unmark /bin/sh -c \"chattr -i '\$PWD/data/lan-guard'; rm -rf $dir; systemctl daemon-reload\""
}

run_tor_move_proof() {
    local fails_before="$IT_FAIL" live moved profiles before after s services=(p2pool)
    profiles="$(env_on_box COMPOSE_PROFILES)"
    has_compose_profile "$profiles" local_node && services+=(monero)
    has_compose_profile "$profiles" local_tari && services+=(tari)
    live="$(env_on_box TOR_DATA_DIR)"
    before="$(_proof_env_onions "${services[@]}")"
    # shellcheck disable=SC2016
    moved="$(rx 'printf %s "$PWD/data/itest-tor-moved"')"
    if [ -z "$live" ] || [ -z "$moved" ] || [ "$before" != "$(_proof_served_onions "$live" "${services[@]}")" ]; then
        it_fail "Tor move baseline readable (#2951)" "TOR_DATA_DIR or the served onion addresses do not match .env"
        return 1
    fi
    push_config "$(render_scenario_config "$BASELINE_CONFIG" "tor.data_dir=$moved" "dashboard.data_dir=$(env_on_box DASHBOARD_DATA_DIR)")"
    _proof_pithead tor-move.apply.log apply -y
    assert_rc "apply moves the Tor data folder (#2951)" "$?" 0
    _proof_settle
    after="$(_proof_env_onions "${services[@]}")"
    assert_eq "moved folder: .env holds the addresses Tor serves from it (#2951)" "$after" "$(_proof_served_onions "$moved" "${services[@]}")"
    for s in "${services[@]}"; do
        case " $before" in
        *" $s=$(env_on_box "${s^^}_ONION_ADDRESS") "*) it_fail "moved folder: the $s onion address changes (#2951)" "unchanged" ;;
        *) it_pass "moved folder: the $s onion address changes (#2951)" ;;
        esac
    done
    [[ " ${services[*]} " != *" tari "* ]] || _proof_tari_node_onion "$moved" "moved folder: the running Tari node advertises the new address (#2951)"
    push_config "$BASELINE_CONFIG"
    _proof_pithead tor-move-back.apply.log apply -y
    assert_rc "apply moves the Tor data folder back (#2951)" "$?" 0
    _proof_settle
    assert_eq "old folder: the retained addresses come back (#2951)" "$(_proof_env_onions "${services[@]}")" "$before"
    [[ " ${services[*]} " != *" tari "* ]] || _proof_tari_node_onion "$live" "old folder: the running Tari node advertises the retained address (#2951)"
    assert_eq "TOR_DATA_DIR is the live folder again (#2951)" "$(env_on_box TOR_DATA_DIR)" "$live"
    [ "$(env_on_box TOR_DATA_DIR)" != "$live" ] || rx "sudo rm -rf -- $(quote_arg "$moved")"
    wait_status_ok 240 || it_fail "status OK after the Tor folder round trip (#2951)" "pithead status did not recover"
    [ "$IT_FAIL" -le "$fails_before" ]
}

run_lan_guard_status_proof() {
    local fails_before="$IT_FAIL" profiles key bind port container owner out rc
    if [ "$(rx 'bash -c "source ./pithead && container_engine"')" != docker ]; then
        it_skip_leg "marker repair and degraded start (#5115, #5116)" "the fixture drives the Docker LAN rule" by-design
        return 0
    fi
    profiles="$(env_on_box COMPOSE_PROFILES)"
    if has_compose_profile "$profiles" local_node; then
        key=monero.rpc_lan_access bind=MONERO_RPC_BIND port=18081
    elif has_compose_profile "$profiles" local_tari; then
        key=tari.grpc_lan_access bind=TARI_GRPC_BIND port=18142
    else
        it_skip_leg "marker repair and degraded start (#5115, #5116)" "remote mode: no local node port" by-design
        return 0
    fi
    push_config "$(render_scenario_config "$BASELINE_CONFIG" "$key=true")"
    _proof_pithead lan-status.apply.log apply -y
    assert_rc "apply publishes a LAN node port (#5116)" "$?" 0
    _proof_settle
    container="$(rx "bash -c 'source ./pithead && lan_guard_container $port'")"
    # shellcheck disable=SC2016
    owner="$(rx 'echo "$(id -u):$(id -g)"')"

    _proof_lan_fixture arm
    assert_rc "LAN check held off for the marker fixtures (#5115)" "$?" 0
    rx 'sudo rm -f data/lan-guard/enforced && sudo chown 0:0 data/lan-guard && sudo chmod 755 data/lan-guard'
    assert_rc "root-owned marker directory armed (#5115)" "$?" 0
    _proof_pithead lan-status.repair.log up
    assert_rc "up with a root-owned marker directory succeeds (#5115)" "$?" 0
    assert_eq "...and gives the directory to the runtime user (#5115)" "$(rx 'stat -c %u:%g data/lan-guard')" "$owner"
    assert_eq "...and writes the marker (#5115)" "$(rx 'test -s data/lan-guard/enforced && echo present')" present
    assert_contains "...and keeps the LAN binding (#5115)" "$(rx "docker port $container $port")" "0.0.0.0:$port"

    rx 'sudo rm -f data/lan-guard/enforced && sudo chattr +i data/lan-guard'
    assert_rc "unwritable marker directory armed (#5116)" "$?" 0
    rc=0
    _proof_pithead lan-status.degraded.log up || rc=$?
    out="$(cat "$OUT_DIR/lan-status.degraded.log")"
    assert_rc "up that cannot mark the rule exits 3 (#5116)" "$rc" 3
    assert_contains "...and names the held binding (#5116)" "$out" "requested LAN binding(s) $bind:$port"
    case "$out" in
    *"aborted unexpectedly"*) it_fail "...without the crash message (#5116)" "crash message printed" ;;
    *) it_pass "...without the crash message (#5116)" ;;
    esac
    assert_eq "...with the port published on loopback only (#5116)" "$(rx "docker port $container $port")" "127.0.0.1:$port"

    rx 'sudo chattr -i data/lan-guard'
    assert_rc "marker directory made writable again (#5116)" "$?" 0
    wait_for 750 5 "xmrig-proxy running before the recovery up (#5116)" _pred_proxy_running || true
    _proof_pithead lan-status.recover.log up
    assert_rc "up recovers once the marker directory is writable (#5116)" "$?" 0
    _proof_lan_fixture clear
    assert_rc "marker fixtures removed (#5116)" "$?" 0
    _proof_settle
    push_config "$BASELINE_CONFIG"
    _proof_pithead lan-status.restore.log apply -y
    assert_rc "apply restores the baseline after the LAN proof (#5116)" "$?" 0
    _proof_settle
    wait_status_ok 240 || it_fail "status OK after the LAN proof (#5116)" "pithead status did not recover"
    [ "$IT_FAIL" -le "$fails_before" ]
}

run_onion_lan_proofs() {
    local rc=0
    run_tor_move_proof || rc=1
    run_lan_guard_status_proof || rc=1
    return "$rc"
}
