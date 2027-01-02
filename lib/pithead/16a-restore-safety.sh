# --- Restore staging and archive boundaries ---

compose_active_ids() {
    local status ids active=""
    if [ ! -f "$ENV_FILE" ]; then
        configless_active_ids 2>/dev/null
        return
    fi
    for status in running restarting paused; do
        ids=$(docker compose ps --status "$status" -q 2>/dev/null) || return 1
        active+="$ids"
    done
    printf '%s' "$active"
}

restore_require_stack_stopped() {
    command -v docker >/dev/null 2>&1 ||
        error "Restore could not verify that the stack is stopped because docker is unavailable — nothing was restored."
    local active
    active=$(compose_active_ids) ||
        error "Restore could not verify that the stack is stopped — nothing was restored. Fix Docker access, run '$0 down', and retry."
    [ -z "$active" ] ||
        error "Restore refused because stack services are still active — nothing was restored. Run '$0 down', then retry the restore."
}

restore_archive_stream() { # <archive> <encrypted:0|1> <passphrase>
    if [ "$2" -eq 1 ]; then
        openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 \
            -pass fd:3 -in "$1" 2>/dev/null 3< <(printf '%s' "$3")
    else
        cat "$1"
    fi
}

restore_collect_destinations() {
    local cfg="$CONFIG_FILE" key path
    case "$cfg" in /*) ;; *) cfg="$PWD/$cfg" ;; esac
    RESTORE_FIXED_PATHS=("$cfg" "$PWD/$ENV_FILE" "$PWD/Caddyfile")
    RESTORE_TRUSTED_DIRS=("$PWD/data/monero" "$PWD/data/tari" "$PWD/data/p2pool" "$PWD/data/tor" "$PWD/data/dashboard")
    [ -f "$PWD/$ENV_FILE" ] || restore_reset_paths
    for key in MONERO_DATA_DIR TARI_DATA_DIR P2POOL_DATA_DIR TOR_DATA_DIR DASHBOARD_DATA_DIR; do
        path=$(env_get_file "$PWD/$ENV_FILE" "$key")
        [ -z "$path" ] || RESTORE_TRUSTED_DIRS+=("$path")
    done
}

restore_member_allowed() {
    local name="${1%/}" path rel
    # The local reset record is destination policy, never recoverable archive data, even when
    # an operator's configured data directory contains the installation itself.
    case "$name" in "${PWD#/}/.restore-paths" | "${PWD#/}/.restore-paths/"*) return 1 ;; esac
    for path in "${RESTORE_FIXED_PATHS[@]}"; do
        [ "$name" = "${path#/}" ] && return 0
    done
    for path in "${RESTORE_ALLOWED_DIRS[@]}"; do
        rel="${path#/}"
        case "$name" in "$rel" | "$rel"/*) return 0 ;; esac
    done
    return 1
}

restore_trap_signals() {
    trap 'trap "" HUP INT TERM; exit 129' HUP
    trap 'trap "" HUP INT TERM; exit 130' INT
    trap 'trap "" HUP INT TERM; exit 143' TERM
}

restore_discard_stage() {
    trap '' HUP INT TERM
    local stage="${RESTORE_STAGE_DIR:-}"
    restore_fixed_backups_finish rollback ||
        warn "Restore could not put some previous files back — they are kept beside their original names as .restore-old copies."
    [ -z "$stage" ] || rm -rf -- "$stage"
    RESTORE_STAGE_DIR=""
}

restore_fixed_backups_finish() {
    local entry path backup rc=0 action="$1"
    [ "${RESTORE_FIXED_KEEP:-}" != 1 ] || action=keep
    [ "$action" != keep ] || RESTORE_FIXED_KEEP=1
    for entry in ${RESTORE_FIXED_BACKUPS[@]+"${RESTORE_FIXED_BACKUPS[@]}"}; do
        path="${entry%%$'\t'*}" backup="${entry#*$'\t'}"
        if [ "$action" = keep ]; then
            [ -z "$backup" ] || sudo rm -f -- "$backup" || warn "Could not remove $backup, the copy of $path from before the restore — delete it by hand."
        elif [ -n "$backup" ]; then
            [ -e "$backup" ] || continue
            sudo mv -f -- "$backup" "$path" || {
                rc=1
                warn "Restore could not put $path back — it is kept as $backup."
            }
        else
            sudo rm -f -- "$path" || warn "Restore could not remove $path, which it had added — it still holds the archive's version."
        fi
    done
    RESTORE_FIXED_BACKUPS=() RESTORE_FIXED_KEEP=""
    return "$rc"
}

restore_exit_cleanup() {
    restore_discard_stage
    [ "${RESTORE_COMMIT_STARTED:-0}" -eq 1 ] &&
        warn "Restore did not finish and is not complete. Run restore again."
    return 0
}

restore_destination_safe() {
    local path="$1" kind="$2" probe="$1"
    [ ! -L "$path" ] || return 1
    if [ -e "$path" ]; then
        if [ "$kind" = dir ]; then [ -d "$path" ]; else [ -f "$path" ]; fi || return 1
    fi
    probe=$(dirname "$probe")
    while [ "$probe" != / ]; do
        [ ! -L "$probe" ] || return 1
        { [ ! -e "$probe" ] || [ -d "$probe" ]; } || return 1
        probe=$(dirname "$probe")
    done
}

restore_staged_members_safe() {
    local root staged_root source rel destination kind
    for root in "${RESTORE_ALLOWED_DIRS[@]}"; do
        staged_root="$RESTORE_STAGE_DIR/${root#/}"
        [ ! -d "$staged_root" ] || while IFS= read -r -d '' source; do
            rel="${source#"$staged_root"/}"
            destination="$root/$rel"
            if [ -d "$source" ]; then kind="dir"; else kind="file"; fi
            restore_destination_safe "$destination" "$kind" || return 1
        done < <(find "$staged_root" -mindepth 1 -print0)
    done
}

# An archive may carry generated files for round-trip compatibility, but they are never policy
# inputs. Keep only the few opaque values that cannot be recovered from config.json or the data
# trees, validate them as single-line generated values, then use the normal writers to rebuild
# .env and Caddyfile from the staged, validated config. This runs before any live path is touched.
restore_canonicalize_derived() { # <staged-config> <staged-env> <staged-caddy>
    local staged_cfg="$1" staged_env="$2" staged_caddy="$3" seed="${2}.canonical"
    local key value count kind decoded dash_password dash_fp_ok=0
    dash_password=$(jq -r '.dashboard.auth.password // ""' "$staged_cfg") || return 1
    : >"$seed" || return 1
    while read -r key kind; do
        if [ "$key" = PROXY_STRATUM_PASSWORD ] && [ "$(jq -r '.p2pool.stratum_password // ""' "$staged_cfg")" != auto ]; then continue; fi
        count=0
        [ ! -f "$staged_env" ] || count=$(grep -c "^${key}=" "$staged_env" 2>/dev/null || true)
        [ "$count" -le 1 ] || return 1
        [ "$count" -eq 1 ] || continue
        value=$(env_get_file "$staged_env" "$key")
        case "$kind" in
        hex24) [[ "$value" =~ ^[0-9a-f]{24}$ ]] || return 1 ;;
        hex32) [[ "$value" =~ ^[0-9a-f]{32}$ ]] || return 1 ;;
        dashfp)
            # Same rule as the render path: a hash is reused only while its fingerprint matches the
            # configured password. A stale pair is dropped so the render rehashes the password.
            [ -n "$dash_password" ] && [ "$value" = "$(printf '%s' "$dash_password" | sha256_hex)" ] || continue
            dash_fp_ok=1
            ;;
        optional_hex24) [[ -z "$value" || "$value" =~ ^[0-9a-f]{24}$ ]] || return 1 ;;
        onion) [[ "$value" =~ ^(placeholder|[a-z2-7]{56}\.onion)$ ]] || return 1 ;;
        client) [[ "$value" =~ ^(placeholder|[A-Z2-7]{52})$ ]] || return 1 ;;
        bcrypt)
            [ "$dash_fp_ok" -eq 1 ] || continue
            # A 60-byte bcrypt string is exactly 80 base64 characters; openssl alone ignores junk.
            # A hash that is not well-formed (an older release's, or a damaged one) is dropped, not
            # refused, so the render hashes the restored password again and the archive still restores.
            [[ "$value" =~ ^[A-Za-z0-9+/]{80}$ ]] || continue
            decoded=$(printf '%s' "$value" | openssl base64 -d -A 2>/dev/null) || continue
            [[ "$decoded" =~ ^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$ ]] || continue
            ;;
        bool) [[ "$value" =~ ^(true|false)$ ]] || return 1 ;;
        esac
        printf '%s=%s\n' "$key" "$value" >>"$seed" || return 1
    done <<'EOF'
PROXY_AUTH_TOKEN hex24
WALLET_RPC_PASSWORD hex24
TARI_WALLET_PASSWORD hex32
PROXY_STRATUM_PASSWORD optional_hex24
MONERO_ONION_ADDRESS onion
TARI_ONION_ADDRESS onion
P2POOL_ONION_ADDRESS onion
DASHBOARD_ONION_ADDRESS onion
DASHBOARD_ONION_CLIENT_PUBKEY client
DASHBOARD_ONION_CLIENT_PRIVKEY client
DASHBOARD_AUTH_PW_FP dashfp
DASHBOARD_AUTH_HASH_B64 bcrypt
DEPLOYMENT_COMPLETED bool
EOF
    if ! PITHEAD_CONFIG_SET=1 PITHEAD_CONFIG_RESTORED=1 PITHEAD_CONFIG_RESTORED_FIREWALL=1 PITHEAD_CONFIG_FILE="$staged_cfg" PITHEAD_ENV_FILE="$seed" PITHEAD_CADDY_FILE="$staged_caddy" \
        bash -c 'source "$1" && parse_and_validate_config >/dev/null && load_preserved_state && DEPLOYMENT_COMPLETED=$(env_get DEPLOYMENT_COMPLETED) && resolve_dashboard_host && render_env "$PITHEAD_ENV_DRYRUN" >/dev/null && mv -f -- "$PITHEAD_ENV_DRYRUN" "$ENV_FILE" && generate_caddyfile "$PITHEAD_CADDY_FILE" false >/dev/null' \
        _ "${BASH_SOURCE[0]}"; then
        rm -f -- "$seed" "$staged_caddy"
        return 1
    fi
    mv -f -- "$seed" "$staged_env"
}

restore_drops_firewall_opt_out() {
    is_appliance && [ "$(normalize_bool "$(config_bool '.network.tor_egress_firewall' true "$1" 2>/dev/null)")" != true ]
}

restore_stage_archive() {
    local archive="$1" encrypted="$2" pass="$3" names details name unsafe=0
    local staged_cfg staged_env staged_caddy paths_file err="" path trusted match env_path i=0 firewall_dropped=0
    local keys=(MONERO_DATA_DIR TARI_DATA_DIR P2POOL_DATA_DIR TOR_DATA_DIR DASHBOARD_DATA_DIR)
    restore_collect_destinations
    names=$(restore_archive_stream "$archive" "$encrypted" "$pass" | tar -tzf -) ||
        error "Archive fails integrity verification (tampered or truncated) — nothing was restored."
    details=$(restore_archive_stream "$archive" "$encrypted" "$pass" | tar -tvzf -) ||
        error "Archive fails integrity verification (tampered or truncated) — nothing was restored."
    if printf '%s\n' "$names" | grep -qE '^/|(^|/)(\.|\.\.)(/|$)|//' ||
        printf '%s\n' "$details" | grep -qEv '^[-d]'; then
        error "Archive contains unsafe paths, links, or special files — nothing was restored."
    fi

    if ! (umask 077 && restore_archive_stream "$archive" "$encrypted" "$pass" |
        tar --no-same-owner --no-same-permissions -xzf - -C "$RESTORE_STAGE_DIR"); then
        restore_discard_stage
        error "Could not stage the verified archive — nothing was restored."
    fi
    find "$RESTORE_STAGE_DIR" -type d -exec chmod 700 {} + &&
        find "$RESTORE_STAGE_DIR" -type f -exec chmod 600 {} + || {
        restore_discard_stage
        error "Could not secure the staged archive — nothing was restored."
    }
    staged_cfg="$RESTORE_STAGE_DIR/${RESTORE_FIXED_PATHS[0]#/}"
    staged_env="$RESTORE_STAGE_DIR/${RESTORE_FIXED_PATHS[1]#/}"
    staged_caddy="$RESTORE_STAGE_DIR/${RESTORE_FIXED_PATHS[2]#/}"
    paths_file="$RESTORE_STAGE_DIR/.validated-data-paths"
    err=$(restore_config_version_error "$staged_cfg")
    if [ -n "$err" ]; then
        restore_discard_stage
        error "$err"
    fi
    ! restore_drops_firewall_opt_out "$staged_cfg" || firewall_dropped=1
    if [ ! -f "$staged_cfg" ] || [ ! -f "$staged_env" ] || { [ -e "$staged_caddy" ] && [ ! -f "$staged_caddy" ]; } ||
        ! err=$(PITHEAD_CONFIG_SET=1 PITHEAD_CONFIG_RESTORED=1 PITHEAD_CONFIG_RESTORED_FIREWALL=1 PITHEAD_CONFIG_FILE="$staged_cfg" PITHEAD_ENV_FILE="$staged_env" RESTORE_PATH_FILE="$paths_file" bash -c \
            "source '${BASH_SOURCE[0]}' && parse_and_validate_config >/dev/null && printf '%s\\0' \"\$MONERO_DIR\" \"\$TARI_DIR\" \"\$P2POOL_DIR\" \"\$TOR_DATA_DIR\" \"\$DASHBOARD_DIR\" >\"\$RESTORE_PATH_FILE\"" 2>&1); then
        restore_discard_stage
        error "Archive does not contain a valid Pithead configuration — nothing was restored. $(tail -c 500 <<<"$err")"
    fi
    [ "$firewall_dropped" -eq 0 ] || warn "network.tor_egress_firewall=false is not allowed on the appliance: the firewall stays enforced."

    RESTORE_ALLOWED_DIRS=()
    while IFS= read -r -d '' path; do
        match=0
        for trusted in "${RESTORE_TRUSTED_DIRS[@]}"; do [ "$path" != "$trusted" ] || match=1; done
        if [ "$match" -ne 1 ]; then
            restore_discard_stage
            error "Archive targets a data directory that is not configured on this appliance — nothing was restored. Configure the destination first, then retry."
        fi
        RESTORE_ALLOWED_DIRS+=("$path")
        env_path=$(env_get_file "$staged_env" "${keys[$i]}")
        [ -z "$env_path" ] || [ "$env_path" = "$path" ] || unsafe=1
        i=$((i + 1))
    done <"$paths_file"
    rm -f -- "$paths_file"
    [ "$i" -eq 5 ] || unsafe=1
    while IFS= read -r name; do restore_member_allowed "$name" || unsafe=1; done <<<"$names"
    if [ "$unsafe" -ne 0 ]; then
        restore_discard_stage
        error "Archive contains files or data paths outside this appliance's validated restore set — nothing was restored."
    fi
    if ! restore_canonicalize_derived "$staged_cfg" "$staged_env" "$staged_caddy"; then
        restore_discard_stage
        error "Archive contains invalid generated identity or secret state — nothing was restored."
    fi
}

restore_recheck_destinations() {
    local restore_paths_snapshot=("${RESTORE_ALLOWED_DIRS[@]}") path trusted match
    restore_collect_destinations
    for path in "${restore_paths_snapshot[@]}"; do
        match=0
        for trusted in "${RESTORE_TRUSTED_DIRS[@]}"; do [ "$path" != "$trusted" ] || match=1; done
        [ "$match" -eq 1 ] || {
            restore_discard_stage
            error "Restore destinations changed while the archive was being checked — nothing was restored. Retry against the current configuration."
        }
    done
    RESTORE_ALLOWED_DIRS=("${restore_paths_snapshot[@]}")
    for path in "${RESTORE_FIXED_PATHS[@]}"; do
        restore_destination_safe "$path" file || {
            restore_discard_stage
            error "Restore refused an unsafe fixed-file destination — nothing was restored. Replace destination symlinks or non-directory parents, then retry."
        }
    done
    for path in "${RESTORE_ALLOWED_DIRS[@]}"; do
        restore_destination_safe "$path" dir || {
            restore_discard_stage
            error "Restore refused an unsafe data-directory destination — nothing was restored. Replace destination symlinks or non-directory parents, then retry."
        }
    done
    restore_staged_members_safe || {
        restore_discard_stage
        error "Restore refused a redirected path inside a data directory — nothing was restored. Remove destination symlinks, then retry."
    }
}

restore_commit_stage() {
    local path rel owner_uid owner_gid backup
    RESTORE_FIXED_BACKUPS=() RESTORE_FIXED_KEEP=""
    if ! owner_uid=$(id -u "$REAL_USER") || ! owner_gid=$(id -g "$REAL_USER"); then
        restore_discard_stage
        error "Restore could not resolve the invoking operator's ownership — nothing was restored."
    fi
    for path in "${RESTORE_FIXED_PATHS[@]}"; do
        rel="${path#/}"
        local mode=600
        [ "$path" != "$PWD/Caddyfile" ] || mode=644
        [ -e "$RESTORE_STAGE_DIR/$rel" ] || continue
        backup=""
        if [ -e "$path" ] && ! { backup=$(sudo mktemp "$path.restore-old.XXXXXXXXXX") && sudo cp -a -- "$path" "$backup"; }; then
            [ -z "$backup" ] || sudo rm -f -- "$backup" || warn "Could not remove $backup, a partial copy of $path — delete it by hand."
            restore_discard_stage
            error "Restore could not keep a copy of $path — nothing more was restored."
        fi
        RESTORE_FIXED_BACKUPS+=("$path"$'\t'"$backup")
        sudo_install_file "$RESTORE_STAGE_DIR/$rel" "$path" "$mode" "$owner_uid:$owner_gid" || {
            restore_discard_stage
            error "Restore failed while committing $path; inspect the destination before retrying."
        }
        RESTORE_COMMIT_STARTED=1
    done
    for path in "${RESTORE_ALLOWED_DIRS[@]}"; do
        rel="${path#/}"
        if [ "$path" = "${RESTORE_ALLOWED_DIRS[4]}" ] && [ -f "$RESTORE_STAGE_DIR/$rel/mining_data.db" ]; then
            sudo rm -f -- "$path/mining_data.db-wal" "$path/mining_data.db-shm" "$path/mining_data.db-journal" || {
                restore_discard_stage
                error "Restore could not discard the previous dashboard database sidecars; keep the stack stopped and inspect the destination before retrying."
            }
        fi
        # This explicit recovery command makes the archive win collisions. The wizard setup
        # path intentionally preserves existing chain files; see docs/operations.md's
        # "Restore collision rules" for the different operational intent.
        [ ! -d "$RESTORE_STAGE_DIR/$rel" ] || { sudo mkdir -p "$path" && sudo cp -a --remove-destination "$RESTORE_STAGE_DIR/$rel"/. "$path"/; } || {
            restore_discard_stage
            error "Restore failed while committing $path; inspect the destination before retrying."
        }
    done
    restore_fixed_backups_finish keep
    sudo rm -f -- "${RESTORE_ALLOWED_DIRS[3]}/state" || {
        restore_discard_stage
        error "Restore committed data but could not discard Tor circuit state; keep the stack stopped and remove the state before starting Tor."
    }
    restore_discard_stage
}
