# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
# Block only the dashboard's SOCKS dial in its network namespace: Tor and mining onion peers stay connected.
# Blocking Tor's relay port 443 would also disrupt onions and would not selectively fault HTTPS
# inside Tor's encrypted relay traffic. Same-bridge traffic bypasses the host OUTPUT hook. The
# host egress firewall stays enabled throughout.
tor_probe_ns_ipt() { # <iptables args...>
    rx "p=\$(docker inspect -f '{{.State.Pid}}' dashboard 2>/dev/null); [ \"\${p:-0}\" -gt 0 ] && sudo -n nsenter -t \"\$p\" -n iptables $*" 2>/dev/null
}

_tor_probe_mining_sample() {
    local state accepted workers
    state=$(api_state) || return 1
    accepted=$(jq_get "$state" '.proxy_summary.accepted | gsub(","; "") | tonumber')
    workers=$(jq_get "$state" '.proxy_workers')
    [ -n "$accepted" ] && [ "${workers:-0}" -ge "${EXPECTED_WORKERS:-1}" ] 2>/dev/null || return 1
    printf '%s\n' "$accepted"
}

_tor_probe_witness_latch() {
    TOR_PROBE_LAST=$(_tor_probe_mining_sample)
}

_tor_probe_record_witness() {
    local state
    mkdir -p "$OUT_DIR"
    {
        printf '%s\n' "$1"
        if state=$(api_state 2>/dev/null); then
            printf '%s' "$state" | jq -c '{proxy_workers, proxy_summary, stratum, workers: [.workers[]? | {name, status, uptime, accepted}]}' 2>/dev/null || echo 'api_state unparsable'
        else
            echo 'api_state unavailable'
        fi
    } >>"$OUT_DIR/tor-probe-witness.log"
}

fault_tor_probe_egress() {
    local prefix epoch tor_before monero_before last now logs i rc=0 rule last_progress=0 mining_failure=
    if [ "${SKIP_MINING_ASSERTS:-0}" = "1" ]; then
        it_skip_leg "Tor clearnet probe fault" "no miner attached to this box (--no-mining-asserts)" by-design
        return
    fi
    if [ "$(env_on_box TOR_EGRESS_FIREWALL)" = false ]; then
        it_fail "Tor probe fault requires the egress firewall" "network.tor_egress_firewall=false"
        return
    fi
    fault_rules_clear_all
    tor_newnym_budget_reset
    if ! wait_for 180 10 "proxy workers online for Tor fault" _tor_probe_mining_sample >/dev/null; then
        _tor_probe_record_witness "before-fault"
        it_fail "Tor probe fault has a live mining witness" "proxy shares or workers unavailable"
        return
    fi
    if has_compose_profile "$(env_on_box COMPOSE_PROFILES)" local_node &&
        ! wait_for 600 15 "Monero outgoing peers before Tor fault" _pred_monero_has_peers; then
        it_fail "Tor probe fault starts with Tor carrying peer traffic" "monerod has no outgoing peers before the fault; Tor is not building circuits"
        return
    fi
    if rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && tor_recovery_state_saturated \"\$dir/state\""' >/dev/null 2>&1; then
        it_fail "Tor circuit history is ordinary before the fault" "saturated signature already present (CircuitBuildAbandonedCount and TotalBuildTimes at 1000, no CircuitBuildTimeBin); earlier faults in this run left it so"
    else
        pithead tor-recover check >/dev/null 2>&1 || rc=$?
        assert_ne "ordinary Tor state refused by read-only recovery check" "$rc" "0"
    fi
    rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && sudo grep -q . \"\$dir/state\" && tor_recovery_identities \"\$dir\" >/dev/null"' >/dev/null 2>&1
    assert_rc "read-only recovery can inspect the live Tor state and onion identities" "$?" "0"
    rx 'bash -c "source ./pithead && tor_egress_enforced"' >/dev/null 2>&1
    assert_rc "Tor-egress firewall remains enforced before fault" "$?" "0"
    if ! push_config "$(printf '%s' "$BASELINE_CONFIG" | jq '.tor.auto_heal=true')" ||
        ! pithead apply -y >/dev/null 2>&1 || ! wait_status_ok 240; then
        it_fail "Tor probe fault enabled opt-in recovery" "apply or health failed"
        return
    fi
    prefix=$(env_on_box NETWORK_PREFIX)
    tor_before=$(rx "docker inspect tor --format '{{.State.StartedAt}}'")
    monero_before=$(rx "docker inspect monerod --format '{{.State.StartedAt}}'")
    epoch=$(rx 'date +%s')
    if ! wait_for 60 10 "proxy workers online after apply" _tor_probe_witness_latch >/dev/null; then
        _tor_probe_record_witness "after-apply"
        it_fail "Tor probe fault has a live mining witness" "proxy shares or workers unavailable"
        return
    fi
    last=$TOR_PROBE_LAST
    rule="-d ${prefix}.25 -p tcp --dport 9050 -m comment --comment pithead-e2e-fault-tor-probe -j DROP"
    fault_rules_trap_arm
    if ! tor_probe_ns_ipt "-I OUTPUT $rule" >/dev/null ||
        ! tor_probe_ns_ipt "-C OUTPUT $rule" >/dev/null; then
        it_fail "Tor probe fault installed the dashboard namespace rule" "iptables rule absent"
        tor_probe_ns_ipt "-D OUTPUT $rule" >/dev/null 2>&1 || true
        fault_rules_trap_disarm
        return
    fi
    it_pass "Tor probe fault blocks dashboard SOCKS traffic in its OUTPUT chain"
    it_step "fault: dashboard Tor SOCKS requests fail while mining onions stay connected…"
    for ((i = 0; i < 25; i++)); do
        sleep 60
        now=$(_tor_probe_mining_sample) || now=
        if [ -z "$now" ]; then
            mining_failure=${mining_failure:-"sample $i had no live proxy worker or accepted-share counter"}
        elif [ "$now" -lt "$last" ]; then
            mining_failure=${mining_failure:-"sample $i reset the proxy accepted-share counter"}
        elif [ "$now" -gt "$last" ]; then
            last=$now
            last_progress=$((i + 1))
        elif [ "$((i + 1 - last_progress))" -ge 5 ]; then
            mining_failure=${mining_failure:-"no accepted share in five minutes by sample $i"}
        fi
    done
    if [ -n "$mining_failure" ]; then
        logs=$(rx "docker logs --since $epoch dashboard 2>&1 | grep -m1 -E 'Mining work is not valid|xmrig-proxy was already stopped'")
        it_fail "proxy mining continued during Tor clearnet fault" "$mining_failure${logs:+; dashboard: $logs}"
    else
        it_pass "proxy mining continued during Tor clearnet fault"
    fi
    assert_eq "Tor stayed running during circuit refresh" "$(rx "docker inspect tor --format '{{.State.StartedAt}}'")" "$tor_before"
    assert_eq "Monero was not restarted for circuit refresh" "$(rx "docker inspect monerod --format '{{.State.StartedAt}}'")" "$monero_before"
    logs=$(rx "docker logs --since $epoch dashboard 2>&1")
    assert_contains "Tor outage logged two targets and a NEWNYM step" "$logs" "Requesting NEWNYM"
    assert_contains "Tor outage logged corroborating target" "$logs" "cloudflare.com"
    if [ "$(tor_probe_ns_ipt '-L OUTPUT -v -n -x' | awk '/pithead-e2e-fault-tor-probe/ {n += $1} END {print n + 0}')" -gt 0 ]; then
        it_pass "Tor probe fault dropped live dashboard SOCKS packets"
    else
        it_fail "Tor probe fault dropped live dashboard SOCKS packets" "the rule saw no traffic"
    fi
    tor_probe_ns_ipt "-D OUTPUT $rule" >/dev/null 2>&1 || true
    fault_rules_trap_disarm
    rx 'bash -c "source ./pithead && tor_egress_enforced"' >/dev/null 2>&1
    assert_rc "Tor-egress firewall remains enforced after fault" "$?" "0"
    if wait_for 900 30 "Tor egress recovered after circuit refresh" \
        _tor_probe_recovered "$epoch"; then
        it_pass "Tor egress recovery names the preceding step"
    else
        logs=$(rx "docker logs --since $epoch dashboard 2>&1 | grep -E 'NEWNYM|STILL broken|Tor clearnet egress' | tail -n 3")
        it_fail "Tor egress recovery names the preceding step" "no corroborated recovery log${logs:+; last dashboard Tor lines: $logs}"
    fi
    push_config "$BASELINE_CONFIG" && pithead apply -y >/dev/null 2>&1 ||
        it_fail "Tor probe fault restored baseline config" "baseline apply failed"
}

_tor_probe_recovered() { # <epoch>
    rx "docker logs --since $1 dashboard 2>&1" | grep -q 'Tor clearnet egress recovered following NEWNYM:'
}

tor_newnym_budget_reset() {
    rx "sudo -n rm -f $(quote_arg "$(env_on_box CONTROL_DIR)")/tor-newnym-budget" >/dev/null 2>&1 || true
}

fault_tor_newnym_exhausted() {
    local epoch control reply identities after snippet recovered=0
    fault_rules_clear_all
    if ! push_config "$(printf '%s' "$BASELINE_CONFIG" | jq '.tor.auto_heal=true')" ||
        ! pithead apply -y >/dev/null 2>&1 || ! wait_status_ok 240; then
        it_fail "Tor NEWNYM-exhausted fault enabled opt-in recovery" "apply or health failed"
        return
    fi
    control=$(env_on_box CONTROL_DIR)
    identities=$(rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && tor_recovery_identities \"\$dir\""' 2>/dev/null)
    if [ -n "$identities" ]; then
        it_pass "Tor onion identities are readable before the NEWNYM-exhausted fault"
    else
        it_fail "Tor onion identities are readable before the NEWNYM-exhausted fault" "no identity hashes"
        return
    fi
    snippet="printf '%s 2\\n' \"\$(date +%s)\" >$(quote_arg "$control")/tor-newnym-budget"
    rx "sudo -n sh -c $(quote_arg "$snippet")" >/dev/null 2>&1
    assert_rc "host NEWNYM budget is spent before the fault" "$?" "0"
    epoch=$(rx 'date +%s')
    snippet='cookie=$(xxd -p -c 256 /var/lib/tor/control_auth_cookie)
printf "AUTHENTICATE %s\r\nSETCONF DisableNetwork=1\r\nQUIT\r\n" "$cookie" | nc -w 3 127.0.0.1 9051'
    reply=$(rx "docker exec tor sh -c $(quote_arg "$snippet")" 2>/dev/null | tr -d '\r') || reply=
    assert_eq "Tor network is black-holed through the control port" "$(printf '%s\n' "$reply" | grep -c '^250 OK$')" "2"
    it_step "fault: Tor network disabled with the host NEWNYM budget spent; waiting for the unattended ladder…"
    if wait_for 6000 60 "Tor egress recovered through the host state reset" _tor_newnym_exhausted_recovered "$epoch"; then
        recovered=1
        it_pass "Tor egress recovered unattended after a rejected NEWNYM"
    else
        it_fail "Tor egress recovered unattended after a rejected NEWNYM" "no recovery log within the bounded window"
        rx "docker compose restart tor" >/dev/null 2>&1 || true
    fi
    if [ "$recovered" = 1 ]; then
        assert_contains "rejected NEWNYM advanced the ladder" "$(rx "docker logs --since $epoch dashboard 2>&1")" "was not confirmed by the host control runner (rejected"
        assert_contains "state reset ran without a saturated history" "$(rx "docker logs --since $epoch dashboard 2>&1")" "reset circuit state and guards through tor-recover"
        after=$(rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && tor_recovery_identities \"\$dir\""' 2>/dev/null)
        assert_eq "Tor onion identities survived the reset" "$after" "$identities"
    fi
    tor_newnym_budget_reset
    push_config "$BASELINE_CONFIG" && pithead apply -y >/dev/null 2>&1 ||
        it_fail "Tor NEWNYM-exhausted fault restored baseline config" "baseline apply failed"
}

_tor_newnym_exhausted_recovered() {
    rx "docker logs --since $1 dashboard 2>&1" | grep -q 'Tor clearnet egress recovered following'
}

tor_recovery_lock_snapshot_snippet() {
    cat <<'SNAPSHOT'
set -o pipefail
source ./pithead >/dev/null 2>&1 || exit 1
path=$(mutation_lock_path)
record=$(head -c 256 "$path" 2>/dev/null) || record=
if [[ "$record" =~ ^pid=([0-9]+)\ verb=([a-z-]+)\ since=([0-9TZ:-]+)$ ]]; then
    pid=${BASH_REMATCH[1]} verb=${BASH_REMATCH[2]} since=${BASH_REMATCH[3]}
    case "$verb" in
    up | down | restart | setup | apply | egress-sync | tor-recover | tor-history | tor-newnym | backup | restore | upgrade | reset-dashboard | config-reset | factory-reset | firstboot-install | uninstall | os-update | rotate-secrets) ;;
    *) verb=unknown ;;
    esac
    printf 'lock-record: pid=%s verb=%s since=%s\n' "$pid" "$verb" "$since"
else
    printf '%s\n' 'lock-record: unrecorded'
fi
if ! sudo -n lslocks --notruncate --json --output PID,TYPE,MODE,PATH 2>/dev/null |
    jq -r --arg path "$path" '[.locks[] | select(.path == $path and .type == "FLOCK") |
        select((.pid | type) == "number" and .pid > 0) |
        select(.mode == "WRITE" or .mode == "READ")][:16] |
        if length == 0 then "kernel-lock: none-observed"
        else .[] | "kernel-lock: pid=\(.pid) mode=\(.mode)" end'; then
    printf '%s\n' 'kernel-lock: unavailable'
fi
SNAPSHOT
}

tor_recovery_probe_now_s() {
    python3 -c 'import time; print(int(time.monotonic()))'
}

tor_recovery_healthy_probe() {
    local output='' rc=0 started elapsed attempt=0 snapshot remaining status
    local budget="${TOR_RECOVERY_PROBE_BUDGET:-150}"
    local probe_command="${IT_PITHEAD:-./pithead}" IT_PITHEAD
    : >"$OUT_DIR/tor-recovery-admission.log"
    rx 'bash -c "source ./pithead && tor_egress_enforced"' >/dev/null 2>&1
    assert_rc "Tor recovery lifecycle proof keeps the egress firewall enforced" "$?" "0"
    rx 'docker exec tor test -x /usr/local/bin/tor-recovery-diagnose.sh' >/dev/null 2>&1
    assert_rc "Tor image carries the authenticated recovery diagnostic" "$?" "0"
    rx 'docker exec tor /usr/local/bin/tor-recovery-diagnose.sh' >/dev/null 2>&1
    assert_rc "healthy Tor refuses bootstrap-stall recovery diagnosis" "$?" "1"
    started=$(tor_recovery_probe_now_s)
    while :; do
        elapsed=$(($(tor_recovery_probe_now_s) - started))
        remaining=$((budget - elapsed))
        [ "$remaining" -gt 0 ] || break
        IT_PITHEAD="timeout --kill-after=2 $remaining $probe_command"
        rc=0
        attempt=$((attempt + 1))
        output=$(pithead tor-recover check 2>&1) || rc=$?
        elapsed=$(($(tor_recovery_probe_now_s) - started))
        printf 'probe: attempt=%s elapsed_s=%s rc=%s\n' "$attempt" "$elapsed" "$rc" >>"$OUT_DIR/tor-recovery-admission.log"
        if [ "$rc" -eq 1 ] && [[ "$output" == *'Tor recovery refused: circuit history is not saturated.'* ]]; then break; fi
        snapshot=$(rx "timeout --kill-after=1 5 bash -c $(quote_arg "$(tor_recovery_lock_snapshot_snippet)")" 2>/dev/null) || snapshot='kernel-lock: unavailable'
        printf '%s\n' "$snapshot" | grep -E '^(lock-record: (unrecorded|pid=[0-9]+ verb=(up|down|restart|setup|apply|egress-sync|tor-recover|tor-history|tor-newnym|backup|restore|upgrade|reset-dashboard|config-reset|factory-reset|firstboot-install|uninstall|os-update|rotate-secrets|unknown) since=[0-9TZ:-]+)|kernel-lock: (none-observed|unavailable|pid=[0-9]+ mode=(WRITE|READ)))$' |
            head -n 17 >>"$OUT_DIR/tor-recovery-admission.log"
        [ "$rc" -eq 75 ] || break
        elapsed=$(($(tor_recovery_probe_now_s) - started))
        [ "$elapsed" -lt "$budget" ] || break
        sleep 2
    done
    printf 'admission: elapsed_s=%s rc=%s\n' "$(($(tor_recovery_probe_now_s) - started))" "$rc" >>"$OUT_DIR/tor-recovery-admission.log"
    if [ "$rc" -ne 1 ] || [[ "$output" != *'Tor recovery refused: circuit history is not saturated.'* ]]; then
        status=$(rx 'timeout --kill-after=1 10 docker exec tor /usr/local/bin/tor-control-signal.sh STATUS' 2>&1 | head -c 512 | tr -c '[:print:]\n' '?')
        [ -n "$status" ] || status=unavailable
        printf 'tor-status: %s\n' "${status//$'\n'/ }" >>"$OUT_DIR/tor-recovery-admission.log"
    fi
    assert_rc "healthy Tor recovery check exits 1 (#3262)" "$rc" "1"
    assert_contains "healthy Tor recovery check names its guard (#3262)" "$output" "Tor recovery refused: circuit history is not saturated."
    if [[ "$output" = *"aborted unexpectedly"* || "$output" = *"bash -x"* ]]; then
        it_fail "healthy Tor recovery refusal omits unexpected-abort advice (#3262)" "$output"
    else
        it_pass "healthy Tor recovery refusal omits unexpected-abort advice (#3262)"
    fi
    tor_state_write_probe
}

tor_state_write_probe() {
    local samples writes seconds="${TOR_STATE_WRITE_PROBE_SECONDS:-30}"
    samples=$(rx "timeout --kill-after=2 $((seconds + 15)) docker exec tor sh -c 'i=0; while [ \$i -lt $seconds ]; do stat -c \"%i %y\" /var/lib/tor/state || echo missing; sleep 1; i=\$((i + 1)); done'" 2>/dev/null) || samples=
    printf '%s\n' "$samples" >"$OUT_DIR/tor-state-writes.log"
    if [ "$(printf '%s\n' "$samples" | grep -cE '^[0-9]+ [0-9]{4}-')" != "$seconds" ]; then
        it_fail "Tor state file sampled once a second for ${seconds}s (#4445)" "$(printf '%s\n' "$samples" | grep -c .) readable samples"
        return 0
    fi
    it_pass "Tor state file sampled once a second for ${seconds}s (#4445)"
    writes=$(printf '%s\n' "$samples" | awk 'NR > 1 && $0 != prev { n++ } { prev = $0 } END { print n + 0 }')
    it_log "Tor state file writes in ${seconds}s: $writes"
    printf 'writes: %s in %ss\n' "$writes" "$seconds" >>"$OUT_DIR/tor-state-writes.log"
    if [ "$writes" -le 1 ]; then
        it_pass "Tor writes its state file at most once in ${seconds}s (#4445)"
    else
        it_fail "Tor writes its state file at most once in ${seconds}s (#4445)" "$writes writes"
    fi
}

_pred_tor_bootstrapped() { rx 'docker exec tor /usr/local/bin/tor-healthcheck.sh' >/dev/null 2>&1; }

_tor_cache_backdate() {
    rx "sudo -n touch -d @\$((\$(date +%s) - 50000)) $(quote_arg "$1/cached-microdesc-consensus")" >/dev/null 2>&1
}

fault_tor_stale_consensus() {
    local dir stamp saved epoch identities after age snippet control backups id status new
    dir=$(rx 'bash -c "source ./pithead; tor_recovery_mount"' 2>/dev/null)
    identities=$(rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && tor_recovery_identities \"\$dir\""' 2>/dev/null)
    if [ -z "$dir" ] || [ -z "$identities" ]; then
        it_fail "Tor data mount and onion identities resolve for the stale-consensus fault" "dir=[$dir]"
        return
    fi
    stamp="$(env_on_box CONTROL_DIR)/tor-recovery-at"
    saved=$(rx "sudo -n cat $(quote_arg "$stamp") 2>/dev/null")
    it_step "fault: backdate Tor's cached consensus past 12 hours and restart Tor…"
    rx "sudo -n rm -rf $(quote_arg "$dir/stale-directory-cache")" >/dev/null 2>&1
    _tor_cache_backdate "$dir"
    assert_rc "cached consensus backdated past the stale threshold" "$?" "0"
    epoch=$(rx 'date +%s')
    rx "docker compose restart tor" >/dev/null 2>&1
    assert_contains "Tor entrypoint moved the stale directory cache aside at start" "$(rx "docker logs --since $epoch tor 2>&1")" "moved aside"
    rx "sudo -n test -f $(quote_arg "$dir/stale-directory-cache/cached-microdesc-consensus")" >/dev/null 2>&1
    assert_rc "stale consensus sits in stale-directory-cache" "$?" "0"
    if wait_for 300 5 "Tor bootstrapped after the start-time move" _pred_tor_bootstrapped; then
        it_pass "Tor bootstraps to 100% after the start-time cache move"
    else
        it_fail "Tor bootstraps to 100% after the start-time cache move" "healthcheck never reported bootstrap done"
    fi
    it_step "fault: backdate the consensus again and request tor-recover through the host control runner…"
    if ! push_config "$(printf '%s' "$BASELINE_CONFIG" | jq '.tor.auto_heal=true')" ||
        ! pithead apply -y >/dev/null 2>&1 || ! wait_status_ok 240; then
        it_fail "stale-consensus fault enabled opt-in recovery" "apply or health failed"
    fi
    control=$(env_on_box CONTROL_DIR)
    snippet="ls -d $(quote_arg "$dir")/directory-cache.backup.* 2>/dev/null | sort"
    backups=$(rx "sudo -n sh -c $(quote_arg "$snippet")" 2>/dev/null)
    rx "sudo -n rm -f $(quote_arg "$stamp")" >/dev/null 2>&1
    _tor_cache_backdate "$dir"
    id=$(_uuid4)
    _spool_write "$control/requests/$id.json" "$(jq -nc --arg id "$id" '{id:$id,action:"tor-recover",actor:"tor-heal"}')"
    status=$(_wait_control_status "$control" "$id" "" 900 || echo timeout)
    assert_eq "host control runner applies tor-recover for a stale consensus" "$status" "applied"
    [ "$status" = applied ] || rx "jq -r '.error // empty' $(quote_arg "$control/results/$id.json") 2>/dev/null | tail -n 5" >>"$OUT_DIR/tor-stale-consensus.log" 2>&1
    new=$(rx "sudo -n sh -c $(quote_arg "$snippet")" 2>/dev/null | grep -vxF -e "${backups:-@none@}" | head -n 1)
    if [ -n "$new" ] && rx "sudo -n test -f $(quote_arg "$new/cached-microdesc-consensus")" >/dev/null 2>&1; then
        it_pass "tor-recover moved the stale consensus into a new directory-cache backup"
    else
        it_fail "tor-recover moved the stale consensus into a new directory-cache backup" "new backup [$new]"
    fi
    if wait_for 300 5 "Tor bootstrapped after tor-recover apply" _pred_tor_bootstrapped; then
        it_pass "Tor bootstraps to 100% after the stale-consensus reset"
    else
        it_fail "Tor bootstraps to 100% after the stale-consensus reset" "healthcheck never reported bootstrap done"
    fi
    age=$(rx "bash -c $(quote_arg "source ./pithead; tor_recovery_consensus_age $(quote_arg "$dir")")" 2>/dev/null)
    if [ -n "$age" ] && [ "$age" -lt 3600 ] 2>/dev/null; then
        it_pass "Tor fetched a fresh consensus after the reset"
    else
        it_fail "Tor fetched a fresh consensus after the reset" "consensus age [$age]"
    fi
    after=$(rx 'bash -c "source ./pithead; dir=\$(tor_recovery_mount) && tor_recovery_identities \"\$dir\""' 2>/dev/null)
    assert_eq "Tor onion identities survived the stale-consensus reset" "$after" "$identities"
    if [ -n "$saved" ]; then
        rx "printf '%s\n' $(quote_arg "$saved") | sudo -n tee $(quote_arg "$stamp") >/dev/null" >/dev/null 2>&1
    else
        rx "sudo -n rm -f $(quote_arg "$stamp")" >/dev/null 2>&1
    fi
    rx "sudo -n rm -rf $(quote_arg "$dir/stale-directory-cache")" >/dev/null 2>&1
    push_config "$BASELINE_CONFIG" && pithead apply -y >/dev/null 2>&1 ||
        it_fail "stale-consensus fault restored baseline config" "baseline apply failed"
}
