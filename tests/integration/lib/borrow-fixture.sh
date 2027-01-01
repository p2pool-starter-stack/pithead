# shellcheck shell=bash

FAILOVER_POOL_PORT=3399
MINER_WORKER_NAME=

repoint_miner() {
    on_miner "
        jq --arg b '$BENCH_HOST' '
            (.pools |= map(select((.[\"rig-id\"] // \"\") != \"pithead-e2e-failover\")))
            | (if any(.pools[]?; .url | ascii_downcase | contains(\$b)) then .
             else .pools = ([ (.pools[0]) + {url: (\$b + \":3333\"), tls: false, daemon: false, \"rig-id\": \"pithead-e2e\"} ] + .pools) end)
            | .pools |= ([.[] | select(.url | ascii_downcase | contains(\$b))] + [.[] | select(.url | ascii_downcase | contains(\$b) | not)])' \
            '$MINER_XMRIG_CONFIG' | bash -c '$MINER_CFG_INSTALL' _ '$MINER_XMRIG_CONFIG'
    " || return 1
    local primary
    primary="$(on_miner "jq -r '.pools[0].url' '$MINER_XMRIG_CONFIG'")"
    [ -n "$primary" ] && step "miner primary pool is now: $primary"
    MINER_WORKER_NAME="$(on_miner "jq -r '.pools[0] | ([.[\"rig-id\"], .user] | map(select(type == \"string\" and . != \"\")) | first // empty) | select(. != \"-\")' '$MINER_XMRIG_CONFIG'")" || {
        MINER_WORKER_NAME=
        warn "could not read the bench pool's worker identity from $MINER_XMRIG_CONFIG"
        return 1
    }
    [[ "$MINER_WORKER_NAME" =~ ^[A-Za-z0-9._:@+-]+$ ]] || {
        MINER_WORKER_NAME=
        warn "the bench pool carries no usable rig-id or user; worker gates count proxy workers instead"
    }
    case "$primary" in
    "$BENCH_HOST":* | *"://$BENCH_HOST":*) ;;
    *)
        warn "primary pool ($primary) is not the test bench — refusing to arm worker-dependent phases"
        return 1
        ;;
    esac
    miner_reload
}

failover_miner_pool() {
    on_miner "
        jq --arg b '$BENCH_HOST' --arg f '$BENCH_HOST:$1' '
            [.pools[] | select(.url | ascii_downcase | contains(\$b))] as \$here
            | .pools = ([ (\$here[0] + {url: \$f, \"rig-id\": \"pithead-e2e-failover\"} | del(.pass)) ] + .pools)' \
            '$MINER_XMRIG_CONFIG' | bash -c '$MINER_CFG_INSTALL' _ '$MINER_XMRIG_CONFIG'
    " || return 1
    miner_reload && wait_for 60 2 "the failed-over miner service" miner_service_active
}

MINER_CFG_INSTALL='staged=$(mktemp "$1.e2e-stage.XXXXXX") || exit 1
trap "rm -f \"\$staged\"" EXIT
cat >"$staged" && jq -e . "$staged" >/dev/null && chmod 600 "$staged" && mv "$staged" "$1"'

borrowed_stratum_pools() {
    jq -e --arg b "$1" --argjson tls "$2" --arg fp "$3" --rawfile p "$4" --arg port "$5" '
        def bench: (.url // "" | ascii_downcase | sub("^[a-z][a-z0-9+.-]*://"; "")) == (($b | ascii_downcase) + ":" + $port);
        def current: .pass == $p and (.tls // false) == $tls and (if $tls then .["tls-fingerprint"] == $fp else (.["tls-fingerprint"] // null) == null end);
        if any(.pools[]?; bench) | not then error("no pool points at the bench stratum")
        elif all(.pools[] | select(bench); current) then .
        else .pools |= map(if bench then .pass = $p | .tls = $tls | (if $tls then .["tls-fingerprint"] = $fp else del(.["tls-fingerprint"]) end) else . end) end'
}

borrowed_stratum_env() {
    on_bench "sed -n 's/^$1=//p' '$E2E_DIR/.env'" | tail -n 1
}

rotate_borrowed_stratum_password() {
    [ "${CI_RIG_RECOVERY_HOLD:-0}" = 1 ] || return 1
    [ -n "${MINER_ROTATE_CFG_BACKUP:-}" ] || return 1
    local pass tls fp port current next
    pass="$(borrowed_stratum_env PROXY_STRATUM_PASSWORD)" && [ -n "$pass" ] || return 1
    tls="$(borrowed_stratum_env PROXY_STRATUM_TLS)" || return 1
    fp="$(borrowed_stratum_env STRATUM_TLS_FINGERPRINT)" || return 1
    if [ "$tls" = true ]; then
        [[ "$fp" =~ ^[0-9a-f]{64}$ ]] || return 1
    else
        tls=false
    fi
    port="$(borrowed_stratum_env STRATUM_PORT)" || return 1
    port="${port:-3333}"
    [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
    current="$(on_miner "cat '$MINER_XMRIG_CONFIG'")" || return 1
    next="$(printf '%s' "$current" | borrowed_stratum_pools "$BENCH_HOST" "$tls" "$fp" <(printf '%s' "$pass") "$port")" || return 1
    [ "$(printf '%s' "$current" | jq -S .)" != "$(printf '%s' "$next" | jq -S .)" ] || return 0
    on_miner "test -e '$MINER_ROTATE_CFG_BACKUP' || cp -a '$MINER_XMRIG_CONFIG' '$MINER_ROTATE_CFG_BACKUP'" || return 1
    printf '%s\n' "$next" | on_miner "bash -c '$MINER_CFG_INSTALL' _ '$MINER_XMRIG_CONFIG'" || return 1
    [ "$(on_miner "cat '$MINER_XMRIG_CONFIG'" | jq -S .)" = "$(printf '%s' "$next" | jq -S .)" ] || return 1
    miner_reload
}

restore_borrowed_stratum_password() {
    local backup
    [ -n "${MINER_ROTATE_CFG_BACKUP:-}" ] || return 0
    backup="$(on_miner "if test -e '$MINER_ROTATE_CFG_BACKUP'; then echo present; else echo absent; fi")" || return 1
    case "$backup" in
    absent) ;;
    present) restore_miner_config "$MINER_ROTATE_CFG_BACKUP" || return 1 ;;
    *) return 1 ;;
    esac
    MINER_ROTATE_CFG_BACKUP=""
}

# Keep the recovery anchor until both the exact bytes and the miner service verify.
restore_miner_config() { # <backup>
    on_miner "cp -a '$1' '$MINER_XMRIG_CONFIG' && chmod 600 '$MINER_XMRIG_CONFIG' && cmp -s '$1' '$MINER_XMRIG_CONFIG'" || return 1
    miner_reload && wait_for 60 2 "the restored miner service" miner_service_active || return 1
    on_miner "cmp -s '$1' '$MINER_XMRIG_CONFIG' && rm -f '$1'"
}

miner_service_active() {
    on_miner 'sudo -n systemctl is-active --quiet xmrig || systemctl --user is-active --quiet xmrig'
}

handle_borrow_rearm() { # <request> <ack> <run-id>
    local request="$1" ack="$2" run_id="$3" action record owner sequence extra
    record="$(on_bench "cat '$request'")" || return 1
    read -r owner action sequence extra <<<"$record"
    [ "$owner" = "$run_id" ] && [[ "$sequence" =~ ^[0-9]+$ ]] && [ -z "$extra" ] || return 1
    case "$action" in
    rotate-stratum)
        step "rotating the reserved miner's temporary stratum credential…"
        MINER_ROTATE_CFG_BACKUP="$MINER_XMRIG_CONFIG.e2e-rotate.$run_id"
        rotate_borrowed_stratum_password && wait_for 60 2 "the rotated miner service" miner_service_active || return 1
        printf '%s' "$record" | on_bench "cat > '$ack.tmp' && mv '$ack.tmp' '$ack'"
        return
        ;;
    restore-stratum)
        step "restoring the reserved miner's temporary stratum credential…"
        restore_borrowed_stratum_password || return 1
        printf '%s' "$record" | on_bench "cat > '$ack.tmp' && mv '$ack.tmp' '$ack'"
        return
        ;;
    rearm)
        step "RigForge changed rendered miner state; reapplying the borrowed-pool fixture (#1994)…"
        local attempt
        for attempt in 1 2 3 4; do
            repoint_miner || return 1
            wait_workers "$WORKERS" 60 "$MINER_WORKER_NAME" && break
            [ "$attempt" = 4 ] && return 1
            warn "re-arm attempt $attempt: the borrowed rig did not reach the test bench; restarting it again"
        done
        printf '%s' "$record" | on_bench "cat > '$ack.tmp' && mv '$ack.tmp' '$ack'"
        return
        ;;
    failover-pool)
        step "moving the reserved miner to the harness's second pool…"
        failover_miner_pool "$FAILOVER_POOL_PORT" || return 1
        printf '%s' "$record" | on_bench "cat > '$ack.tmp' && mv '$ack.tmp' '$ack'"
        return
        ;;
    *) return 1 ;;
    esac
}

# shellcheck disable=SC2016
miner_reload() {
    on_miner '
        mainpid() { systemctl "$1" show -p MainPID --value xmrig 2>/dev/null; }
        moved() {
            for _ in 1 2 3 4 5 6 7 8 9 10; do
                now=$(mainpid "$1")
                [ -n "$now" ] && [ "$now" != 0 ] && [ "$now" != "$2" ] && return 0
                sleep 1
            done
            return 1
        }
        reload() {
            old=$(mainpid --system) || old=
            if [ -n "$old" ]; then
                if sudo -n systemctl restart xmrig >/dev/null 2>&1; then
                    moved --system "$old"
                    return
                fi
                if sudo -n -l systemctl start xmrig >/dev/null 2>&1 && sudo -n systemctl stop xmrig >/dev/null 2>&1; then
                    sudo -n systemctl start xmrig >/dev/null 2>&1 || sudo -n systemctl start xmrig >/dev/null 2>&1 && moved --system "$old"
                    return
                fi
            fi
            old=$(mainpid --user) || old=
            [ -n "$old" ] && systemctl --user restart xmrig >/dev/null 2>&1 && moved --user "$old"
        }
        reload
    '
}

wait_workers() {
    local want="$1" deadline=$(($(date +%s) + ${2:-180})) name="${3:-}" got snap first="" base="" filter
    [ -z "$name" ] || want=1
    filter='env.n as $n | (if $n == "" then .proxy_workers // 0 else
        [.workers[]? | select(.name == $n and .status == "online") | {s: (.mining.state // "unknown"), a: (.accepted // 0)}] as $w
        | if any($w[]; .s == "mining_here") then "H"
          elif any($w[]; .s == "unknown") then "U\([$w[] | select(.s == "unknown") | .a] | max)"
          else 0 end end) as $g | "\($g) \(.last_update // "")"'
    while :; do
        got="$(printf '%s\n%s' "$name" "$filter" | on_bench 'IFS= read -r n; f=$(cat); curl -fsS --max-time 8 http://127.0.0.1:8000/api/state 2>/dev/null | n="$n" jq -r "$f" 2>/dev/null' || echo 0)"
        snap=""
        case "$got" in *" "*) snap="${got#* }" ;; esac
        got="${got%% *}"
        [ -n "$first" ] || first="$snap"
        [ -n "$snap" ] && [ "$snap" != "$first" ] || got=0
        case "$got" in
        H) got=1 ;;
        U*)
            got="${got#U}"
            if [ -n "$base" ] && [ "$got" -gt "$base" ] 2>/dev/null; then got=1; else base="$got" got=0; fi
            ;;
        esac
        [ -n "$got" ] && [ "$got" -ge "$want" ] 2>/dev/null && {
            ok "$got worker(s) mining through the test bench${name:+ (the borrowed rig)}"
            return 0
        }
        [ "$(date +%s)" -ge "$deadline" ] && {
            warn "only $got worker(s)${name:+ for the borrowed rig} connected after $((${2:-180}))s (wanted $want)"
            return 1
        }
        sleep 8
    done
}
