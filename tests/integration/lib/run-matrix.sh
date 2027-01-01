# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
print_list() {
    echo "Scenarios:"
    local name rest
    while IFS=$'\t' read -r name rest; do
        printf '  %-32s %s\n' "$name" "$rest"
    done < <(scenario_matrix)
    echo ""
    echo "Axis coverage (every value below must appear at least once):"
    axis_coverage | sed 's/^/  /'
}

# --- Target I/O helpers (depend on globals set above) -----------------------
# Write a config.json onto the box from stdin-less arg.
push_config() {
    local json="$1"
    if [ "$IT_MODE" = "local" ]; then
        printf '%s\n' "$json" >"$IT_REMOTE_DIR/config.json"
    else
        printf '%s\n' "$json" | ssh "${IT_SSH_OPTS[@]}" "$IT_SSH_DEST" \
            "cd $(quote_arg "$IT_REMOTE_DIR") && cat > config.json"
    fi
}

env_on_box() { rx "bash -c 'source ./pithead && env_get_file .env \"\$1\"' _ $(quote_arg "$1")"; }

# Services currently running, one per line, sorted. Honours active compose profiles, so
# monerod is absent in remote mode.
running_services() { rx "docker compose ps --services --status running 2>/dev/null | sort"; }

# Two consecutive running samples reject a transient release before a second sync-gate hold.
_pred_mining_probe_running() {
    if rx 'running=$(timeout --kill-after=2 10 docker compose ps --services --status running) && grep -Fxq p2pool <<<"$running" && grep -Fxq xmrig-proxy <<<"$running"'; then
        mining_probe_samples=$((mining_probe_samples + 1))
    else
        mining_probe_samples=0
    fi
    [ "$mining_probe_samples" -ge 2 ]
}

assert_mining_probe_ready() {
    local probe="$1" mining_probe_samples=0
    if wait_for 1500 5 "mining services running before $probe" _pred_mining_probe_running; then
        it_pass "mining services running before $probe"
    else
        it_fail "mining services running before $probe" "both services did not remain running for two consecutive samples within 1500s"
    fi
    # A failed prerequisite never suppresses the caller's fixture assertions.
}

# Print "<state> <health>" for one service, exactly as stack_status reads it: state is the
# container State.Status (running/exited/paused/restarting/…) and health is the healthcheck
# verdict (healthy/unhealthy/starting/none), or "missing none" when absent. The fault-injection
# predicates assert pithead's status verdicts against this.
service_state() {
    rx 'cid=$(docker compose ps -aq '"$1"' 2>/dev/null | head -n1); if [ -z "$cid" ]; then echo "missing none"; else docker inspect --format "{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}" "$cid" 2>/dev/null || echo "unknown none"; fi'
}

# A stable fingerprint of the secrets we must preserve across applies (proxy token + onion
# addresses). Hashed ON THE BOX so the plaintext never crosses the wire or hits a log.
secret_fingerprint() {
    rx "grep -Eq '^(PROXY_AUTH_TOKEN|[A-Z]+_ONION_ADDRESS)=' .env 2>/dev/null && grep -E '^(PROXY_AUTH_TOKEN|[A-Z]+_ONION_ADDRESS)=' .env | sort | sha256sum | cut -d' ' -f1"
}

# --- Preflight --------------------------------------------------------------
preflight() {
    it_log "Connecting to target ($IT_MODE${IT_SSH_DEST:+ $IT_SSH_DEST}) at $IT_REMOTE_DIR …"
    if ! rx "true" >/dev/null 2>&1; then
        it_err "Cannot reach the target. Check --host/--local, --dir, and SSH access."
        exit 1
    fi

    # The stack dir must contain a deployed pithead.
    if ! rx "test -x $IT_PITHEAD" >/dev/null 2>&1; then
        it_err "pithead not found/executable at $IT_REMOTE_DIR/$IT_PITHEAD (set --dir/--pithead)."
        exit 1
    fi
    if ! rx "grep -q '^DEPLOYMENT_COMPLETED=true' .env" >/dev/null 2>&1; then
        it_err "Box is not fully deployed (.env missing DEPLOYMENT_COMPLETED). Run 'pithead setup' there first."
        exit 1
    fi

    # Tools the harness leans on, on the box.
    local tool
    for tool in jq curl docker sha256sum; do
        if ! rx "command -v $tool" >/dev/null 2>&1; then
            it_err "Required tool '$tool' missing on the box."
            exit 1
        fi
    done

    # Start from a clean results dir: a prior run's per-scenario artifacts (e2e.sh preserves
    # results/ across runs) otherwise linger and read as THIS run's state when diagnosing a failure
    # — a stale capture from another branch bit us during the v1.4 gate (#454). Keep the dir itself
    # (callers may have pointed --out at it); wipe its contents.
    mkdir -p "$OUT_DIR"
    find "$OUT_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
    record_manifest

    # Snapshot the baseline so we can restore it and compare secrets later.
    BASELINE_CONFIG="$(rx 'cat config.json')"
    BASELINE_PRUNE="$(env_on_box MONERO_PRUNE)" # 1 = pruned, 0 = full
    # shellcheck disable=SC2034  # shared through the assembled runner scope
    BASELINE_SECRET_FP="$(secret_fingerprint)"
    # The coarse fingerprint proves "unchanged"; it cannot say WHICH category moved. The
    # destructive gates roll back against per-category wallet/proxy/dashboard/RPC/onion
    # fingerprints, so capture them up front whenever a rollback net is armed.
    if [ "$SAFETY_BACKUP" = 1 ]; then
        # shellcheck disable=SC2034 # read by run-safety.sh:safety_restore_exact and live-xvb-support.sh
        BASELINE_EXACT_SECRET_FP="$(upgrade_secret_fingerprints)" || {
            it_err "Could not fingerprint every wallet/proxy/dashboard/RPC/onion secret category."
            exit 1
        }
    fi
    if [ -z "$BASELINE_CONFIG" ]; then
        it_err "Could not read baseline config.json from the box."
        exit 1
    fi
    it_log "Baseline captured (prune=$BASELINE_PRUNE). Original config will be restored at the end."
}

# Record exactly what's under test, so a run is reproducible (#54 manifest).
record_manifest() {
    local f="$OUT_DIR/manifest.txt"
    {
        echo "# Pithead integration run manifest"
        echo "stack_version: $(rx 'cat VERSION 2>/dev/null' | tr -d '\n')"
        echo "git_rev:       $(rx 'git rev-parse --short HEAD 2>/dev/null' | tr -d '\n')"
        echo "target_mode:   $IT_MODE"
        echo "remote_dir:    $IT_REMOTE_DIR"
        echo "expected_workers: $EXPECTED_WORKERS"
        echo ""
        echo "# docker compose images"
        rx "docker compose images 2>/dev/null"
    } | redact >"$f" 2>/dev/null || true
    it_step "wrote run manifest to $f"
}

# --- Scenario execution -----------------------------------------------------
# resolve_overrides (the prerequisite gate that decides whether a scenario can run on this box,
# and never mutates the canonical chain) lives in lib.sh so the self-test can exercise it. It
# reads BASELINE_PRUNE / PRUNED_DATA_DIR / FULL_DATA_DIR / REMOTE_MONERO_HOST and sets the
# globals RESOLVED / SKIP_REASON.

run_scenario() {
    local name="$1" overrides="$2" sync_dir=""
    # shellcheck disable=SC2034  # shared through the assembled runner scope
    IT_CURRENT_SCENARIO="$name"
    echo ""
    it_log "── scenario: ${name} ───────────────────────────────"

    if ! resolve_overrides "$overrides"; then
        it_skip_scenario "$name" "$SKIP_REASON" "$SKIP_CLASS"
        return 0
    fi

    local scenario_base="$BASELINE_CONFIG"
    if [ "$name" = profile-privacy ]; then
        scenario_base=$(printf '%s' "$BASELINE_CONFIG" | jq 'del(.monero.clearnet_initial_sync,.tari.clearnet_initial_sync,.p2pool.clearnet,.network.tor_egress_firewall,.xvb.tor,.tor.auto_heal,.p2pool.stratum_password,.p2pool.stratum_tls,.workers.api_auth,.workers.api_token)')
    fi
    local config
    # shellcheck disable=SC2086  # RESOLVED is a space-separated list of override tokens, on purpose
    config="$(render_scenario_config "$scenario_base" $RESOLVED)"
    if ! printf '%s' "$config" | jq empty 2>/dev/null; then
        it_fail "rendered config is valid JSON" "jq rejected the rendered config"
        return 0
    fi
    local expected_config="$config"
    if [ "$name" = profile-privacy ]; then
        expected_config=$(printf '%s' "$config" | jq '.p2pool.stratum_tls=true | .p2pool.stratum_password="auto"')
    fi
    if [ "$SKIP_MINING_ASSERTS" != 1 ] && [ -n "$(jq_get "$expected_config" '.p2pool.stratum_password // empty')" ]; then
        if [ -n "${RIG_NAME:-}${RIG_HOST:-}" ] ||
            [ "$(jq_get "$config" '.local_miner.enabled == true')" != true ] ||
            ! rx 'source ./pithead >/dev/null && is_appliance' >/dev/null 2>&1; then
            if [ "${CI_RIG_RECOVERY_HOLD:-0}" != 1 ] || [ -z "${IT_BORROW_REARM_REQUEST:-}" ] ||
                [ -z "${IT_BORROW_REARM_ACK:-}" ] || [ -z "${IT_BORROW_REARM_TOKEN:-}" ]; then
                it_fail "authenticated scenario has a reserved miner credential transport" "use the e2e controller with its runner-owned recovery hold; no configuration was changed"
                return 0
            fi
        fi
    fi
    push_config "$config"

    # Hold the two dashboard-writable marker paths as directories for this one scenario. The
    # supervisor cannot commit the transition yet, so the running daemons have time to establish
    # real clearnet peers while the host firewall remains on. Release them immediately after the
    # live egress sample; then the ordinary supervisor performs the automatic transition.
    if [ "$name" = local-pruned-main-clearnet-sync ]; then
        sync_dir="$(env_on_box CLEARNET_STATE_DIR)"
        [ -n "$sync_dir" ] || sync_dir="$IT_REMOTE_DIR/data/clearnet-state"
        if ! rx "mkdir -p $(quote_arg "$sync_dir") && rm -f $(quote_arg "$sync_dir/monero.synced") $(quote_arg "$sync_dir/tari.synced") && mkdir $(quote_arg "$sync_dir/monero.synced") $(quote_arg "$sync_dir/tari.synced")"; then
            it_fail "stage live clearnet sync window (#2678)" "could not reserve the marker paths"
            return 0
        fi
    fi

    it_step "applying config (pithead apply -y)…"
    if ! pithead apply -y >"$OUT_DIR/${name}.apply.log" 2>&1; then
        [ -z "$sync_dir" ] || rx "rmdir $(quote_arg "$sync_dir/monero.synced") $(quote_arg "$sync_dir/tari.synced")" >/dev/null 2>&1
        it_fail "apply succeeded" "see $OUT_DIR/${name}.apply.log"
        capture_artifacts "$name" "$OUT_DIR"
        restore_firewall_after_clearnet "$name" "$config"
        return 0
    fi

    if [ -n "$sync_dir" ]; then
        # The staged directories hold the supervisor, but also (correctly) suppress the firewall
        # exceptions and make the entrypoints start on Tor. Pause the supervisor, clear the staging
        # paths, install the now-authorized exceptions, and restart the nodes before sampling peers.
        if rx 'docker compose pause dashboard'; then
            if rx "rmdir $(quote_arg "$sync_dir/monero.synced") $(quote_arg "$sync_dir/tari.synced")" &&
                rx "sudo -n bash -c 'source ./pithead; apply_tor_egress_firewall refresh'" &&
                rx 'docker compose restart monerod tari'; then
                wait_for 180 5 "clearnet node containers running (#2678)" rx \
                    'docker compose ps --services --status running | grep -Fx monerod && docker compose ps --services --status running | grep -Fx tari' || true
                assert_egress_posture node-sync
                it_pass "release clearnet marker paths for automatic Tor transition (#2678)"
            else
                it_fail "stage live clearnet sync window (#2678)" "firewall refresh or node restart failed"
            fi
            rx 'docker compose unpause dashboard' || it_fail "resume sync supervisor (#2678)" "dashboard stayed paused"
        else
            it_fail "stage live clearnet sync window (#2678)" "could not pause dashboard"
            rx "rmdir $(quote_arg "$sync_dir/monero.synced") $(quote_arg "$sync_dir/tari.synced")" || true
        fi
    fi

    wait_status_ok 240 || true
    wait_monero_synced 120 || true
    reconcile_rig_stratum "$expected_config"
    [ "$SKIP_MINING_ASSERTS" = "1" ] || wait_miner_running 180 || true
    local _pool
    _pool="$(jq_get "$config" '.p2pool.pool')"
    _pool="${_pool:-mini}"
    wait_pool_ready 180 "$(pool_label "$_pool")" || true
    if [ "$name" = local-pruned-main-p2pool-clearnet ]; then
        assert_egress_posture p2pool-choice
    fi
    # End-to-end mining: p2pool's stratum hash counter resets on restart and climbs only once the
    # proxy's upstream reconnects and a share lands — wait for it before asserting hashes>0 (issue #54).
    [ "$SKIP_MINING_ASSERTS" = "1" ] || wait_hashes_flowing 300 || true
    # When Tari is a required sync gate, give it the same treatment as Monero: after a restart it
    # must close its offline gap before the .sync.tari.state assertion, or we'd catch it mid-"loading".
    if [ "$(jq_get "$config" '.dashboard.tari_required')" = "true" ]; then
        wait_tari_synced 300 || true
    fi

    local fails_before="$IT_FAIL"
    assert_scenario "$name" "$expected_config"
    if [ "$name" = local-pruned-main-p2pool-clearnet ]; then
        push_config "$(printf '%s' "$config" | jq '.p2pool.clearnet = false')"
        if pithead apply -y >"$OUT_DIR/${name}.tor.apply.log" 2>&1 &&
            rx "sudo -n bash -c 'source ./pithead; tor_egress_enforced'"; then
            it_pass "turning P2Pool clearnet off removes its live firewall exemption (#2790)"
            wait_pool_ready 180 "$(pool_label "$_pool")" || true
            assert_egress_posture
        else
            it_fail "turning P2Pool clearnet off removes its live firewall exemption (#2790)" "apply or live readback failed"
        fi
    fi
    if [ "$name" = local-pruned-main-payout-pairs ]; then
        if rx 'timeout 3600 bash tests/integration/payout-pairs/run.sh' >"$OUT_DIR/payout-pairs.log" 2>&1; then
            it_pass "isolated payout pair apply, near-tip scan, card recovery and retained-wallet revert (#3096)"
        else
            it_fail "isolated payout pair apply, near-tip scan, card recovery and retained-wallet revert (#3096)" "see payout-pairs.log"
        fi
    fi
    if [ "$name" = profile-privacy ]; then
        if rx 'timeout 1000 python3 tests/integration/profile-peering.py' >"$OUT_DIR/profile-peering.log" 2>&1; then
            it_pass "Privacy inbound/outbound onion peering and direct/non-Tor bridge refusal"
        else
            it_fail "Privacy inbound/outbound onion peering and direct/non-Tor bridge refusal" "see profile-peering.log"
        fi
    fi
    [ "$IT_FAIL" -gt "$fails_before" ] && capture_artifacts "$name" "$OUT_DIR"
    restore_firewall_after_clearnet "$name" "$config"
    return 0
}

reconcile_rig_stratum() {
    [ "$SKIP_MINING_ASSERTS" != "1" ] && [ -n "${RIG_NAME:-}" ] && [ "${CI_RIG_RECOVERY_HOLD:-0}" = 1 ] || return 0
    if printf '%s' "$1" | jq -e '.p2pool.stratum_password | strings | length > 0' >/dev/null 2>&1; then
        RIG_STRATUM_ROTATED=1
        wait_borrow_rearm rotate-stratum
    elif [ "${RIG_STRATUM_ROTATED:-0}" = 1 ]; then
        wait_borrow_rearm restore-stratum && RIG_STRATUM_ROTATED=0
    fi
}

finish_scenario_stratum() {
    [ "${RIG_STRATUM_ROTATED:-0}" = 1 ] || return 0
    local log="$OUT_DIR/scenario-baseline.apply.log" reason=""
    it_step "re-applying the baseline config so later phases start with a matching proxy and miner (#4371)…"
    if ! push_config "$BASELINE_CONFIG"; then
        reason="could not write the baseline config.json; nothing was applied"
    elif ! pithead apply -y >"$log" 2>&1; then
        reason="see $log"
    elif ! wait_status_ok 240; then
        reason="pithead status did not return to OK within 240s"
    fi
    [ -z "$reason" ] || it_fail "baseline re-applied after the scenarios" "$reason"
    wait_borrow_rearm restore-stratum || return 1
    RIG_STRATUM_ROTATED=0
    [ -z "$reason" ] && reconcile_rig_stratum "$BASELINE_CONFIG"
}

clearnet_flag_effective() {
    [ "$(jq_get "$1" ".$2.clearnet_initial_sync")" = "true" ] && echo true || echo false
}

# A legacy firewall-off clearnet scenario still restores the firewall before leaving the bench.
# Keep the flags and spent markers during that restore; the default-on sync scenario does not
# enter this helper. Every other config is left alone.
restore_firewall_after_clearnet() { # <name> <config>
    local name="$1" config="$2" sdir chain had=""
    [ "$(jq_get "$config" '.network.tor_egress_firewall')" = "false" ] || return 0
    [ "$(jq_get "$config" '.monero.clearnet_initial_sync')" = "true" ] ||
        [ "$(jq_get "$config" '.tari.clearnet_initial_sync')" = "true" ] || return 0
    # Only a marker that existed before this apply can prove it survives it; a missing one is the
    # transition row's failure, reported there once.
    sdir="$(env_on_box CLEARNET_STATE_DIR)"
    [ -n "$sdir" ] || sdir="$IT_REMOTE_DIR/data/clearnet-state"
    for chain in monero tari; do
        [ "$(jq_get "$config" ".$chain.clearnet_initial_sync")" = "true" ] || continue
        rx "test -f $(quote_arg "$sdir/$chain.synced")" && had="$had $chain"
    done
    it_step "turning the egress firewall back on after the clearnet sync (#2649)…"
    push_config "$(printf '%s' "$config" | jq '.network.tor_egress_firewall = true')"
    if ! pithead apply -y >"$OUT_DIR/${name}.firewall-on.apply.log" 2>&1; then
        it_fail "egress firewall back on after the clearnet sync (#2649)" "apply failed; see $OUT_DIR/${name}.firewall-on.apply.log"
        capture_artifacts "${name}-firewall-on" "$OUT_DIR"
        return 0
    fi
    wait_status_ok 240 || true
    assert_contains "egress firewall back on after the clearnet sync (#2649)" "$(pithead doctor 2>&1)" "egress firewall is installed"
    assert_eq "firewall on: monero clearnet flag retained (#2678)" "$(env_on_box MONERO_CLEARNET_SYNC)" "true"
    assert_eq "firewall on: tari clearnet flag retained (#2678)" "$(env_on_box TARI_CLEARNET_SYNC)" "true"
    for chain in $had; do
        if rx "test -f $(quote_arg "$sdir/$chain.synced")"; then
            it_pass "firewall on: the completed $chain clearnet sync stays spent (#234/#2649)"
        else
            it_fail "firewall on: the completed $chain clearnet sync stays spent (#234/#2649)" "$chain.synced marker removed by the firewall-on apply"
        fi
    done
}

# The read-only assertion battery (infrastructure-level). Asserts the live running state of
# the stack for a given config WITHOUT changing anything — so it backs both a post-apply
# scenario check and the non-destructive `--check` mode. Calibrated against real hardware:
# monerod's own RPC sync flag is authoritative for "caught up", and (for a local node) the
# dashboard's sync panel is polled to "done" before snapshotting — it reads "loading" until its
# first poll lands after a restart. proxy_workers signals mining liveness (stratum.conns can read 0).
