# --- Diagnostics (doctor) ---
#
# A strictly READ-ONLY health report: the "run this and paste the output" command for support
# threads. It never modifies files or the system, and never hard-exits mid-run — every check is
# guarded so a missing tool or unreachable service can't abort it. Each check prints one
# OK/WARN/FAIL line with a short hint; a summary follows. It works whether or not the stack is
# deployed (env-dependent checks degrade gracefully when .env is absent), and Linux-only probes
# (e.g. /proc/meminfo) are skipped on macOS dev hosts.

# Per-run tallies for the closing summary. Reset at the top of doctor().
DR_OK=0
DR_WARN=0
DR_FAIL=0

dr_ok() {
    DR_OK=$((DR_OK + 1))
    dr_record ok "$1"
    printf '  %b✓ OK%b   %s\n' "$C_GREEN" "$C_RESET" "$1"
}
dr_warn() {
    DR_WARN=$((DR_WARN + 1))
    dr_record warn "$1"
    printf '  %b⚠ WARN%b %s\n' "$C_YELLOW" "$C_RESET" "$1"
}
dr_fail() {
    DR_FAIL=$((DR_FAIL + 1))
    dr_record fail "$1"
    printf '  %b✗ FAIL%b %s\n' "$C_RED" "$C_RESET" "$1"
}
# Neutral note for context lines that aren't pass/fail (e.g. a skipped Linux-only check).
dr_info() {
    dr_record info "$1"
    printf '  %b•%b      %s\n' "$C_YELLOW" "$C_RESET" "$1"
}
# One verdict, worded for the surface the operator is actually on (#1213). Doctor's messages reach
# the dashboard verbatim since the diagnostics verbs landed -- control_diag_doctor runs
# `doctor --json` and every dr_fail/dr_warn message ships as {status, message} -- so a remedial
# string naming a CLI verb is a dead end on an appliance, which has no shell. That is the defect
# class the refusal strings were already fixed for; these are the same treatment for doctor.
# First argument is the DIY/host wording, byte for byte what it always was. The second is what an
# appliance operator is told instead, and it NEVER invents a remedy: it names a dashboard surface
# only where one exists (the setup page, the one-click upgrade, the per-container log view) and
# otherwise states the diagnosis and stops -- the same choice describe_change makes when there is
# no remedy to offer. is_appliance resolves at call time, as it already does elsewhere here.
dr_fail_surface() { if is_appliance; then dr_fail "$2"; else dr_fail "$1"; fi; }
dr_warn_surface() { if is_appliance; then dr_warn "$2"; else dr_warn "$1"; fi; }
dr_info_surface() { if is_appliance; then dr_info "$2"; else dr_info "$1"; fi; }
# `doctor --json` capture (#77 phase 1): every check verdict lands as a status<TAB>message line in
# DR_JSON_FILE when set; doctor assembles the machine report from it. TSV keeps this a plain
# append — messages are prose and never carry tabs.
dr_record() { [ -n "${DR_JSON_FILE:-}" ] && printf '%s\t%s\n' "$1" "$2" >>"$DR_JSON_FILE" || true; }

# Best-effort system-clock sync status. Mining is time-sensitive — P2Pool/Monero stamp shares and
# blocks, so a skewed clock gets shares/blocks rejected ("strongly recommended to synchronize your
# system clock before you start mining"). Prints: synced | unsynced | unknown. Pure given the
# timedatectl output, so a stubbed timedatectl makes the classification unit-testable.
clock_sync_status() {
    command -v timedatectl >/dev/null 2>&1 || {
        echo unknown
        return
    }
    case "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" in
    yes) echo synced ;;
    no) echo unsynced ;;
    *) echo unknown ;;
    esac
}

# Container engine for doctor's host checks (#77 phase 2): docker on the DIY channel, podman on
# the appliance. PITHEAD_ENGINE overrides (the appliance image sets it); auto-detect otherwise —
# docker wins when both are present, matching the DIY default.
container_engine() {
    case "${PITHEAD_ENGINE:-}" in
    docker | podman)
        printf '%s' "$PITHEAD_ENGINE"
        return
        ;;
    esac
    if command -v docker >/dev/null 2>&1; then
        printf 'docker'
    elif command -v podman >/dev/null 2>&1; then
        printf 'podman'
    else
        printf 'docker'
    fi
}

# True if Docker is set to start at boot (docker.service OR docker.socket enabled). systemd only —
# the caller checks that systemctl exists. Checking docker.socket too covers socket-activated
# installs where docker.service is "static" but Docker still comes up at boot.
docker_boot_enabled() {
    if [ "$(container_engine)" = "podman" ]; then
        # Rootful podman has no daemon; boot persistence = the socket-activated API (the proxies
        # mount it) plus systemd starting the Quadlet units, which [Install] handles per-unit.
        systemctl is-enabled podman.socket >/dev/null 2>&1
        return
    fi
    systemctl is-enabled docker.service >/dev/null 2>&1 || systemctl is-enabled docker.socket >/dev/null 2>&1
}

# Appliance low-RAM degrade: the boot-time sizing (os/overlay/pithead-hugepages) leaves its
# marker in /run when it shrank or released the RandomX reservation — the plain-words message
# first, then the machine-readable "pages=N" record hugepages_decision_pages reads — and doctor
# repeats the words here, not the record. WARN, not FAIL, on purpose — the appliance's A/B
# commit gate takes doctor's exit code, and a degraded-but-serving box must still commit its
# slot. The file never exists off the appliance, so this is a no-op everywhere else. A separate
# function so the marker read is unit-testable; the marker path override matches the overlay's.
check_hugepages_degraded() {
    local marker="${PITHEAD_HUGEPAGES_MARKER:-/run/pithead-hugepages-degraded}"
    [ -f "$marker" ] || return 0
    dr_warn "$(head -n 1 "$marker" | tr '\t' ' ')"
}

check_appliance_firewall_optout() {
    is_appliance || return 0
    [ "$(normalize_bool "$(config_bool '.network.tor_egress_firewall' true 2>/dev/null || echo true)")" = "true" ] && return 0
    dr_warn "config.json sets network.tor_egress_firewall=false, which the appliance does not allow: the firewall is enforced anyway. Remove the key or set it to true."
}

check_hugepages_reserved() {
    local meminfo="${PITHEAD_MEMINFO:-/proc/meminfo}" total free need who="this machine needs for RandomX" short
    total=$(awk '/^HugePages_Total/{print $2}' "$meminfo" 2>/dev/null || true)
    free=$(awk '/^HugePages_Free/{print $2}' "$meminfo" 2>/dev/null || true)
    need=$(hugepages_decision_pages)
    if [ "$need" -lt "$P2POOL_RANDOMX_PAGES" ]; then
        need=$P2POOL_RANDOMX_PAGES who="P2Pool's RandomX dataset and its two caches need"
    fi
    if [[ ! "$total" =~ ^[0-9]+$ ]]; then
        dr_warn "Could not read HugePages from $meminfo."
    elif [ "$total" -ge "$need" ]; then
        dr_ok "HugePages reserved: ${total} total, ${free:-?} free (RandomX uses these)."
    else
        local fallback="P2Pool puts its RandomX dataset (${P2POOL_RANDOMX_DATASET_PAGES} pages) and caches in ordinary RAM instead: up to $((P2POOL_RANDOMX_PAGES * 2)) MiB, which its 4 GiB memory limit holds but the rest of the machine loses."
        if [ "$total" -eq 0 ]; then
            short="HugePages_Total is 0: ${fallback}"
        else
            short="HugePages reserved: only ${total} of the ${need} pages ${who} ($(((need - total) * 2)) MiB short)."
            if [ "$total" -lt "$P2POOL_RANDOMX_DATASET_PAGES" ]; then
                short="${short} That is too few for P2Pool's RandomX dataset: ${fallback}"
            else
                short="${short} If monerod's own RandomX pages leave fewer than ${P2POOL_RANDOMX_DATASET_PAGES} free when P2Pool starts, ${fallback}"
            fi
        fi
        dr_warn_surface "${short} Run './pithead setup' (kernel optimization) to grow the pool. For persistence, accept setup's GRUB drop-in and reboot after it verifies the generated kernel entries; a reboot also fills a pool that fragmented memory cannot." "${short} There is no dashboard control that reserves them."
    fi
}

# #1103: on the REDUCED tier, render_local_miner_config and provision_local_miner both refuse to
# co-locate the built-in miner even though local_miner.enabled is on (see the comment above
# local_miner_hugepages_blocked for why no headroom value could make that safe). Say so here too,
# the same way the reduced reservation itself is announced above — an operator staring at an empty
# Workers view otherwise has nothing telling them the opt-in was refused rather than just slow.
check_local_miner_hugepages_blocked() {
    is_appliance || return 0
    [ "$(config_bool '.local_miner.enabled' false 2>/dev/null || echo false)" = "true" ] || return 0
    local_miner_hugepages_blocked || return 0
    dr_warn "Local mining opt-in is ON, but this machine's reduced HugePages reservation cannot also fit a co-located miner — the built-in RigForge worker is not started. Use a 16 GB machine for the built-in miner."
}

# True (rc 0) when the host CPU advertises AVX2 — RandomX wants it, but it's performance-only,
# not fatal. Linux reads /proc/cpuinfo; the macOS sysctl arm is DEPRECATED and untested (#2041).
cpu_has_avx2() {
    if [ "$OS_TYPE" == "Darwin" ]; then
        sysctl -a 2>/dev/null | grep "machdep.cpu" | grep -q "AVX2"
    else
        grep -q "avx2" /proc/cpuinfo 2>/dev/null
    fi
}

# Release-signature verification (#376): the state the next pull — `up` or `upgrade` — will act on.
# Extracted from doctor() so each branch is unit-testable, like the other doctor checks. Every branch
# mirrors a refusal the one-click upgrade runner makes, so this answers "can this box take an
# upgrade" BEFORE one is attempted rather than during it (#1108). Read-only: nothing is pulled.
check_release_verification() {
    if is_source_checkout; then
        dr_info "Source checkout — images build locally and are not signature-verified, and the dashboard's one-click upgrade does not apply: upgrade with 'git pull' then './pithead upgrade'." # appliance-unreachable: is_source_checkout excludes is_appliance
    elif [ ! -f cosign.pub ]; then
        dr_warn "No cosign.pub next to pithead — image pulls are NOT signature-verified. Release bundles ship the key from the first signed release."
    elif ! cosign_available; then
        dr_warn_surface "cosign.pub is present but docker is not available to run the verifier — 'up'/'upgrade' refuse to pull until it is. Start the Docker daemon." "The container engine is not available to run the release verifier, so no image can be pulled until it is back. The appliance image ships that engine, so this system copy is faulty."
    elif docker image inspect "$COSIGN_IMAGE" >/dev/null 2>&1; then
        dr_ok "'up' and 'upgrade' verify the release images against cosign.pub; the pinned verifier image is already here, nothing to install."
    else
        # The verifier is fetched on demand, so a box that has never run a verified operation simply
        # does not have it yet. Worth saying plainly: if that one fetch fails, the operation reports a
        # *signature* failure — which reads as a tampered release rather than as an image this host
        # could not pull (#1084).
        dr_warn_surface "The pinned release verifier image is not on this host yet — the next 'up' or 'upgrade' fetches it. If that fetch fails, the operation reports a signature failure even though nothing was tampered with. Pre-fetch it with: docker pull $COSIGN_IMAGE" "The pinned release verifier image is not on this machine yet — the next update fetches it. If that fetch fails, the update reports a signature failure even though nothing was tampered with."
    fi
}

# Tari chain verdict (#2464), read from the dashboard: the node's gRPC has no host-side client, and
# the dashboard already weighs the signals (tip unchanged 30 min, 0 peers 10 min, behind the public
# explorer fetched over Tor). The container healthcheck stays process liveness on purpose, and a READY
# P2Pool merge-mine channel is no proof either. Prints "level<TAB>reasons — next: advice", or nothing
# when the dashboard has no verdict (not running, Tari off, or the loop has not run yet).
remote_node_migrated() {
    case ",$(env_get REMOTE_NODE_MIGRATION 2>/dev/null)," in *",$1,"*) return 0 ;; esac
    return 1
}

tari_chain_verdict() {
    command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
    ! remote_node_migrated tari || return 0
    curl -fsS --max-time 5 "http://127.0.0.1:8000/api/state" 2>/dev/null |
        jq -r '.tari.health // empty | [.level, ((.reasons | join("; ")) + " — next: " + .advice)] | @tsv' 2>/dev/null || true
}

# doctor: amber WARN, red FAIL (non-zero exit). Advice follows the verdict, never a restart's outcome.
check_tari_chain() {
    local v level detail
    v=$(tari_chain_verdict)
    [ -n "$v" ] || return 0
    level=${v%%$'\t'*}
    detail=${v#*$'\t'}
    case "$level" in
    green) dr_ok "Tari node: no degraded signal confirmed (a stale tip, lost peers or explorer lag counts only once sustained; a disabled explorer is not checked)." ;;
    amber) dr_warn "Tari node may be stalling: $detail" ;;
    *) dr_fail "Tari node is NOT following the chain; merge-mined Tari work is wasted: $detail" ;;
    esac
    return 0
}

# `pithead status` prints the same verdict as one line; it never changes status's exit code.
tari_chain_status_line() {
    local v level
    v=$(tari_chain_verdict)
    [ -n "$v" ] || return 0
    level=${v%%$'\t'*}
    case "$level" in
    green) printf '  %b✓%b %-13s no degraded signal confirmed\n' "$C_GREEN" "$C_RESET" "tari chain" ;;
    amber) printf '  %b⚠%b %-13s %s\n' "$C_YELLOW" "$C_RESET" "tari chain" "${v#*$'\t'}" ;;
    *) printf '  %b✗%b %-13s NOT following the chain: %s\n' "$C_RED" "$C_RESET" "tari chain" "${v#*$'\t'}" ;;
    esac
    return 0
}

# Monero chain verdict (#2499), the dashboard's peers-and-tip reading of monerod (0 outgoing peers
# for 10 min, or no new height for 30) from /api/state .monero.health. Same shape as the Tari one:
# "level<TAB>reasons — next: advice", nothing when there is no verdict (dashboard not answering, a
# remote node whose peers are not visible, or the loop has not run yet).
monero_chain_verdict() {
    command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
    ! remote_node_migrated monero || return 0
    curl -fsS --max-time 5 "http://127.0.0.1:8000/api/state" 2>/dev/null |
        jq -r '.monero.health // empty | select(.level == "green" or .level == "red") | [.level, ((.reasons | join("; ")) + " — next: " + .advice)] | @tsv' 2>/dev/null || true
}

# doctor: red FAILs (a sustained peerless or stalled monerod mines on a stale tip).
check_monero_chain() {
    local v level
    v=$(monero_chain_verdict)
    [ -n "$v" ] || return 0
    level=${v%%$'\t'*}
    case "$level" in
    green) dr_ok "Monero node is at the tip with peers (dashboard verdict: outgoing peers within 10 min, height moved within 30)." ;;
    *) dr_fail "Monero node is NOT following the chain; mining sits on a stale tip: ${v#*$'\t'}" ;;
    esac
    return 0
}

# `pithead status` prints the same verdict as one line; it never changes status's exit code.
monero_chain_status_line() {
    local v level
    v=$(monero_chain_verdict)
    [ -n "$v" ] || return 0
    level=${v%%$'\t'*}
    case "$level" in
    green) printf '  %b✓%b %-13s at the tip, with peers\n' "$C_GREEN" "$C_RESET" "monero chain" ;;
    *) printf '  %b✗%b %-13s NOT following the chain: %s\n' "$C_RED" "$C_RESET" "monero chain" "${v#*$'\t'}" ;;
    esac
    return 0
}

# doctor (#2499): the peers and the tip's age next to the sync flag. The published RPC is restricted and
# answers 0 for the peer counts (#2921), so they come from the fixed helper inside the container, which
# reads the admin listener on its loopback (`docker exec`; the helper takes its login from the container's
# environment, so none is passed here). No reading (helper missing, listener down, restricted body) is
# reported as such and never as zero peers. A point-in-time reading, so zero outgoing peers or a tip older
# than 30 minutes is a WARN here; the dashboard's verdict (check_monero_chain) is the sustained one.
monerod_peer_counts() { # print "<out> <in>", or nothing when there is no reading
    local body out inn
    body=$(docker exec monerod /usr/local/bin/monerod-peers.sh 2>/dev/null) || return 0
    out=$(printf '%s' "$body" | jq -r 'if (.outgoing | type) == "number" and .outgoing >= 0 then .outgoing else empty end' 2>/dev/null)
    inn=$(printf '%s' "$body" | jq -r 'if (.incoming | type) == "number" and .incoming >= 0 then .incoming else empty end' 2>/dev/null)
    [ -n "$out" ] && [ -n "$inn" ] && printf '%s %s\n' "$out" "$inn"
    return 0
}
monerod_peers_and_tip() { # <user> <pass> <url>
    local counts out="" inn="" ts age note="" hdr
    counts=$(monerod_peer_counts)
    [ -z "$counts" ] || read -r out inn <<<"$counts"
    if [ -n "$1" ]; then
        hdr=$(printf 'user = %s\n' "$(printf '%s:%s' "$1" "$2" | jq -Rs .)" |
            curl -fsS --max-time 8 --digest --config - -H 'Content-Type: application/json' \
                -d '{"jsonrpc":"2.0","id":"0","method":"get_last_block_header"}' "$3/json_rpc" 2>/dev/null)
    else
        hdr=$(curl -fsS --max-time 8 -H 'Content-Type: application/json' \
            -d '{"jsonrpc":"2.0","id":"0","method":"get_last_block_header"}' "$3/json_rpc" 2>/dev/null)
    fi
    # RPC input must be a bounded positive integer; zero means the tip time is unavailable.
    ts=$(printf '%s' "$hdr" | jq -r '.result.block_header.timestamp |
        select(type == "number" and . > 0 and . <= 9999999999 and . == floor)' 2>/dev/null)
    [[ "$ts" =~ ^[0-9]{1,10}$ ]] || ts=""
    if [ -n "$ts" ]; then
        age=$(($(date +%s) - 10#$ts))
        note=", last block ${age}s ago"
    fi
    if [ -z "$out" ]; then
        dr_info "monerod peers: no reading (the in-container helper gave none)${note}."
        [ -z "$ts" ] || [ "$age" -le 1800 ] ||
            dr_warn_surface "monerod's last block is ${age}s old — a stalled node mines on a stale tip; if it stays like this, './pithead restart monerod' re-dials." \
                "monerod's last block is ${age}s old — the node may be stale; check its container logs in the dashboard."
        return 0
    fi
    if [ "$out" -eq 0 ] || { [ -n "$ts" ] && [ "$age" -gt 1800 ]; }; then
        dr_warn_surface "monerod peers: ${out} out / ${inn:-?} in${note} — an isolated or stalled node mines on a stale tip; if it stays like this, './pithead restart monerod' re-dials." \
            "monerod peers: ${out} out / ${inn:-?} in${note} — the node may be isolated or stale; check its container logs in the dashboard."
    else
        dr_ok "monerod peers: ${out} out / ${inn:-?} in${note}."
    fi
}

stored_remote_host() {
    if [ "$1" = monero ]; then
        [ "$(jq -r '.monero.mode // "local"' "$CONFIG_FILE" 2>/dev/null)" != remote ] || jq -r '.monero.remote.host // empty' "$CONFIG_FILE"
    else
        [ "$(jq -r '.tari.mode // "local"' "$CONFIG_FILE" 2>/dev/null)" != remote ] || jq -r '.tari.remote.host // empty' "$CONFIG_FILE"
    fi
}

remote_node_env_stale() {
    local h
    for h in "$(env_get MONERO_NODE_HOST)" "$(env_get TARI_GRPC_ADDRESS | sed -E 's/:[0-9]+$//; s/^\[(.*)\]$/\1/')"; do
        [ -z "$h" ] || [ "$h" = 127.0.0.1 ] || is_private_ip_literal "$h" || return 0
    done
    return 1
}

remote_node_migration_text() {
    local n node why="$REMOTE_NODE_OTHER_TEXT"
    n=$(env_get REMOTE_NODE_MIGRATION)
    [ -n "$n" ] || return 0
    for node in ${n//,/ }; do
        case "$(ip_literal_class "$(stored_remote_host "$node")")" in name) why="$REMOTE_NODE_REFUSAL_TEXT" ;; esac
    done
    printf "remote node down (%s): %s — set its private IP in config.json and run ./pithead apply, or set it on the dashboard's Configuration view" "${n//,/, }" "$why"
}

check_remote_node_migration() {
    local t
    t=$(remote_node_migration_text)
    [ -z "$t" ] || dr_warn "$t"
    ! remote_node_env_stale || dr_warn_surface "The stack is still set to use a remote node by a host name or a public address, which is no longer allowed. Set the node's private IP address in config.json and run './pithead apply', or run './pithead upgrade' to start without that node." "The stack is still set to use a remote node by a host name or a public address, which is no longer allowed. Restart the machine, then set the node's private IP address on the dashboard's Configuration view."
    return 0
}
