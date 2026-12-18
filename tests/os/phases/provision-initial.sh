# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
: "${OS_RUN_SUITE:?source via the suite runner}"
source "$SCRIPT_DIR/miner-connection-leg.sh" || return $?
# The provision leg proper, plus the one assertion that must survive its aborts.
# #2059: the Tor-only egress ENFORCEMENT backstop used to be the last ~55 lines of the body below,
# downstream of a dozen `return 1` aborts on unrelated liveness legs. Every battery to date aborted
# upstream of it, so the repo's only proof that the kernel enforces Tor-only egress never ran —
# silently, while the battery reported on everything it did reach, and a fail-open appliance shipped
# green. It now runs on EVERY path and says out loud when it could not be exercised. The body's rc
# is preserved, so an abort still stops the reboot and migration legs exactly as before.
_phase_provision_initial() {
    local rc=0
    _phase_provision_initial_body || rc=$?
    phase_provision_egress_backstop "$rc"
    phase_provision_monero_rpc
    # Same placement and the same reason as the backstop above (#2059), learned the same way: this
    # leg first ran inside the body, downstream of the hostname and approval legs, and #2060's
    # known mDNS failures left the dashboard unreadable — so it reported its own precondition
    # failure as if day-two tari switching were broken. Out here it runs on every path and, when
    # the phase is already red, says it was NOT EXERCISED instead of blaming the wrong subject.
    phase_provision_tari_mode_switch "$pv_user" "$pv_pass" "$rc"
    # After the switch leg restores tari.mode, and before the LAN guard recreates the nodes (#2731).
    phase_provision_tari_wallet "$rc"
    # Last, and on every path like the two above: it recreates the node containers (#2616).
    phase_provision_lan_guard "$rc"
    return "$rc"
}

_phase_provision_initial_body() {
    info "phase: provision (wizard HTTP submit -> setup -> stack containers up)"

    img=$(_build_image v1) || {
        bad "image build failed (/tmp/os-fault-build.log)"
        return 1
    }
    _vm_boot_disk "$img" && _wait_ssh 240 || {
        bad "guest never answered SSH (ip: ${ip:-none})"
        return 1
    }
    ok "image boots ($ip)"

    # The wizard's one-time token, exactly where a human gets it: the console.
    tries=0
    token=""
    while [ -z "$token" ] && [ "$tries" -lt 40 ]; do
        token=$(tr -d '\r' <"$SERIAL" | grep -oE 'pit-[A-Z0-9]{6}' | tail -1)
        [ -n "$token" ] || sleep 3
        tries=$((tries + 1))
    done
    [ -n "$token" ] || {
        bad "no one-time token ever appeared on the console"
        return 1
    }
    ok "one-time token read from the console ($token)"
    _wait_setup_page 120 || {
        bad "wizard gate never served"
        return 1
    }
    phase_wizard_redirect
    stage_dashboard_exposure_addresses || return 1

    jar=$(mktemp)
    # https, and PROVE the cookie landed: auth against :80 once hit the TLS redirect, whose 301
    # carries no cookie — curl -f called that success, the jar stayed empty, and the unauthenticated
    # submit's redirect ALSO read as success. Status codes and the jar are asserted, not inferred.
    curl -fsSk -c "$jar" -d "token=$token" "https://$ip/auth" -o /dev/null 2>/dev/null || {
        bad "token was not accepted"
        rm -f "$jar"
        return 1
    }
    grep -q "wizard_session" "$jar" || {
        bad "auth returned no session cookie — the submit below would be silently unauthenticated"
        rm -f "$jar"
        return 1
    }
    provision_node_preflight "$ip" "$jar" unreachable.invalid dns \
        "The node name did not resolve to an address." "the unreachable Tari consumer" || {
        rm -f "$jar"
        return 1
    }
    provision_node_preflight "$ip" "$jar" 127.0.0.1 address container "a loopback Tari endpoint" || {
        rm -f "$jar"
        return 1
    }
    provision_node_preflight_accepts_reserved_name "$ip" "$jar" || {
        rm -f "$jar"
        return 1
    }
    provision_setup_failure_recovery "$ip" "$jar" "$token" || {
        rm -f "$jar"
        return 1
    }
    scode=$(provision_browser_submit "$ip" "$jar")
    [ "$scode" = "200" ] || {
        bad "config submit did not return 200 (got ${scode:-none} — a 30x means the session was not accepted)"
        rm -f "$jar"
        return 1
    }
    # The jar lives on: the handoff below is authenticated too (deleting it here once made the poll silently unauthenticated).
    ok "config submitted through the wizard"
    # The credentials handoff: the host publishes the generated login and HOLDS provisioning until
    # it is acknowledged (the page goes dark after). The login is kept for the OS-update check below.
    local handoff_body="" page_err=""
    tries=0
    while [ "$tries" -lt 24 ]; do
        handoff_body=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/handoff" 2>/dev/null)
        if printf '%s' "$handoff_body" | grep -q '"password"'; then
            ok "generated credentials published to the page"
            break
        fi
        page_err=$(provision_page_error "$ip" "$jar")
        [ -z "$page_err" ] || break # the host refused: say what it said, not that it timed out
        sleep 5
        tries=$((tries + 1))
    done
    [ "$tries" -lt 24 ] && [ -z "$page_err" ] || {
        bad "no credentials handoff appeared on the page${page_err:+ — the page says: $page_err}"
        rm -f "$jar"
        return 1
    }
    if printf '%s' "$handoff_body" | jq -r '.password // ""' | grep -qE '^[A-Za-z0-9]{32}$'; then
        ok "the card carries a generated 32-character password (auth_mode=auto, #1846)"
    else
        bad "the card's password is not a generated one: $(printf '%s' "$handoff_body" | jq -c '.password // null')"
    fi
    if wizard_miner_connection_card_valid "$handoff_body" off false; then
        ok "new setup hand-off explicitly has no stratum password (#3092)"
    else
        bad "new setup hand-off explicitly has no stratum password (#3092)"
    fi
    scode=$(curl -sSk -b "$jar" -X POST "https://$ip/handoff-ack" -o /dev/null -w '%{http_code}' 2>/dev/null)
    [ "$scode" = "200" ] || {
        bad "handoff acknowledgement did not return 200 (got ${scode:-none})"
        rm -f "$jar"
        return 1
    }
    ok "handoff acknowledged — provisioning released"
    rm -f "$jar"
    if curl -sS -o /dev/null -w '%{http_code}' -m 5 "http://$ip/" 2>/dev/null | grep -q '^30'; then
        ok "plain :80 redirects to TLS rather than refusing"
    else
        bad "plain :80 does not redirect — an operator typing a bare address sees a dead port"
    fi

    # The host validates, installs config.json, and runs setup — which pulls the release images
    # (cosign-verified) and starts the stack. Pulls are the slow part; be generous.
    if ! _ssh "for i in \$(seq 120); do [ -f /data/pithead/config.json ] && exit 0; sleep 2; done; exit 1"; then
        bad "the submitted config never became /data/pithead/config.json (validation output: $(_ssh "cat /data/pithead/data/firstboot/error.txt 2>/dev/null" | os_redact_addr | cut -c1-120))"
        return 1
    fi
    ok "config validated and installed by the host"

    local deadline=$(($(date +%s) + 1500)) names="" refusal_out="" refusal_rc=0
    while [ "$(date +%s)" -lt "$deadline" ]; do
        names=$(SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh "podman ps --format '{{.Names}}'" 2>/dev/null | tr '\n' ' ')
        case "$names" in
        *dashboard*caddy* | *caddy*dashboard*) break ;;
        esac
        sleep 15
    done
    case "$names" in
    *dashboard*caddy* | *caddy*dashboard*)
        ok "stack containers are running (podman: $names)"
        ;;
    *)
        bad "stack never came up within 25m — running: '${names:-none}'"
        stack_never_up_evidence # #2043: the guest is recycled next, so ask it now
        info "  setup journal tail: $(_ssh "journalctl -u pithead-firstboot -n 5 --no-pager -o cat" 2>/dev/null | os_redact_addr | tr '\n' ' ' | cut -c1-200)"
        return 1
        ;;
    esac
    # dashboard and caddy start before monerod and tari, which wait for tor's healthcheck. The
    # wizard's `up` holds the mutation lock until tor is healthy (#1945). In job 944 the control
    # legs below began while that `up` was still waiting, then read the wizard it reopened when
    # tor went unhealthy (#2648). Nothing below runs until provisioning has finished, and a
    # `failed` unit counts as settled but not as provisioned (#2725).
    if provisioning_settled 900 && ! provisioning_setup_failed; then
        ok "provisioning finished before the day-two legs ($(provisioning_state))"
    else
        bad "provisioning never finished, or its setup failed; the day-two legs cannot run ($(provisioning_state))"
        stack_never_up_evidence # the unit states alone do not name the dependency `up` waits on
        info "  setup journal tail: $(_ssh "journalctl -u pithead-firstboot -n 5 --no-pager -o cat" 2>/dev/null | os_redact_addr | tr '\n' ' ' | cut -c1-200)"
        return 1
    fi
    refusal_out=$(SSH_TIMEOUT=45 _ssh 'timeout 40 bash -s' <"$SCRIPT_DIR/tor-recovery-refusal-guest.sh" 2>&1) || refusal_rc=$?
    if [ "$refusal_rc" = 0 ]; then
        ok "guest healthy Tor recovery refusal exits 1 without unexpected-abort advice (#3262)"
    else
        bad "guest healthy Tor recovery refusal proof failed (#3262): exit ${refusal_rc/#124/124 (timeout)}, output tail: $(printf '%s' "$refusal_out" | os_redact_addr | tail -n 5 | tr '\n' ' ' | cut -c1-300)"
    fi
    # The fresh-chain sync gate may hold P2Pool, but the bundled Monero listener must already
    # accept Tor's bridge dial. A torrc entry alone does not prove this across containers (#2936).
    local onion_prefix onion_port onion_tries=0
    onion_prefix=$(_ssh "sed -n 's/^NETWORK_PREFIX=//p' /data/pithead/.env" | tr -d '\r')
    onion_port=$(_ssh "sed -n 's/^P2POOL_PORT=//p' /data/pithead/.env" | tr -d '\r')
    if [ -n "$onion_prefix" ] && [ -n "$onion_port" ] &&
        _ssh "podman exec tor grep -Fxq 'HiddenServicePort $onion_port $onion_prefix.28:$onion_port' /tmp/torrc"; then
        ok "appliance Tor forwards the selected P2Pool port (#2936)"
    else
        bad "appliance Tor does not forward the selected P2Pool port (#2936)"
    fi
    if [ -n "$onion_prefix" ] &&
        _ssh "podman exec tor grep -Fxq 'HiddenServicePort 18080 $onion_prefix.26:18084' /tmp/torrc"; then
        ok "appliance Tor forwards to the Monero anonymous listener (#2936)"
    else
        bad "appliance Tor does not forward to the Monero anonymous listener (#2936)"
    fi
    until _ssh "podman exec tor nc -z -w 3 $onion_prefix.26 18084"; do
        onion_tries=$((onion_tries + 1))
        [ "$onion_tries" -lt 12 ] || break
        sleep 5
    done
    if [ "$onion_tries" -lt 12 ]; then
        ok "appliance Tor reaches the Monero anonymous listener (#2936)"
    else
        bad "appliance Tor cannot reach the Monero anonymous listener (#2936)"
    fi
    # Caddy fronts the dashboard once the wizard's window closes; self-signed on :443 by default.
    # Status-based on purpose: the landing response may be a redirect to the login page or an
    # auth challenge, both empty-bodied — any well-formed HTTP answer proves caddy is proxying.
    # The window covers the dashboard's healthcheck start period, not just its process start.
    tries=0
    local served=0
    code=000
    while [ "$tries" -lt 60 ]; do
        # `|| true`, never `|| echo 000`: on a connection failure curl ALREADY prints 000 (-w
        # always fires) and exits non-zero, so the echo appended a SECOND 000 — the retry case
        # below then matched neither, broke on the first iteration, and reported the impossible
        # "HTTP 000000". The loop existed to wait out exactly that state and never once waited.
        code=$(curl -ksS -o /dev/null -w '%{http_code}' -m 8 "https://$ip/" 2>/dev/null || true)
        case "$code" in
        2?? | 3?? | 401 | 403)
            ok "dashboard is served through caddy (HTTP $code)"
            served=1
            break
            ;;
        esac
        sleep 5
        tries=$((tries + 1))
    done
    if [ "$served" -ne 1 ]; then
        bad "no HTTP answer behind caddy on :443 within 5m (last: $code)"
        return 1
    fi
    phase_dashboard_redirect
    phase_provision_dashboard_exposure || return 1
    pv_user=$(printf '%s' "$handoff_body" | jq -r '.username // "admin"' 2>/dev/null)
    pv_pass=$(printf '%s' "$handoff_body" | jq -r '.password // ""' 2>/dev/null)
    phase_provision_earnings_assets "$pv_user" "$pv_pass" || return 1
    phase_provision_address_watch "$pv_user" "$pv_pass"

    phase_miner_connection_installed "$handoff_body"
    if [ -n "$pv_pass" ] && curl -sSk -u "$pv_user:$pv_pass" "https://$ip/api/state" 2>/dev/null |
        jq -e '.os_update.step' >/dev/null 2>&1; then
        ok "appliance state carries os_update — the dashboard OS-update control renders"
    else
        bad "no os_update in /api/state — the appliance has no reachable OS-update control"
    fi
    # Inspect inside the guest: never print credential-bearing journal lines into evidence.
    if SSH_TIMEOUT=60 _ssh 'bash -s' <"$SCRIPT_DIR/credential-journals.sh"; then
        ok "firstboot and system journals contain no bcrypt credential (#3131)"
    else
        bad "firstboot or system journal contains bcrypt, or could not be checked (#3131)"
    fi
    phase_provision_control_regressions "$pv_user" "$pv_pass"
    phase_provision_control_recovery "$ip" "$pv_user" "$pv_pass"
    phase_provision_support_bundle "$ip" "$pv_user" "$pv_pass"
    phase_provision_dashboard_onion_exposure
    phase_provision_hostname_regressions "$pv_user" "$pv_pass"
    phase_provision_sensitive_regressions "$pv_user" "$pv_pass" || bad "sensitive appliance regression phase aborted before completing required checks"
    # ---- local-miner leg (#796): enable -> xmrig up -> wired to the machine's own stratum ---
    # The submit above asked to mine on the box itself, so the built-in RigForge worker must
    # come up without any hands: setup renders its config, runs its appliance-mode setup, and
    # the miner dials the machine's own stratum.
    #
    # The leg used to demand an accepted share, and that end of the chain cannot exist here: on a
    # fresh machine the product itself HOLDS p2pool and xmrig-proxy until the local chains sync
    # (#35 — the dashboard logs the hold and stops both), and a KVM guest syncing Monero over Tor
    # onto a 40 GiB scratch disk never clears that gate. No budget fixes a state the product
    # enforces on purpose. The share assertion lives where a synced node exists — the release e2e
    # on the bench. What the harness CAN prove, it now does, link by link: the miner runs, the hold
    # is the deliberate one (p2pool stopped CLEAN — a crash-looping p2pool, the #829 failure this
    # leg first caught, dies non-zero under the same gate), and the rendered worker config points
    # at this machine's own stratum.
    local mtries=0 miner_up=0
    while [ "$mtries" -lt 36 ]; do
        if _ssh "systemctl is-active --quiet xmrig && pgrep -x xmrig >/dev/null"; then
            miner_up=1
            break
        fi
        sleep 10
        mtries=$((mtries + 1))
    done
    if [ "$miner_up" -eq 1 ]; then
        ok "built-in miner is up (xmrig unit active, process running)"
    else
        bad "the built-in miner never came up (unit: $(_ssh 'systemctl is-active xmrig' 2>/dev/null || echo unknown))"
        info "  local-miner journal tail: $(_ssh "journalctl -u pithead-firstboot -n 5 --no-pager -o cat" 2>/dev/null | os_redact_addr | tr '\n' ' ' | cut -c1-200)"
    fi
    # #1724: the pool has a SECOND writer — xmrig runs as root and grows nr_hugepages through sysfs
    # before a large-page allocation, so the declared ceiling bounds the sizer alone. verify-image
    # pins the drop-in that SHIPPED; this reads what systemd LOADED, the pool, and the 1 GiB pool the
    # sizer never writes. Verdict + the ARMING caveat on it: tests/os/hugepages-boot-verdict.sh.
    if [ "$miner_up" -eq 1 ]; then
        local mhp mro m1g mv
        mhp=$(_ssh "awk '/^HugePages_Total/{print \$2}' /proc/meminfo" | tr -d '\r\n') || mhp=""
        mro=$(_ssh "systemctl show xmrig -p ReadOnlyPaths --value" | tr -d '\r\n') || mro=""
        m1g=$(_ssh "cat /sys/kernel/mm/hugepages/hugepages-1048576kB/nr_hugepages" | tr -d '\r\n') || m1g=""
        if mv=$(hugepages_miner_verdict "$mhp" "$mro" "$m1g"); then ok "$mv"; else bad "$mv"; fi
    fi
    # The deliberate pre-sync state: the dashboard's sync gate (#35) holds mining until the
    # chains catch up, and says so. Its absence would mean mining died some OTHER way.
    local gtries=0 gate_seen=0
    while [ "$gtries" -lt 30 ]; do
        if _ssh "podman logs dashboard 2>&1 | grep -q 'holding p2pool, xmrig-proxy until synced'"; then
            gate_seen=1
            break
        fi
        sleep 10
        gtries=$((gtries + 1))
    done
    if [ "$gate_seen" -eq 1 ]; then
        ok "fresh chains hold mining behind the sync gate — the deliberate pre-sync state (#35)"
    else
        bad "no sync-gate hold in the dashboard log — mining is down for some other reason"
    fi
    # Held, not crashed: the gate stops a healthy p2pool cleanly (exit 0), unlike #829's crash.
    local pstate p2pool_log
    pstate=$(_ssh "podman inspect p2pool --format '{{.State.Running}} {{.State.ExitCode}}'" | tr -d '\r')
    case "$pstate" in
    "true 0" | "false 0")
        ok "p2pool stopped clean under the gate, not by a crash ($pstate)"
        ;;
    *)
        bad "p2pool did not survive its own start — crashed rather than held (state: ${pstate:-unreadable})"
        info "  p2pool log tail: $(_ssh "podman logs --tail 3 p2pool 2>&1" | os_redact_addr | tr '\n' ' ' | cut -c1-200)"
        ;;
    esac
    if ! p2pool_log=$(_ssh "podman logs p2pool 2>&1"); then bad "p2pool container logs are unreadable"; elif awk '{ gsub(/\033\[[0-9;]*m/, "") } /P2Pool v[0-9]/ { found=1 } END { exit !found }' <<<"$p2pool_log"; then ok "p2pool daemon output remains observable through bounded container logs (#1989)"; else bad "p2pool daemon startup is absent from container logs"; fi
    if _ssh "test ! -e /data/pithead/data/p2pool/p2pool.log"; then ok "p2pool creates no persistent file log (#1989)"; else bad "p2pool created persistent data/p2pool/p2pool.log"; fi
    # The wiring itself (#796): the worker's rendered config dials THIS machine's stratum.
    if _ssh "jq -e '.pools[0].url == \"127.0.0.1:3333\"' /data/rigforge/config.json >/dev/null"; then
        ok "built-in miner is wired to the machine's own stratum (127.0.0.1:3333)"
    else
        bad "the built-in miner's config does not dial the machine's own stratum (pools: $(_ssh "jq -c '.pools' /data/rigforge/config.json 2>/dev/null" | os_redact_addr | cut -c1-100))"
    fi

    # Same-apply convergence: exercise both toggles while the original boot is still running.
    local miner_toggle_out miner_toggle_rc
    miner_toggle_out=$(_ssh 'TMPDIR=/data bash -s' <"$SCRIPT_DIR/appliance-local-miner-leg.sh" 2>&1)
    miner_toggle_rc=$?
    if [ "$miner_toggle_rc" -eq 0 ]; then ok "local-miner apply toggle probe completes (#3090)"; else bad "local-miner apply toggle probe failed (#3090)"; fi
    local miner_toggle_marker
    for miner_toggle_marker in \
        'disable apply stopped xmrig and removed derived config without reboot' \
        'enable apply started xmrig and rendered its pool without reboot' \
        'original configuration restored'; do
        if [[ "$miner_toggle_out" == *"local-miner: $miner_toggle_marker"* ]]; then ok "$miner_toggle_marker (#3090)"; else bad "$miner_toggle_marker (#3090)"; fi
    done

    # Runs LAST, after the fresh-chain sync-gate checks above (#2333): its own local-node login
    # edits are quick, but its remote-node round trip recreates monerod/tari and can poll up to 10
    # minutes for the Tari chain_id proof. Placed any earlier, that wall-clock cost — not a bug in
    # the round trip itself — risks the local chain (KVM's pruned scenario data) catching up before
    # the sync-gate-hold checks above run, so they'd stop finding the "still syncing" hold they
    # exist to prove (job 1044/1113/1172/1173: the checks above went red only once this leg's own
    # round trip completed and consumed several extra minutes before them).
    # Exercise the fixed read-only collector without opening a soak on this disposable guest.
    local soak_dir soak_rc=0 soak_today
    soak_dir=$(mktemp -d) || {
        bad "soak probe scratch directory unavailable (#3188)"
        return 1
    }
    PITHEAD_SOAK_KEY="$KEY" bash "$SCRIPT_DIR/soak-probe.sh" "$ip" "$soak_dir" --read >/dev/null 2>&1 || soak_rc=$?
    # shellcheck source=tests/os/soak-record.sh
    source "$SCRIPT_DIR/soak-record.sh"
    if [ "$soak_rc" -eq 0 ] && soak_live_read_verdict "$soak_dir/read.env"; then
        ok "soak probe live read records memory, firewall and every optional instrument (#3188)"
        # Fixed whitelist: no raw env, addresses, credentials or firewall listings enter the log.
        soak_today=$(sed -n '/^\(mem_.*_kib\|swap_.*_kib\|.*_chain_mib\|tari_height\|p2pool_.*\|proxy_.*\|tor_bootstrap_pct\|firewall_present\|firewall_hash\|first_sync_exemption\|container_stats\)=/p' "$soak_dir/read.env")
        info "soak recorded readings (#3188): $soak_today"
    else
        bad "soak probe live read unavailable or instrument contract incomplete (#3188)"
    fi
    if [ ! -e "$soak_dir/started" ] && [ ! -e "$soak_dir/day0.env" ]; then
        ok "soak probe live proof opens no soak window (#3188)"
    else
        bad "soak probe live proof unexpectedly opened a soak window (#3188)"
    fi
    rm -rf "$soak_dir"
    phase_provision_reserved_node_legs
}

phase_provision_reserved_node_legs() {
    if [ "${OS_RESERVED_NODE_CONSUMER:-1}" = 1 ]; then
        phase_provision_remote_node_regressions "$pv_user" "$pv_pass" || bad "reserved-node regression phase aborted before completing required checks"
    else info "reserved-node consumer legs not selected for this phase (#4123): it consumes no reserved-node proof; the full provision phase still runs them"; fi
}
