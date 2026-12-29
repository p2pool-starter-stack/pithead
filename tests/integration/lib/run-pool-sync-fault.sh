# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

# Run in one target shell so EXIT restoration covers failure and signal termination.
p2pool_sidechain_sync_snippet() {
    cat <<'PROBE'
    set -euo pipefail
    curl() { case "$*" in *http://127.0.0.1:8000/*) command curl --header @<(printf 'X-Pithead-Proxy-Secret: %s\n' "$(docker exec dashboard printenv DASHBOARD_PROXY_SECRET)") "$@" ;; *) command curl "$@" ;; esac; }
    file=$1/stats/pool/stats
    stratum=$1/stats/local/stratum
    scratch=$(mktemp -d "${TMPDIR:?runner scratch required}/pithead-p2pool-sync.XXXXXX")
    backup=$scratch/original
    sbackup=$scratch/stratum-saved
    saved=false
    ssaved=false
    share_t0=
    dash_db() {
        docker exec dashboard python3 -c 'import sqlite3,sys
c=sqlite3.connect("/data/mining_data.db",timeout=10)
cur=c.execute(sys.argv[1],(float(sys.argv[2]),))
print(cur.fetchone()[0] if cur.description else cur.rowcount)
c.commit()' "$1" "$2"
    }
    restart=false
    cleanup() {
        rc=$?
        trap - EXIT
        restored=true
        if [ "$saved" = true ]; then
            if ! sudo -n cp -p -- "$backup" "$file" || ! sudo -n cmp -s -- "$backup" "$file"; then
                restored=false
                rc=1
            fi
        fi
        if [ "$ssaved" = true ]; then
            if ! sudo -n cp -p -- "$sbackup" "$stratum" || ! sudo -n cmp -s -- "$sbackup" "$stratum"; then
                restored=false
                rc=1
            fi
        fi
        if [ -n "$share_t0" ]; then
            if ! removed=$(dash_db 'DELETE FROM shares WHERE ts >= ?' "$share_t0"); then
                restored=false
                rc=1
            elif [ "$removed" != 0 ]; then
                if ! docker compose restart dashboard >/dev/null 2>&1 || ! dashboard_back; then
                    restored=false
                    rc=1
                fi
            fi
        fi
        if [ "$restart" = true ]; then
            if ! docker compose start p2pool >/dev/null 2>&1 ||
                ! docker compose ps --services --status running | grep -Fxq p2pool; then
                restored=false
                rc=1
            fi
        fi
        if [ "$saved" = true ] && [ "$restored" = true ]; then
            printf '%s\n' 'p2pool-sync: original stats restored and p2pool running'
            sudo -n rm -rf -- "$scratch"
        else
            printf '%s\n' 'p2pool-sync: preparation or restoration failed' >&2
            # Preserve the backup for diagnosis if restoration failed.
            [ "$saved" = true ] || rm -rf -- "$scratch"
        fi
        exit "$rc"
    }
    dashboard_back() {
        local deadline
        deadline=$(($(date +%s) + 120))
        until curl -fsS --max-time 10 -o /dev/null http://127.0.0.1:8000/api/state; do
            [ "$(date +%s)" -lt "$deadline" ] || return 1
            sleep 3
        done
    }
    trap cleanup EXIT
    restart=true
    docker compose stop p2pool >/dev/null 2>&1
    sudo -n cp -p -- "$file" "$backup"
    saved=true
    printf '%s\n' '{"pool_statistics":{"hashRate":10000,"miners":870,"totalHashes":400000,"totalBlocksFound":50,"pplnsWeight":500000,"pplnsWindowSize":2160,"sidechainDifficulty":100000,"sidechainHeight":3}}' |
        sudo -n tee "$file" >/dev/null
    wait_sync() {
        local expected=$1 height=$2 deadline state
        deadline=$(($(date +%s) + 90))
        while :; do
            if state=$(curl -fsS --max-time 10 http://127.0.0.1:8000/api/state) &&
                jq -e --argjson expected "$expected" --argjson height "$height" \
                    '.pool.syncing == $expected and .pool.sidechain_height == $height' <<<"$state" >/dev/null &&
                sudo -n cat "$file" | jq -e --argjson height "$height" \
                    '.pool_statistics.sidechainHeight == $height' >/dev/null; then
                return 0
            fi
            [ "$(date +%s)" -lt "$deadline" ] || return 1
            sleep 3
        done
    }
    wait_sync true 3
    printf '%s\n' 'p2pool-sync: bootstrap syncing=true with raw height 3'
    curl -fsS --max-time 10 -o "$scratch/overview.mjs" http://127.0.0.1:8000/static/app/overview.mjs
    grep -Fq 'P2Pool is syncing its sidechain' "$scratch/overview.mjs"
    printf '%s\n' 'p2pool-sync: served overview contains sidechain sync message'
    sudo -n cat "$file" | jq '.pool_statistics.sidechainHeight = 14973049 |
        .pool_statistics.sidechainDifficulty = 25000000 | .pool_statistics.hashRate = 2500000' >"$scratch/synced"
    sudo -n tee "$file" <"$scratch/synced" >/dev/null
    wait_sync false 14973049
    printf '%s\n' 'p2pool-sync: synced stats clear syncing=false'
    share_count() {
        curl -fsS --max-time 10 http://127.0.0.1:8000/api/state | jq -er '.shares_window.count'
    }
    write_pool_stats() {
        sudo -n cat "$file" | jq --argjson d "$1" --argjson h "$2" \
            '.pool_statistics.sidechainDifficulty = $d | .pool_statistics.sidechainHeight = $h' >"$scratch/synced"
        sudo -n tee "$file" <"$scratch/synced" >/dev/null
        wait_sync false "$2"
    }
    write_stratum() {
        sudo -n cat "$stratum" | jq --argjson n "$1" --argjson t "$(date +%s)" \
            '.shares_found = $n | .last_share_found_time = $t' >"$scratch/stratum-next"
        sudo -n tee "$stratum" <"$scratch/stratum-next" >/dev/null
    }
    expect_rows() {
        local rows
        rows=$(dash_db 'SELECT count(*) FROM shares WHERE ts >= ?' "$share_t0")
        if [ "$rows" != "$1" ]; then
            printf 'p2pool-share: %s: recorded %s rows, want %s\n' "$2" "$rows" "$1" >&2
            return 1
        fi
    }
    sudo -n cp -p -- "$stratum" "$sbackup"
    ssaved=true
    found=$(sudo -n cat "$stratum" | jq -r '.shares_found // 0')
    count=$(share_count)
    share_t0=$(($(date +%s) - 1))
    difficulty=$(dash_db 'SELECT CAST(COALESCE(MAX(difficulty), 0) AS INTEGER) FROM shares WHERE ts >= ?' $((share_t0 - 86400)))
    [ "$difficulty" -ge 25000000 ] || difficulty=25000000
    write_pool_stats 380951 40
    write_stratum $((found + 75))
    write_pool_stats 380951 41
    expect_rows 0 'bootstrap burst'
    after=$(share_count)
    [ "$after" -le "$count" ]
    printf '%s\n' 'p2pool-share: 75 low-difficulty bootstrap shares add nothing to shares in window'
    write_stratum $((found + 78))
    write_pool_stats "$difficulty" 14973050
    expect_rows 0 'join poll'
    printf '%s\n' 'p2pool-share: shares counted while joining the sidechain are not recorded'
    write_pool_stats "$difficulty" 14973051
    write_stratum $((found + 79))
    write_pool_stats "$difficulty" 14973052
    expect_rows 1 'share on the joined sidechain'
    printf '%s\n' 'p2pool-share: a share on the joined sidechain is recorded'
PROBE
}

fault_p2pool_sidechain_sync() {
    local pdir out rc
    pdir=$(env_on_box P2POOL_DATA_DIR)
    if [ -z "$pdir" ]; then
        it_fail "P2Pool sidechain sync fixture has a data dir (#3249)" "P2POOL_DATA_DIR is missing"
        return
    fi
    it_step "fault: inject P2Pool's initial sidechain stats while its writer is stopped (#3249)…"
    rc=0
    out=$(p2pool_sidechain_sync_snippet | rx "bash -s -- $(quote_arg "$pdir")" --stdin 2>&1) || rc=$?
    out=$(printf '%s\n' "$out" | redact)
    printf '%s\n' "$out" >"$OUT_DIR/p2pool-sidechain-sync.log"
    assert_rc "P2Pool sidechain sync fault and restoration (#3249)" "$rc" 0
    assert_contains "P2Pool bootstrap stats report syncing at raw height 3 (#3249)" "$out" \
        'p2pool-sync: bootstrap syncing=true with raw height 3'
    assert_contains "served overview explains P2Pool sidechain sync (#3249)" "$out" \
        'p2pool-sync: served overview contains sidechain sync message'
    assert_contains "P2Pool sidechain syncing clears with synced stats (#3249)" "$out" \
        'p2pool-sync: synced stats clear syncing=false'
    assert_contains "a low-difficulty share burst adds nothing to shares in window (#4592)" "$out" \
        'p2pool-share: 75 low-difficulty bootstrap shares add nothing to shares in window'
    assert_contains "shares counted while P2Pool joins its sidechain are not recorded (#4592)" "$out" \
        'p2pool-share: shares counted while joining the sidechain are not recorded'
    assert_contains "a share on the joined sidechain is still recorded (#4592)" "$out" \
        'p2pool-share: a share on the joined sidechain is recorded'
    assert_contains "P2Pool stats restored and writer restarted after sync fixture (#3249)" "$out" \
        'p2pool-sync: original stats restored and p2pool running'
}
