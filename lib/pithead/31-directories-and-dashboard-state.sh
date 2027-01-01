# Control-channel spool layout (#33). requests/ is the ONLY leg the dashboard container may write
# (chowned to its uid); staged/ stays host-only — the container mounts results/, audit/ and the
# pre-masked masked/ copy (#440) read-only and never sees staged/ at all. That rw/ro split is the
# trust boundary: the container can only ask; it cannot forge a result, rewrite the audit log,
# alter a staged intent between preview and commit, or read a secret out of the live config.
prepare_control_dirs() {
    mkdir -p "$CONTROL_DIR/requests" "$CONTROL_DIR/staged" "$CONTROL_DIR/results" "$CONTROL_DIR/audit"
    ensure_owner "$CONTROL_DIR/requests" "$APP_UID" "$APP_GID"
    chmod 700 "$CONTROL_DIR" "$CONTROL_DIR/requests" 2>/dev/null ||
        sudo chmod 700 "$CONTROL_DIR" "$CONTROL_DIR/requests"
    # Appliance only: seed the OS-update state file the dashboard reads through the results/
    # mount. Its presence is what tells the container "this is an appliance — render the OS
    # update control"; the os-* verbs and pithead-boot keep it current from then on.
    if is_appliance && [ ! -f "$CONTROL_DIR/results/os-update-state.json" ]; then
        os_state_write "$CONTROL_DIR" '{"step":"idle"}'
    fi
    render_masked_config "$CONTROL_DIR"
    mkdir -p "$CADDY_LOG_DIR"
    ensure_owner "$CADDY_LOG_DIR" 0 0
}

# List "*_DATA_DIR=path" lines from .env whose directory is MISSING — the signature of a relocated
# or copied install, or a second checkout, where the stack would silently start a FRESH sync and
# orphan the dashboard SQLite history (#126). Data dirs are stored as absolute paths in .env, so a
# moved install leaves .env naming the old path; Docker then auto-creates an empty dir and re-syncs.
# Empty unless the stack has been deployed (on first setup the dirs legitimately don't exist yet).
missing_data_dirs() {
    [ "$(env_get DEPLOYMENT_COMPLETED 2>/dev/null)" = "true" ] || return 0
    local var dir
    for var in MONERO_DATA_DIR TARI_DATA_DIR P2POOL_DATA_DIR DASHBOARD_DATA_DIR TOR_DATA_DIR; do
        dir=$(env_get "$var" 2>/dev/null)
        [ -n "$dir" ] && [ ! -d "$dir" ] && printf '%s=%s\n' "$var" "$dir"
    done
    return 0
}

# Loud warning (on `up`) when .env names data dirs that don't exist — see missing_data_dirs (#126).
warn_missing_data_dirs() {
    local stale line
    stale=$(missing_data_dirs)
    [ -n "$stale" ] || return 0
    warn "Data directories named in .env are MISSING — did you relocate, copy, or run a different checkout of this install?"
    while IFS= read -r line; do warn "  ${line%%=*} → ${line#*=} (not found)"; done <<<"$stale"
    warn "The stack will start a FRESH sync and the dashboard history will be orphaned. To keep your synced chains,"
    warn "move the data to these paths, or set the data_dir(s) in config.json (absolute) and run './pithead apply'."
}

# chown -R "$dir" to $uid:$gid, but ONLY when something in it isn't already owned by $uid. Keeps a
# routine apply sudo-free in steady state, while migrating an existing install in one pass the first
# time the owning uid changes — e.g. the root->non-root container switch (#255). We scan the whole
# tree, not just the top-level dir: an install upgraded from the root-container era has a user-owned
# data dir but root-owned *contents* (the daemons wrote bitmonero.conf, the SQLite DB, etc. as
# root), and those are exactly what the non-root container can no longer overwrite. `find … -quit`
# stops at the first foreign inode, so a clean dir stays a quick metadata scan with no chown/sudo.
ensure_owner() {
    local d="$1" want_u="$2" want_g="$3"
    [ -d "$d" ] || return 0
    [ -z "$(find "$d" ! -uid "$want_u" -print -quit 2>/dev/null)" ] && return 0
    log "Setting ownership of $d to $want_u:$want_g (non-root containers)..."
    sudo chown -R "$want_u":"$want_g" "$d"
}

# Lightweight directory check for `apply`/`upgrade`: create any missing data dir, then ensure each is
# owned by the uid its container runs as. ensure_owner is conditional, so a routine apply stays
# sudo-free once ownership is correct; the first run after the non-root switch migrates the data.
ensure_directories() {
    local d
    for d in "$MONERO_DIR" "$TARI_DIR" "$P2POOL_DIR" "$TOR_DATA_DIR" "$DASHBOARD_DIR" "$PROXY_TLS_DIR"; do
        [ -d "$d" ] || mkdir -p "$d"
    done
    # shellcheck disable=SC2174
    mkdir -p -m 755 "$P2POOL_DIR/stats"
    ensure_owner "$TOR_DATA_DIR" 100 101
    ensure_owner "$MONERO_DIR" "$APP_UID" "$APP_GID"
    ensure_owner "$TARI_DIR" "$APP_UID" "$APP_GID"
    ensure_owner "$P2POOL_DIR" "$APP_UID" "$APP_GID"
    ensure_owner "$DASHBOARD_DIR" "$APP_UID" "$APP_GID"
    ensure_owner "$PROXY_TLS_DIR" "$APP_UID" "$APP_GID"
    prepare_control_dirs    # #33: spool dirs exist + requests/ writable by the dashboard uid
    ensure_stratum_tls_cert # #261: keypair exists before compose mounts $PROXY_TLS_DIR
    return 0
}

# Generate the stratum TLS keypair once (#261). Self-signed and long-lived (3650 days): rigs
# authenticate the server by PINNING the certificate's SHA-256 fingerprint (xmrig does no CA
# validation for stratum), so CA trust and expiry play no part in the model — regenerating the
# cert IS the rotation, and every rig re-pins. The key is created under umask 077 and handed to
# the proxy uid read-only; the dir is mounted :ro into the container. No-op while the knob is
# off, and idempotent while the keypair exists — the fingerprint stays stable across applies.
ensure_stratum_tls_cert() {
    [ "${STRATUM_TLS:-false}" = "true" ] || return 0
    [ -f "$PROXY_TLS_DIR/cert.pem" ] && [ -f "$PROXY_TLS_DIR/key.pem" ] && return 0
    [ -w "$PROXY_TLS_DIR" ] && [ -x "$PROXY_TLS_DIR" ] || sudo chown "$(id -u)" "$PROXY_TLS_DIR"
    if [ -f "$PROXY_TLS_DIR/cert.pem" ] && [ -f "$PROXY_TLS_DIR/key.pem" ]; then
        ensure_owner "$PROXY_TLS_DIR" "$APP_UID" "$APP_GID"
        return
    fi
    rm -f "$PROXY_TLS_DIR/key.pem" "$PROXY_TLS_DIR/cert.pem"
    command -v openssl >/dev/null 2>&1 ||
        error "p2pool.stratum_tls is true but openssl is not installed — it is needed once, to generate the stratum certificate."
    log "Generating the stratum TLS certificate — self-signed; rigs pin its fingerprint..."
    (
        umask 077
        openssl req -x509 -newkey rsa:2048 -keyout "$PROXY_TLS_DIR/key.pem" \
            -out "$PROXY_TLS_DIR/cert.pem" -days 3650 -nodes -subj "/CN=pithead-stratum" 2>/dev/null
    ) || error "OpenSSL could not generate the stratum TLS certificate in $PROXY_TLS_DIR."
    # The proxy runs as the unprivileged app uid (#255) and must read the key through the :ro
    # mount; the umask above already keeps both files owner-only until this narrows them.
    ensure_owner "$PROXY_TLS_DIR" "$APP_UID" "$APP_GID"
    chmod 600 "$PROXY_TLS_DIR/key.pem" 2>/dev/null || sudo chmod 600 "$PROXY_TLS_DIR/key.pem"
    chmod 644 "$PROXY_TLS_DIR/cert.pem" 2>/dev/null || sudo chmod 644 "$PROXY_TLS_DIR/cert.pem"
    announce_stratum_tls
    restart_proxy_for_new_stratum_cert
}

restart_proxy_for_new_stratum_cert() {
    [ "$(docker inspect xmrig-proxy --format '{{.State.Running}}' 2>/dev/null || true)" = true ] || return 0
    log "xmrig-proxy is running without the new key pair; restarting it so it serves TLS..."
    docker compose restart xmrig-proxy ||
        warn "xmrig-proxy could not be restarted; run './pithead restart' so it picks up the new key pair."
}

announce_stratum_tls() {
    # Callable with or without a prior parse (status vs apply): fall back to the rendered .env.
    local enabled="${STRATUM_TLS:-}" dir="${PROXY_TLS_DIR:-}"
    [ -n "$enabled" ] || enabled=$(env_get PROXY_STRATUM_TLS)
    [ -n "$dir" ] || dir=$(env_get PROXY_TLS_DIR)
    [ "$enabled" = "true" ] && [ -n "$dir" ] && [ -f "$dir/cert.pem" ] || return 0
    command -v openssl >/dev/null 2>&1 || return 0
    local fp
    fp=$(STRATUM_TLS="$enabled" PROXY_TLS_DIR="$dir" stratum_tls_fingerprint)
    [ -n "$fp" ] || return 0
    log "Stratum TLS is ON: rigs may connect with TLS on the same stratum port (cleartext still accepted). Pin this fingerprint on each rig (pools[].tls-fingerprint): $fp"
}

# One-time dashboard-data migration (#455): the dashboard DB used to default INSIDE the install
# dir (./data/dashboard) — the one data dir that moved with the code on every versioned deploy.
# When the resolved default now lives under the shared data root, move the old in-install data
# there once. Move-then-verify and idempotent: a no-op when the old default holds nothing (fresh
# install, or already migrated), a warning-only when the operator pinned dashboard.data_dir, and
# a hard stop when BOTH locations hold data — never guess which DB is live. Runs after the config
# is committed (apply) / right before the containers are recreated (upgrade), so a failed move is
# retried on the next run and the recreated dashboard always mounts the migrated directory.
migrate_dashboard_data() {
    local old="$PWD/data/dashboard" new="${DASHBOARD_DIR:-}"
    [ -n "$new" ] && [ "$old" != "$new" ] || return 0   # classic layout — nothing to move
    [ -n "$(ls -A "$old" 2>/dev/null)" ] || return 0    # old default empty/absent — nothing to move
    if [ "${DASHBOARD_DIR_IS_DEFAULT:-1}" -eq 0 ]; then # operator-pinned path: their data, their call
        warn "Dashboard data found at the old default $old, but dashboard.data_dir is set explicitly ($new) — leaving both alone. Move or remove $old yourself."
        return 0
    fi
    if [ -n "$(ls -A "$new" 2>/dev/null)" ]; then
        error "Dashboard data exists at BOTH the old default ($old) and the new one ($new) — refusing to guess which is live. Keep one, delete the other, then re-run."
    fi
    log "Moving the dashboard data to the shared data root: $old → $new..."
    # The dashboard writes its SQLite DB continuously — stop it for the move; the compose up that
    # follows every apply/upgrade brings it back on the new mount. Best-effort: already stopped is fine.
    docker compose stop dashboard >/dev/null 2>&1 || true
    local had_db=0
    [ -f "$old/mining_data.db" ] && had_db=1
    rmdir "$new" 2>/dev/null || true # drop a pre-created EMPTY target so mv renames instead of nesting
    mkdir -p "$(dirname "$new")"
    mv "$old" "$new" || error "Could not move $old to $new — the data is still at $old, nothing was lost. Move it yourself (or set dashboard.data_dir), then re-run."
    if [ "$had_db" -eq 1 ] && [ ! -f "$new/mining_data.db" ]; then
        error "The dashboard DB is missing after the move — check $new and $old before starting the stack."
    fi
    log "Dashboard data migrated to $new."
}

# Live dashboard.data_dir relocation (#2360) — distinct from the one-time #455 migration above,
# which only ever moves the pre-#455 in-install default. This fires when an operator types the
# confirm (dashboard.data_dir is in CONTROL_DASHBOARD_CONFIRM_KEYS / the host apply CONFIRM class)
# and repoints dashboard.data_dir at an arbitrary new path while data already lives at the old
# one. Without a carry, the recreated dashboard opens an EMPTY DB at the new path and the payout-
# wallet tripwire (#375) silently re-seeds its baseline on the next observation — the seeding
# branch is silent by design, so a payout change bundled with the move would never raise the
# wallet-changed alert. Copy — never move: the operator's old path is theirs to keep or clean up,
# unlike the #455 in-install default this function never removes it. Verify by content compare,
# then let the compose recreate that follows every apply mount the new path. A refusal (non-empty
# target, a failed or unverified copy) leaves the old data and the active path untouched.
carry_dashboard_data_move() {
    local old="$1" new="$2" old_path new_path new_parent_path current_path new_entries stage f published=()
    [ -n "$old" ] && [ -n "$new" ] && [ "$old" != "$new" ] || return 0
    [ -f "$old/mining_data.db" ] || return 0 # nothing live at the old path — nothing to carry
    assert_safe_dir "$new"
    old_path=$(cd "$old" && pwd -P) || error "Could not resolve the current dashboard.data_dir ($old)."
    mkdir -p "$(dirname "$new")" || error "Could not create the parent of the new dashboard.data_dir ($new)."
    new_parent_path=$(cd "$(dirname "$new")" && pwd -P) || error "Could not resolve the parent of the new dashboard.data_dir ($new)."
    case "$new_parent_path/" in "$old_path/"*) error "The new dashboard.data_dir ($new) cannot be inside the current one ($old)." ;; esac
    mkdir -p "$new" || error "Could not create the new dashboard.data_dir ($new)."
    new_path=$(cd "$new" && pwd -P) || error "Could not resolve the new dashboard.data_dir ($new)."
    case "$new_path/" in "$old_path/"*) error "The new dashboard.data_dir ($new) cannot be inside the current one ($old)." ;; esac
    new_entries=$(ls -A "$new" 2>/dev/null) || error "Could not inspect the new dashboard.data_dir ($new) — refusing to treat it as empty. Fix its permissions, then re-run."
    if [ -n "$new_entries" ]; then
        error "Dashboard data already exists at the new dashboard.data_dir ($new) — refusing to overwrite it with the data at $old. Empty $new (or pick a different path), then re-run."
    fi
    log "Carrying the dashboard database to the new dashboard.data_dir: $old -> $new..."
    docker compose stop dashboard >/dev/null 2>&1 || error "Could not stop the dashboard before copying its database — the active data remains at $old."
    current_path=$(cd "$old" && pwd -P) || current_path=""
    [ "$current_path" = "$old_path" ] || {
        docker compose start dashboard >/dev/null 2>&1 || error "The current dashboard.data_dir changed and the dashboard could not restart — the active data remains at $old."
        error "The current dashboard.data_dir changed while copying was prepared — refusing to copy it."
    }
    current_path=$(cd "$new" && pwd -P) || current_path=""
    [ "$current_path" = "$new_path" ] || {
        docker compose start dashboard >/dev/null 2>&1 || error "The new dashboard.data_dir changed and the dashboard could not restart — the active data remains at $old."
        error "The new dashboard.data_dir changed while copying was prepared — refusing to copy it."
    }
    new_entries=$(ls -A "$new_path" 2>/dev/null) || {
        docker compose start dashboard >/dev/null 2>&1 || error "Could not inspect $new after stopping the dashboard, and the dashboard could not restart — the active data remains at $old."
        error "Could not inspect the new dashboard.data_dir ($new) after stopping the dashboard — refusing to treat it as empty."
    }
    if [ -n "$new_entries" ]; then
        docker compose start dashboard >/dev/null 2>&1 || error "Dashboard data appeared at $new and the dashboard could not restart — the active data remains at $old."
        error "Dashboard data appeared at the new dashboard.data_dir ($new) while copying was prepared — refusing to overwrite it with the data at $old."
    fi
    stage=$(mktemp -d) || {
        docker compose start dashboard >/dev/null 2>&1 || error "Could not stage the dashboard database and the dashboard could not restart — the active data remains at $old."
        error "Could not create a private staging directory for the dashboard database — the active data remains at $old."
    }
    [ -f "$old_path/mining_data.db" ] && [ ! -L "$old_path/mining_data.db" ] || {
        rmdir "$stage" || true
        docker compose start dashboard >/dev/null 2>&1 || error "The dashboard database changed and the dashboard could not restart — the active data remains at $old."
        error "The dashboard database changed while copying was prepared — refusing to copy it."
    }
    for f in mining_data.db mining_data.db-wal mining_data.db-shm mining_data.db-journal; do
        [ -e "$old_path/$f" ] || [ -L "$old_path/$f" ] || continue
        [ -f "$old_path/$f" ] && [ ! -L "$old_path/$f" ] || {
            rm -rf "$stage"
            docker compose start dashboard >/dev/null 2>&1 || error "Dashboard data changed and the dashboard could not restart — the active data remains at $old."
            error "Dashboard data contains an unsafe $f — refusing to copy it."
        }
        if ! cp -p --no-dereference "$old_path/$f" "$stage/$f"; then
            rm -rf "$stage"
            docker compose start dashboard >/dev/null 2>&1 || error "Could not copy $old/$f and the dashboard could not restart — the active data remains at $old."
            error "Could not copy $old/$f to $new — the live dashboard data is still at $old, untouched. Fix the problem, then re-run."
        fi
        if ! cmp -s "$old_path/$f" "$stage/$f"; then
            rm -rf "$stage"
            docker compose start dashboard >/dev/null 2>&1 || error "The dashboard copy to $new did not verify and the dashboard could not restart — the active data remains at $old."
            error "The dashboard copy to $new did not verify ($f content mismatch) — the live data is still at $old, untouched. Fix the problem, then re-run."
        fi
    done
    for f in mining_data.db mining_data.db-wal mining_data.db-shm mining_data.db-journal; do
        [ -f "$stage/$f" ] || continue
        mv "$stage/$f" "$new_path/$f" || {
            rm -f -- "$new_path/$f" "${published[@]}"
            rm -rf "$stage"
            docker compose start dashboard >/dev/null 2>&1 || error "Could not publish the verified dashboard copy to $new and the dashboard could not restart — the active data remains at $old."
            error "Could not publish the verified dashboard copy to $new — the active data remains at $old."
        }
        published+=("$new_path/$f")
        cmp -s "$old_path/$f" "$new_path/$f" || {
            rm -f -- "${published[@]}"
            rm -rf "$stage"
            docker compose start dashboard >/dev/null 2>&1 || error "The published dashboard copy at $new did not verify and the dashboard could not restart — the active data remains at $old."
            error "The published dashboard copy at $new did not verify ($f content mismatch) — the active data remains at $old."
        }
    done
    rmdir "$stage" || {
        rm -f -- "${published[@]}"
        docker compose start dashboard >/dev/null 2>&1 || error "Could not remove the dashboard staging directory and the dashboard could not restart — the active data remains at $old."
        error "Could not remove the dashboard staging directory — the active data remains at $old."
    }
    log "Dashboard database carried to $new (the copy at $old was left in place)."
}

# One authoritative pointer to the live install (#455): when this install lives in a versioned
# deploy dir (pithead-vX.Y.Z), keep a `current` symlink beside it pointing here — updated with
# `ln -sfn` on every successful setup/upgrade, so the live version dir is discoverable without
# docker inspect (the dashboard one-click upgrade, #59, runs `upgrade` and gets this for free).
# Relative target, so the whole tree can move. Any other layout (source checkout, plain
# `pithead/` extract) is left alone, and nothing here ever fails the surrounding command.
update_current_symlink() {
    local name parent
    name=$(basename "$PWD")
    [[ "$name" =~ ^pithead-v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 0
    parent=$(dirname "$PWD")
    if [ -e "$parent/current" ] && [ ! -L "$parent/current" ]; then
        warn "$parent/current exists but is not a symlink — leaving it alone. Point it at $name yourself."
        return 0
    fi
    if ln -sfn "$name" "$parent/current" 2>/dev/null; then
        forget_tari_wallet_db_image "$parent"
        log "Updated $parent/current -> $name."
    else
        warn "Could not update $parent/current -> $name (permissions?) — the stack is fine; fix the symlink by hand."
    fi
    return 0
}

resolve_dashboard_host() {
    local allow_prompt="${1:-}"
    # An interactive ask with no terminal is an EOF that silently picks the bare hostname —
    # exactly what happened on the appliance's headless pre-seed boot, whose dashboard then
    # served a name no LAN client resolves. No tty → the non-interactive rules decide.
    [ "$allow_prompt" == "interactive" ] && ! [ -t 0 ] && allow_prompt=""
    if [ -n "${DASHBOARD_HOST:-}" ]; then
        HOST_IP="$DASHBOARD_HOST"
        local machine_name
        machine_name=$(appliance_hostname_label)
        [ -z "$machine_name" ] || HOST_IP="$machine_name.local"
        log "Using dashboard hostname '$HOST_IP' from $CONFIG_FILE."
    elif [ "$allow_prompt" == "interactive" ] && is_appliance; then
        local default_host input_host tmp
        default_host="${PRESERVED_HOST_IP:-$(hostname)}"
        default_host="${default_host%.local}"
        echo "This machine announces itself on the local network under one name."
        while :; do
            read -r -p "Machine name [$default_host]: " input_host || true
            [ -n "$input_host" ] || {
                input_host=""
                break
            }
            if is_machine_name_label "$input_host"; then
                break
            fi
            printf '%s\n' "$MACHINE_NAME_RULE"
        done
        if [ -n "$input_host" ] && [ "$input_host" != "$(hostname)" ]; then
            DASHBOARD_HOST="$input_host"
            if [ -f "${CONFIG_FILE:-}" ] && tmp=$(mktemp) &&
                jq --arg n "$input_host" '(.dashboard //= {}) | .dashboard.host = $n' "$CONFIG_FILE" >"$tmp" &&
                mv "$tmp" "$CONFIG_FILE" && chmod 600 "$CONFIG_FILE"; then
                :
            else
                rm -f "${tmp:-}"
                warn "Could not save the machine name to ${CONFIG_FILE:-config.json} — it applies to this run only."
            fi
        elif [ -n "$input_host" ]; then
            DASHBOARD_HOST="$input_host"
        fi
        HOST_IP="${DASHBOARD_HOST:-$default_host}.local"
    else
        # "auto"/unset on a non-interactive run (e.g. apply): always the machine hostname, so
        # setting dashboard.host back to "auto" reverts HOST_IP instead of keeping a stale value.
        # On the appliance the browsable name is what avahi publishes — <hostname>.local — not the
        # bare hostname, which no client on the LAN can resolve.
        if is_appliance; then
            HOST_IP="$(hostname).local"
        else
            HOST_IP=$(hostname)
        fi
    fi
}
