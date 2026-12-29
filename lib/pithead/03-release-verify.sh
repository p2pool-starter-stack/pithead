# The @sha256 digest the bundled compose pins pithead-<suffix> to (#461 writes these into the
# released compose). Empty if the image line carries no digest (an un-pinned/dev compose). Mirrors
# the caddy-digest read at bcrypt-hash time (grep straight from docker-compose.yml at cwd).
compose_pinned_digest() {
    grep -oE "pithead-$1:[^[:space:]]*@sha256:[0-9a-f]+" docker-compose.yml |
        grep -oE 'sha256:[0-9a-f]+' | head -1
}

readonly COSIGN_IMAGE="@COSIGN_IMAGE@"

cosign_available() {
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1
}

cosign_run() {
    docker image inspect "$COSIGN_IMAGE" >/dev/null 2>&1 ||
        docker pull -q "$COSIGN_IMAGE" >/dev/null 2>&1 ||
        return 1
    docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -e SIGSTORE_CT_LOG_PUBLIC_KEY_FILE=/dev/null \
        -v "$PWD:/w:ro" -w /w "$COSIGN_IMAGE" "$@"
}

# Translate a host path under the install dir into the path cosign_run's container sees. Both sides
# are canonicalized, so a caller reaching the same file through a symlink (`current -> pithead-vX`)
# still resolves. Fails — rather than emitting a path the mount does not cover — when the file is
# outside the install dir, because every caller reports a cosign failure as a signature failure.
cosign_container_path() { # <path>
    local dir root
    dir=$(cd -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) || return 1
    root=$(pwd -P) || return 1
    case "$dir" in
    # One arm for both depths: at the install root the strip leaves "", giving /w/<name>.
    "$root" | "$root"/*) printf '/w%s/%s\n' "${dir#"$root"}" "$(basename -- "$1")" ;;
    *) return 1 ;;
    esac
}

# Cryptographic gate on a release pull (#376). Runs before both the upgrade pull and the
# first-install pull (#452), so every first-party image the pull would fetch must carry a cosign
# signature that verifies against the cosign.pub shipped next to this script. Key-based signing from
# the release box — no Rekor transparency log, hence --private-infrastructure (a plain key signature
# carries no Rekor bundle, and cosign would otherwise demand one).
#
# #451 — verification and the pull are bound to the SAME bytes: the released bundle pins each
# first-party image to an immutable @sha256 digest (#461), and compose pulls by that digest. We
# cosign-verify that SAME digest, not the mutable tag. A tampered registry cannot serve one manifest
# to cosign and another to docker — both are content-addressed to the identical sha256, and docker
# rejects a pull whose bytes don't hash to the pinned digest. Verifying the tag left a window open:
# cosign and the pull resolved the tag in separate registry dials.
#
# The decision table, fail-closed where a key exists:
#   source checkout                          -> skip: locally built images are unsigned by design
#   no cosign.pub (an older/unsigned bundle) -> proceed with one loud warning (#461 — an install
#                                               predating the first signed release has no key to
#                                               verify with; the digest-pinned bundle is what
#                                               protects it. Every bundle since ships the key, so
#                                               this is a legacy path, not a way to opt out)
#   cosign.pub present, docker missing       -> ABORT — an absent verifier must not silently
#                                               disable verification (docker is a prerequisite and
#                                               the very next step pulls images with it anyway)
#   cosign.pub present, image not pinned     -> ABORT: with no digest there's nothing to bind the
#                                               verification to the pulled bytes (the #451 window)
#   any signature that fails to verify       -> ABORT naming the image; nothing pulled or restarted
verify_release_images() {
    is_source_checkout && return 0
    if [ ! -f cosign.pub ]; then
        warn "No cosign.pub next to pithead — the release images will NOT be signature-verified. Releases up to v1.3.x shipped no key; the first signed bundle brings it."
        return 0
    fi
    cosign_available ||
        error "cosign.pub is present but docker is not available to run the verifier — refusing an unverified pull. Install Docker ($DOCS_URL/docs/getting-started.md#1-prerequisites) and re-run '$0'."
    # The 5 first-party images, verified by the exact digest compose pins them to (#451/#461).
    local suffix repo sha image out said cosign_registry_args=()
    # A debug build's private-registry CA is program material beside cosign.pub, so the install-dir
    # mount already carries it into the container — a relative name, like --key on the same command.
    if [ -f cosign.registry-ca.crt ]; then
        cosign_registry_args=(--registry-cacert cosign.registry-ca.crt)
    elif [ -n "${PITHEAD_REGISTRY:-}" ] && [ "$PITHEAD_REGISTRY" != "ghcr.io/p2pool-starter-stack" ] &&
        [ "$(tr -d ' \t\r\n' <"${PITHEAD_VARIANT_FILE:-/etc/pithead-variant}" 2>/dev/null || true)" = debug ]; then
        cosign_registry_args=(--allow-http-registry)
    fi
    for suffix in tor monero p2pool xmrig-proxy dashboard; do
        repo="${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-${suffix}"
        # #557: plain `sha="$(...)"` aborts under errexit on a no-match grep BEFORE this error()
        # fires — `if !` suspends errexit for the assignment so the crafted diagnostic is reachable.
        if ! sha="$(compose_pinned_digest "$suffix")" || [ -z "$sha" ]; then
            error "cosign.pub is present but pithead-${suffix} is not digest-pinned in docker-compose.yml — cannot bind verification to the bytes compose pulls; refusing. A signed release bundle pins every first-party image by @sha256."
        fi
        image="${repo}@${sha}"
        if ! out=$(cosign_run verify --key cosign.pub --private-infrastructure "${cosign_registry_args[@]}" "$image" 2>&1); then
            # Strip control chars: cosign's stderr echoes registry-supplied bytes, and error()
            # prints via `echo -e`, so an attacker-controlled registry response could otherwise
            # inject ANSI escapes into the operator's terminal (#376 review).
            said=$(printf '%s' "$out" | tr -d '[:cntrl:]' | tail -c 300)
            case "$out" in
            *"dial tcp "*": connect: "* | *"dial tcp "*": i/o timeout"* | *"dial tcp: lookup "* | *"read tcp "*": i/o timeout"* | *"read tcp "*": read: connection reset by peer"* | *"read tcp "*": read: connection timed out"*)
                error "Signature verification could not complete for $image — cosign reports a network error reaching the registry, so the image is UNVERIFIED; refusing to pull or restart, nothing was changed. Check this machine's network path to the registry and retry. cosign said: $said"
                ;;
            esac
            error "Signature verification FAILED for $image — the published image does not match the release key; refusing to pull or restart, nothing was changed. cosign said: $said"
        fi
    done
    log "All 5 release images verify against their pinned digest (cosign.pub)."
}

dashboard_holds_miner() {
    dashboard_state 3 | jq -e '.miner_held == true' >/dev/null 2>&1
}

monero_not_ready() {
    local attempt=1 out
    while [ "$attempt" -le 3 ]; do
        out=$(dashboard_state 3) || out=""
        if printf '%s' "$out" | jq -e '.monero_ready == false' >/dev/null 2>&1; then
            return 0
        fi
        if printf '%s' "$out" | jq -e '.monero_ready == true' >/dev/null 2>&1; then
            return 1
        fi
        attempt=$((attempt + 1))
        [ "$attempt" -le 3 ] || break
        sleep 1
    done
    return 1
}

tor_bootstrap_incomplete() {
    local out
    out=$(docker exec tor /usr/local/bin/tor-healthcheck.sh 2>/dev/null) || true
    grep -qE '^Tor health: bootstrap progress=[0-9]+ tag=[a-z_]+\.$' <<<"$out"
}

capture_pre_upgrade_state() {
    local svc line
    TOR_PRE_STALLED=0
    ! tor_bootstrap_incomplete || TOR_PRE_STALLED=1
    PRE_UPGRADE_RESTARTS=" "
    for svc in dashboard p2pool tor; do
        line=$(docker inspect --type container --format '{{.Id}}={{.RestartCount}}' "$svc" 2>/dev/null) || continue
        PRE_UPGRADE_RESTARTS+="$line "
    done
}

upgrade_compose_up() {
    local services batch
    compose_up_checked -d "$@" && return 0
    case "${COMPOSE_UP_ERROR:-}" in *"dependency failed to start"*tor*) ;; *) return 1 ;; esac
    [ "${TOR_PRE_STALLED:-0}" = 1 ] || return 1
    docker exec tor /usr/local/bin/tor-healthcheck.sh >/dev/null 2>&1 || tor_bootstrap_incomplete || return 1
    warn "Upgrade: Tor was already stalled in bootstrap before the upgrade, so starting the services that wait for it without that wait."
    services=$(docker compose config --services) || return 1
    for batch in "$(grep -vxE 'tor|wallet-rpc|tari-wallet' <<<"$services")" "$(grep -xE 'wallet-rpc|tari-wallet' <<<"$services")"; do
        [ -n "$batch" ] || continue
        # shellcheck disable=SC2086
        compose_up_checked -d --no-deps "$@" $batch || return 1
    done
}

wait_services_healthy() {
    local -a svcs=(dashboard p2pool tor) state=() bound=() deferrable=()
    local i cid line cs hs sp iv rt rc ec oom steady elapsed=0 started=$SECONDS ok hold=0 pending
    UPGRADE_NOTICES=""
    for i in "${!svcs[@]}"; do
        state[i]=unknown
        bound[i]=120
    done
    while true; do
        ok=1
        for i in "${!svcs[@]}"; do
            state[i]=unknown
            deferrable[i]=0
            cs=""
            ec=0
            oom=false
            steady=1
            cid=$(docker compose ps -a -q "${svcs[$i]}" 2>/dev/null) || cid=""
            if [ -n "$cid" ] && line=$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{if .Config.Healthcheck}}{{.Config.Healthcheck.StartPeriod.Seconds}} {{.Config.Healthcheck.Interval.Seconds}} {{.Config.Healthcheck.Retries}}{{else}}0 0 0{{end}} {{.RestartCount}} {{.State.ExitCode}} {{.State.OOMKilled}}' "$cid" 2>/dev/null); then
                read -r cs hs sp iv rt rc ec oom <<<"$line"
                case "$sp" in '' | *[!0-9]*) sp=0 ;; esac
                case "$iv" in '' | *[!0-9]*) iv=0 ;; esac
                case "$rt" in '' | *[!0-9]*) rt=0 ;; esac
                case "$rc" in '' | 0) ;; *) [[ "${PRE_UPGRADE_RESTARTS:-}" == *" $cid=$rc "* ]] || steady=0 ;; esac
                bound[i]=$((sp + iv * rt + 60))
                [ "${bound[$i]}" -lt 120 ] && bound[i]=120
                if [ "$cs" = running ]; then
                    state[i]=${hs:-unknown}
                    [ "${svcs[$i]}" != p2pool ] || bound[i]=$((bound[i] + 600))
                else
                    state[i]=${cs:-unknown}
                fi
            fi
            if [ "${svcs[$i]}" = p2pool ]; then
                case "${state[$i]}" in
                created | exited | stopped | unhealthy)
                    [ "$hold" = 1 ] || ! dashboard_holds_miner || hold=1
                    case "$cs:${ec:-0}:${oom:-false}" in
                    exited:0:false | exited:137:false | exited:143:false | stopped:0:false | stopped:137:false | stopped:143:false | created:* | running:*)
                        [ "$hold" = 0 ] || [ "$steady" = 0 ] || state[i]=held
                        ;;
                    esac
                    ;;
                esac
            fi
            if [ "$cs" = running ] && [ "$steady" = 1 ] && [ "$elapsed" -ge "${bound[$i]}" ]; then
                case "${svcs[$i]}:${state[$i]}" in
                p2pool:unhealthy) ! monero_not_ready || deferrable[i]=1 ;;
                tor:starting | tor:unhealthy)
                    [ "${TOR_PRE_STALLED:-0}" != 1 ] || ! tor_bootstrap_incomplete || deferrable[i]=1
                    ;;
                esac
            fi
            case "${state[$i]}:${deferrable[$i]}" in healthy:* | none:* | held:* | *:1) ;; *) ok=0 ;; esac
        done
        [ "$ok" = 1 ] && break
        pending=""
        UNHEALTHY_SERVICES=""
        for i in "${!svcs[@]}"; do
            case "${state[$i]}:${deferrable[$i]}" in healthy:* | none:* | held:* | *:1) continue ;; esac
            if [ "$elapsed" -ge "${bound[$i]}" ]; then
                warn "Upgrade: ${svcs[$i]} did not become healthy within ${bound[$i]}s (status: ${state[$i]})."
                UNHEALTHY_SERVICES="${UNHEALTHY_SERVICES:+$UNHEALTHY_SERVICES, }${svcs[$i]} (status: ${state[$i]})"
            else
                pending="${pending:+$pending, }${svcs[$i]} (status: ${state[$i]})"
            fi
        done
        if [ -n "$UNHEALTHY_SERVICES" ]; then
            UNHEALTHY_SERVICES+="${pending:+; still within its own limit: $pending}"
            return 1
        fi
        [ -n "$pending" ] || break
        sleep 2
        elapsed=$((elapsed + 2))
        if [ $((SECONDS - started)) -gt "$elapsed" ]; then
            elapsed=$((SECONDS - started))
        fi
    done
    for i in "${!svcs[@]}"; do
        [ "${deferrable[$i]}" = 1 ] || continue
        case "${svcs[$i]}" in
        p2pool) line="P2Pool waits for the Monero node, which is not ready (syncing, down, or not synchronized). The new version is kept. Check './pithead doctor' and the Monero sync on the dashboard." ;;
        tor) line="Tor was already stalled in bootstrap before the upgrade and has not finished. The new version is kept. Check './pithead doctor'. A stall at 95% is not cleared by a restart: run './pithead tor-recover check' and see $DOCS_URL/docs/operations.md#troubleshooting. Once Tor is healthy, run './pithead restart monerod' if Monero sync does not resume." ;;
        esac
        warn "Upgrade: $line"
        UPGRADE_NOTICES="${UPGRADE_NOTICES:+$UPGRADE_NOTICES }$line"
    done
    [ -n "$UPGRADE_NOTICES" ] || log "All enabled services healthy."
    return 0
}

tari_started_newer_major_than() {
    local line status image running previous
    line=$(docker inspect --type container --format '{{.State.Status}} {{.Config.Image}}' tari 2>/dev/null) || return 1
    read -r status image <<<"$line"
    [ "$status" != created ] || return 1
    running=$(tari_image_major "$image") || return 1
    previous=$(tari_image_major "$(awk '$1 == "image:" && $2 ~ /\/minotari_node:/ { print $2; exit }' "$1/docker-compose.yml" 2>/dev/null)") || previous=0
    [ "$previous" -lt "$running" ]
}

readonly TARI_WALLET_DB_RECORD=".tari-wallet-db-image"

tari_wallet_image() {
    awk '$1 == "image:" && $2 ~ /\/minotari_console_wallet:/ { print $2; exit }' "$1/docker-compose.yml" 2>/dev/null
}

forget_tari_wallet_db_image() {
    local record="$1/$TARI_WALLET_DB_RECORD" opened own
    opened=$(cat "$record" 2>/dev/null) || return 0
    own=$(tari_wallet_image .) || own=""
    opened=${opened%%@*} own=${own%%@*}
    semver_newer "${opened##*:}" "${own##*:}" || rm -f "$record"
}

tari_wallet_db_opened_by_other_image_than() {
    local prev="$1" record="$2" status="" image="" previous
    read -r status image < <(docker inspect --type container --format '{{.State.Status}} {{.Config.Image}}' tari-wallet 2>/dev/null) || true
    previous=$(tari_wallet_image "$prev") || previous=""
    if [ "$status" = created ] || [ "$image" = "$previous" ] || [[ "$image" != */minotari_console_wallet:* ]]; then
        image=$(cat "$record" 2>/dev/null) || image=""
    fi
    [ -n "$image" ] && [ "$image" != "$previous" ] || return 1
    printf '%s\n' "$image" >"$record" ||
        warn "Could not write $record — if the next upgrade fails too, run 'docker stop tari-wallet' after the previous stack is back."
}

restore_previous_stack() {
    local root here prev wallet_changed=0 bring_back='./pithead up'
    is_versioned_install_dir "$PWD" || return 0
    if [ ! -L "$(dirname "$PWD")/current" ]; then
        warn "$(dirname "$PWD") has no current symlink, so there is no previous release to restore — the new stack is left as it is."
        return 0
    fi
    root=$(cd -- "$(dirname "$PWD")" && pwd -P) || return 0
    here=$(pwd -P)
    prev=$(cd -- "$root/current" 2>/dev/null && pwd -P) || prev=""
    [ "$prev" != "$here" ] || return 0
    if [ -z "$prev" ] || ! is_versioned_install_dir "$prev" || [ "$(dirname "$prev")" != "$root" ] || [ ! -x "$prev/pithead" ]; then
        warn "$root/current does not resolve to a previous pithead-vX.Y.Z install under $root, so the previous stack was not restored — restart it from its own directory with ./pithead up."
        return 0
    fi
    if tari_started_newer_major_than "$prev"; then
        warn "The previous stack in $prev was not restarted: this release started a newer Tari major, whose one-way database migration must not be interrupted. Do not stop or restart the stack while 'docker logs tari' shows the migration running; once it ends, run ./pithead upgrade in $PWD."
        return 0
    fi
    if tari_wallet_db_opened_by_other_image_than "$prev" "$root/$TARI_WALLET_DB_RECORD"; then
        wallet_changed=1
        bring_back+='; docker stop tari-wallet'
    fi
    log "Restoring the previous stack from $prev (current -> still points there)."
    (cd -- "$prev" && env -u STACK_VERSION -u PITHEAD_VERSION -u PITHEAD_GIT_COMMIT -u PITHEAD_GIT_BRANCH -u MONERO_RESTART -u TARI_RESTART PITHEAD_PULL=never ./pithead up) ||
        warn "Could not restart the previous stack — run 'cd $prev && $bring_back' to bring it back, or fix the new release and run ./pithead upgrade in $PWD."
    [ "$wallet_changed" = 1 ] || return 0
    docker stop tari-wallet >/dev/null 2>&1 || true
    warn "Tari payout confirmation is stopped: this release started a newer Tari wallet, and the previous one may not open the wallet database after that. Mining and payouts do not need it. Fix the new release and run ./pithead upgrade in $PWD; the newer wallet then continues with that database. To stay on the previous release instead, run 'docker rm tari-wallet && docker volume rm pithead_tari_wallet_db && rm -f $root/$TARI_WALLET_DB_RECORD', then ./pithead up in $prev: the wallet scans again from tari.payout_scan_birthday."
}

reconcile_compose_images() {
    local config services svc image cid declared running
    config=$(docker compose config --format json) || return 1
    services=$(docker compose config --services) || return 1
    while IFS= read -r svc; do
        [ -n "$svc" ] || continue
        case " ${PITHEAD_KEEP_RUNNING:-} " in *" $svc "*) continue ;; esac
        if [ "${PITHEAD_HOLD_CHAIN:-0}" = 1 ]; then
            case " $REVENUE_CHAIN_CONTAINERS " in *" $svc "*) continue ;; esac
        fi
        image=$(jq -r --arg svc "$svc" '.services[$svc].image // empty' <<<"$config") || return 1
        [ -n "$image" ] || {
            warn "No declared image for $svc after startup."
            return 1
        }
        cid=$(docker compose ps -a -q "$svc") || return 1
        [ -n "$cid" ] || {
            warn "No container for $svc after startup."
            return 1
        }
        declared=$(docker image inspect --format '{{.Id}}' "$image") || return 1
        running=$(docker inspect --format '{{.Image}}' "$cid") || return 1
        [ -n "$declared" ] && [ -n "$running" ] || return 1
        if [ "$running" != "$declared" ]; then
            log "Recreating $svc: its container still uses the previous image."
            compose_up_checked -d --no-deps --force-recreate "$svc" || return 1
            cid=$(docker compose ps -a -q "$svc") || return 1
            [ -n "$cid" ] || return 1
            running=$(docker inspect --format '{{.Image}}' "$cid") || return 1
            [ "$running" = "$declared" ] || {
                warn "$svc still uses an image other than its Compose declaration after recreation."
                return 1
            }
        fi
    done <<<"$services"
}

stack_upgrade() {
    if is_appliance; then
        error "This is a Pithead OS appliance: the program tree is delivered by OS images and resynced from the system slot at every boot, so a tarball upgrade here would silently revert at the next reboot. Updates arrive as signed OS images — see the appliance guide."
    fi
    mutation_lock_acquire upgrade
    log "Upgrading stack (rebuilding containers)..."
    # A release (git pull) may change config templates, add/rename .env vars, or restructure the
    # Caddyfile / Tari config — all GENERATED files mounted into containers. Re-render them before
    # rebuilding so new images don't run against the stale generated config from the last
    # setup/apply (#128). Mirrors apply's render preamble; renders to a temp + swaps so preserved
    # secrets (Tor onions, RPC creds, proxy token) survive.
    require_env
    ensure_onion_password # #343: auto-generate a dashboard password if the onion is on without one —
    # MUST run before parse_and_validate_config, which rejects an onion enabled with an empty password
    # (mirrors setup/apply; without this, enabling the onion via `upgrade` errored instead of #355).
    parse_and_validate_config
    load_preserved_state
    ensure_directories
    resolve_dashboard_host # non-interactive; sets HOST_IP for the render
    # render_env writes DEPLOYMENT_COMPLETED=${DEPLOYMENT_COMPLETED:-false}; load_preserved_state
    # doesn't carry it, so re-assert it here (as apply does) — otherwise every upgrade rewrites the
    # flag to false and the next require_deployed command (up/apply/upgrade) errors "run setup". We
    # only reach here past require_deployed, so the stack IS deployed and the flag must stay true.
    DEPLOYMENT_COMPLETED=true
    render_env "$PITHEAD_ENV_STAGE"
    mv "$PITHEAD_ENV_STAGE" "$ENV_FILE"
    tari_upgrade_space_precheck
    capture_pre_upgrade_state
    provision_node_onions
    inject_service_configs
    generate_caddyfile
    provision_ssh_access
    provision_console_login
    log "Re-rendered generated config for the current release."
    migrate_compose_project
    apply_tor_egress_firewall
    migrate_dashboard_data
    if is_source_checkout; then
        upgrade_compose_up --build || error "Upgrade failed during 'docker compose up' — see the error above."
        reconcile_compose_images || error "Upgrade failed to recreate a container on its rebuilt image."
    else
        verify_release_images
        if ! PITHEAD_PULL=always upgrade_compose_up; then
            restore_previous_stack
            error "Upgrade failed during 'docker compose up': ${COMPOSE_UP_ERROR:-see the error above.}"
        fi
    fi
    if [ "${DASHBOARD_ONION_ENABLED:-false}" == "true" ] && onion_missing "${DASHBOARD_ONION:-}"; then
        if provision_dashboard_onion && render_env; then
            generate_caddyfile
            if ! docker compose restart caddy; then
                restore_previous_stack
                error "Upgrade failed restarting caddy after the onion address was captured — see the error above."
            fi
        fi
    fi
    if ! wait_services_healthy; then
        restore_previous_stack
        error "Upgrade aborted: not healthy within the time limit: ${UNHEALTHY_SERVICES:-see the warning above}."
    fi
    if [ -n "${PITHEAD_UPGRADE_NOTICE_FILE:-}" ] && [ -n "${UPGRADE_NOTICES:-}" ]; then
        printf '%s\n' "$UPGRADE_NOTICES" >"$PITHEAD_UPGRADE_NOTICE_FILE" || warn "Could not record the upgrade warning for the dashboard."
    fi
    update_current_symlink
    provision_control_runner steal
    provision_egress_check_units steal
    provision_lan_guard_check_units steal
    log "Stack upgraded."
    mutation_lock_release
}
