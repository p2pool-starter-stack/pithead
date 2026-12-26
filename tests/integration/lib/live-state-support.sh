# shellcheck shell=bash

capture_state_snapshots() { # <stateful mount TSV>
    local source type reflink parent base snap nonce prior covered kept=""
    nonce="$$-$(date +%s)"
    UPGRADE_STATE_SNAPSHOTS=""
    UPGRADE_STATE_VOLUMES=""
    UPGRADE_STATE_OLD_DIRS=""
    UPGRADE_SNAPSHOT_REASON=""
    while IFS=$'\t' read -r source type; do
        [ -n "$source" ] || continue
        if [[ "$source" != /* || "$source" = / ]]; then
            UPGRADE_SNAPSHOT_REASON="not-absolute"
            return 1
        fi
        covered=0
        while IFS= read -r prior; do
            [ -z "$prior" ] || case "$source/" in "$prior/"*) covered=1 ;; esac
        done <<<"$kept"
        [ "$covered" = 0 ] || continue
        parent="$(dirname "$source")" base="$(basename "$source")"
        snap="$parent/.pithead-live-$base-$nonce"
        reflink=always
        [ "$type" != volume ] || reflink=auto
        if ! rx "test -d $(quote_arg "$source")"; then
            UPGRADE_SNAPSHOT_REASON="not-a-directory:$base"
        elif rx "test -L $(quote_arg "$source")"; then
            UPGRADE_SNAPSHOT_REASON="is-a-symlink:$base"
        elif rx "test -e $(quote_arg "$snap")"; then
            UPGRADE_SNAPSHOT_REASON="snapshot-path-exists:$base"
        elif ! rx "sudo -n cp -a --reflink=$reflink -- $(quote_arg "$source") $(quote_arg "$snap")"; then
            UPGRADE_SNAPSHOT_REASON="copy-failed:$base"
            [ "$reflink" != always ] || UPGRADE_SNAPSHOT_REASON="reflink-copy-failed:$base"
        fi
        if [ -n "$UPGRADE_SNAPSHOT_REASON" ]; then
            rx "sudo -n rm -rf -- $(quote_arg "$snap")" >/dev/null 2>&1 || true
            cleanup_state_snapshots
            return 1
        fi
        kept+="${kept:+$'\n'}$source"
        UPGRADE_STATE_SNAPSHOTS+="${UPGRADE_STATE_SNAPSHOTS:+$'\n'}$source"$'\t'"$snap"
        [ "$reflink" != auto ] || UPGRADE_STATE_VOLUMES+="${UPGRADE_STATE_VOLUMES:+$'\n'}$source"
    done < <(printf '%s\n' "$1" | cut -f3,4 | LC_ALL=C sort -u) # C order: a parent sorts before its child
    [ -n "$UPGRADE_STATE_SNAPSHOTS" ] || UPGRADE_SNAPSHOT_REASON="${UPGRADE_SNAPSHOT_REASON:-no-stateful-mounts}"
    [ -n "$UPGRADE_STATE_SNAPSHOTS" ]
}

# The restore copies each mount back the way it was captured: always for a bind mount, auto only
# for a source the capture recorded as a named volume.
state_reflink_mode() { # <source>
    if printf '%s\n' "${UPGRADE_STATE_VOLUMES:-}" | grep -Fxq -- "$1"; then printf auto; else printf always; fi
}

restore_state_snapshots() {
    local source snap replacement old nonce journal=""
    nonce="$$-$(date +%s)"
    while IFS=$'\t' read -r source snap; do
        if [ -z "$source" ] || [ -z "$snap" ] || [[ "$source" != /* || "$source" = / || "$snap" != "$(dirname "$source")/.pithead-live-"* ]]; then
            cleanup_restore_replacements "$journal"
            return 1
        fi
        replacement="$source.pithead-restore-$nonce" old="$source.pithead-old-$nonce"
        rx "test -d $(quote_arg "$snap") && test ! -e $(quote_arg "$replacement") && test ! -e $(quote_arg "$old") && sudo -n cp -a --reflink=$(state_reflink_mode "$source") -- $(quote_arg "$snap") $(quote_arg "$replacement")" || {
            cleanup_restore_replacements "$journal"
            return 1
        }
        journal+="${journal:+$'\n'}$source"$'\t'"$replacement"$'\t'"$old"
    done <<<"$UPGRADE_STATE_SNAPSHOTS"
    while IFS=$'\t' read -r source replacement old; do
        # Record the entry BEFORE attempting the swap, never after. The swap can fail in the middle:
        # `mv source old` succeeds, `mv replacement source` fails, and the inner recovery
        # `mv old source` fails too — leaving the live path ABSENT and the only copy of the original
        # data at $old. Recording afterwards means that entry is missing from the very list
        # rollback_restored_state walks, so the one mount that actually needs undoing is the one
        # nothing undoes. Recording first can only over-describe, and rollback_restored_state
        # distinguishes "never swapped" from "swapped" by looking at the box.
        UPGRADE_STATE_OLD_DIRS="$source"$'\t'"$old${UPGRADE_STATE_OLD_DIRS:+$'\n'$UPGRADE_STATE_OLD_DIRS}"
        rx "sudo -n mv -- $(quote_arg "$source") $(quote_arg "$old") && { sudo -n mv -- $(quote_arg "$replacement") $(quote_arg "$source") || { sudo -n mv -- $(quote_arg "$old") $(quote_arg "$source"); false; }; }" || {
            rollback_restored_state
            cleanup_restore_replacements "$journal"
            return 1
        }
    done <<<"$journal"
}

cleanup_restore_replacements() { # <source/replacement/old TSV>
    local _source replacement _old
    while IFS=$'\t' read -r _source replacement _old; do
        [ -z "$replacement" ] || rx "sudo -n rm -rf -- $(quote_arg "$replacement")" >/dev/null 2>&1 || true
    done <<<"$1"
}

# Undo the swaps restore_state_snapshots recorded. Entries are recorded before their swap is
# attempted, so an entry may describe a swap that never happened ($old absent, live path intact) —
# that is a clean no-op, not a failure. An entry with $old absent AND the live path absent is the
# genuinely broken case and must stay loud: the data is somewhere the caller has to be told about.
rollback_restored_state() {
    local source old failed=0 replacement nonce
    nonce="$$-$(date +%s)"
    while IFS=$'\t' read -r source old; do
        [ -z "$old" ] || {
            replacement="$source.pithead-failed-$nonce"
            rx "if test -d $(quote_arg "$old"); then
                    test ! -e $(quote_arg "$replacement") || exit 1
                    if test -e $(quote_arg "$source"); then sudo -n mv -- $(quote_arg "$source") $(quote_arg "$replacement") || exit 1; fi
                    if sudo -n mv -- $(quote_arg "$old") $(quote_arg "$source"); then
                        test ! -e $(quote_arg "$replacement") || sudo -n rm -rf -- $(quote_arg "$replacement")
                    else
                        test ! -e $(quote_arg "$replacement") || sudo -n mv -- $(quote_arg "$replacement") $(quote_arg "$source")
                        exit 1
                    fi
                else
                    test -e $(quote_arg "$source")
                fi" || failed=1
        }
    done <<<"${UPGRADE_STATE_OLD_DIRS:-}"
    [ "$failed" != 0 ] || UPGRADE_STATE_OLD_DIRS=""
    return "$failed"
}

cleanup_state_snapshots() {
    local _source snap
    while IFS=$'\t' read -r _source snap; do
        [ -z "$snap" ] || rx "sudo -n rm -rf -- $(quote_arg "$snap")" >/dev/null 2>&1 || true
    done <<<"${UPGRADE_STATE_SNAPSHOTS:-}"
    while IFS=$'\t' read -r _source snap; do
        [ -z "$snap" ] || rx "sudo -n rm -rf -- $(quote_arg "$snap")" >/dev/null 2>&1 || true
    done <<<"${UPGRADE_STATE_OLD_DIRS:-}"
}

derived_state_fingerprint() {
    rx 'set -euo pipefail; source ./pithead; d=""; declare -F control_unit_dir >/dev/null && d=$(control_unit_dir); { for p in .env Caddyfile; do [ -f "$p" ] && sha256sum "$p" || exit 1; done; [ -d build ] || exit 1; find build -type f -exec sha256sum {} +; for p in "$d/pithead-control.path" "$d/pithead-control.service" /run/systemd/system/ssh.service.d/pithead.conf /run/pithead-ssh/authorized_keys; do if [ -f "$p" ]; then sudo -n sha256sum "$p" || exit 1; else echo "absent $p"; fi; done; systemctl show -p UnitFileState --value pithead-control.path; systemctl show -p ActiveState --value pithead-control.path; sudo -n passwd -S root | awk "{print \$2}"; } | sort | sha256sum | cut -d" " -f1'
}

reset_control_units_for_render() { # [dir of the release that may have installed them]
    rx "[ \"\$(uname -s)\" = Linux ] || exit 0; ask() { (cd \"\$1\" 2>/dev/null && bash -c 'source ./pithead >/dev/null 2>&1 </dev/null; declare -F control_unit_dir >/dev/null && control_unit_dir' 2>/dev/null); }; d=\$(ask .) || d=\$(ask $(quote_arg "${1:-.}")) || exit 0; [ -n \"\$d\" ] || exit 0; sudo -n systemctl disable --now pithead-control.path >/dev/null 2>&1 || true; sudo -n rm -f \"\$d/pithead-control.path\" \"\$d/pithead-control.service\" && sudo -n systemctl daemon-reload"
}

dashboard_durable_rows() { # <fixed capture epoch> [--baseline-schema]
    local payload require=--require-current-schema
    [ "${2:-}" != --baseline-schema ] || require=""
    payload="$(base64 <"$HERE/lib/migration-state-probe.py" | tr -d '\n')"
    rx "printf %s $(quote_arg "$payload") | base64 -d | docker exec -i dashboard python3 - $require $(quote_arg "$1")" 2>/dev/null
}

archived_dashboard_durable_rows() { # <archive> <fixed capture epoch>
    local payload
    payload="$(base64 <"$HERE/lib/migration-state-probe.py" | tr -d '\n')"
    rx "d=\$(mktemp -d); cleanup() { rm -rf \"\$d\"; }; trap cleanup EXIT; member=\$(tar -tzf $(quote_arg "$1") | grep '/mining_data.db$'); [ \$(printf '%s\\n' \"\$member\" | grep -c .) = 1 ] && tar -xOf $(quote_arg "$1") \"\$member\" >\"\$d/db\" && printf %s $(quote_arg "$payload") | base64 -d | python3 - $(quote_arg "$2") \"\$d/db\"" 2>/dev/null
}

# Every comparison of durable rows here spans a dashboard recreate (a data_dir carry, an image
# upgrade, the rollback after it), and a recreated dashboard rewrites the volatile kv_store keys
# within seconds: their shape reflects what the new process has seen, not what was carried (#2421).
# So those lines are left out on both sides, in one place. The kv_store-key lines still require
# every key, volatile ones included, to arrive, and kv_store-stable still requires every stable value.
carried_rows() { grep -v '^kv_store-volatile-shape[: ]' || true; }
telemetry_rows_continue() { # <before-lines> <after-lines>
    [ -n "$1" ] && [ -z "$(comm -23 <(printf '%s\n' "$1" | carried_rows | sort) <(printf '%s\n' "$2" | carried_rows | sort))" ]
}

proxy_active_route() {
    rx "docker exec dashboard python3 -c 'import json;from mining_dashboard.client.xmrig_proxy_client import XMRigProxyClient;from mining_dashboard.config.config import PROXY_HOST,PROXY_API_PORT,PROXY_AUTH_TOKEN;c=XMRigProxyClient(PROXY_HOST,PROXY_API_PORT,PROXY_AUTH_TOKEN).get_config();p=next((p for p in c.get(\"pools\",[]) if p.get(\"enabled\")),{});print(json.dumps({\"url\":p.get(\"url\",\"\"),\"socks5\":p.get(\"socks5\",\"\")}))' 2>/dev/null"
}
proxy_active_pool() { proxy_active_route | jq -r '.url // empty' 2>/dev/null; }
proxy_active_socks5() { proxy_active_route | jq -r '.socks5 // empty' 2>/dev/null; }

_pred_proxy_route() { # <mode-substring> <active-pool-url>
    local st
    st="$(api_state)"
    [[ "$(jq_get "$st" '.hashrate.mode_name')" == *"$1"* ]] &&
        [ "$(proxy_active_pool)" = "$2" ] &&
        [ "$(jq_get "$st" '.proxy_workers')" -gt 0 ] 2>/dev/null
}

_pred_xvb_feed_fresh() {
    local st ts
    st="$(api_state)"
    ts="$(rx 'curl -fsS --max-time 8 http://127.0.0.1:8000/api/xvb-standby 2>/dev/null' | jq -r '(.ts // 0) | floor' 2>/dev/null)"
    [ "$(jq_get "$st" '.hashrate.xvb_stale')" = "false" ] &&
        [ "${ts:-0}" -gt "$XVB_FEED_TS_BEFORE" ] 2>/dev/null
}

_pred_xvb_routed_visible() {
    local st routed
    st="$(api_state)"
    routed="$(jq_get "$st" '.hashrate.xvb_routed_1h')"
    [[ "$(jq_get "$st" '.hashrate.mode_name')" == *XVB* ]] &&
        [ "$(jq_get "$st" '.shares_window.count')" -gt 0 ] 2>/dev/null &&
        [ -n "$routed" ] && [ "$routed" != "0.00 H/s" ]
}

first_party_ref_shapes() { # <service/ref lines> -> service:reason for each ref first_party_registry refuses
    local service ref repo image registry found=""
    while read -r service ref; do
        [ -n "$service" ] || continue
        [ -n "$ref" ] || {
            printf '%s:no-ref\n' "$service"
            continue
        }
        repo="${ref%@*}"
        image="${repo##*/}"
        registry="${repo%/*}"
        # No trailing :tag is not a gap of its own: a container engine reporting a compound
        # tag@digest reference back as a bare digest is normal (first_party_registry's comment),
        # so only the base image name is checked here, matching that function.
        case "$service:${image%%:*}" in
        tor:pithead-tor | monerod:pithead-monero | p2pool:pithead-p2pool | xmrig-proxy:pithead-xmrig-proxy | dashboard:pithead-dashboard) ;;
        *)
            printf '%s:unexpected-image\n' "$service"
            continue
            ;;
        esac
        if [ "$registry" = "$repo" ] || ! [[ "$registry" =~ ^[A-Za-z0-9._:/-]+$ ]]; then
            printf '%s:no-registry\n' "$service"
        elif [ -z "$found" ]; then
            found="$registry"
        elif [ "$found" != "$registry" ]; then
            printf '%s:mixed-registry\n' "$service"
        fi
    done <<<"$1"
}
services_missing_from() { # <service/ref lines> <candidate service/ref lines> -> missing service names
    local service _ref
    while read -r service _ref; do
        [ -n "$service" ] || continue
        awk -v s="$service" '$1==s {f=1} END {exit !f}' <<<"$2" || printf '%s\n' "$service"
    done <<<"$1"
}
upgrade_capture_gaps() { # <mounts> <mounts-rc> <all-refs> <first-refs> <registry> <candidate-refs> <candidate-all-refs>
    local gaps=()
    [ -n "$1" ] || gaps+=("stateful-mounts(exit=$2)")
    [ -n "$3" ] || gaps+=("running-refs")
    [ -n "$4" ] || gaps+=("first-party-refs")
    [ -n "$5" ] || [ -z "$4" ] || gaps+=("baseline-registry($(first_party_ref_shapes "$4" | paste -sd, -))")
    [ -n "$6" ] || [ -z "$4" ] || gaps+=("candidate-first-party(missing:$(services_missing_from "$4" "$UPGRADE_CANDIDATE_ALL_REFS" | paste -sd, -))")
    [ -n "$7" ] || [ -z "$3" ] || gaps+=("candidate-all(missing:$(services_missing_from "$3" "$UPGRADE_CANDIDATE_ALL_REFS" | paste -sd, -))")
    printf '%s\n' "${gaps[*]:-}"
}

canonical_refs() { # <service/ref lines>
    local service ref name digest
    while read -r service ref; do
        [ -n "$service" ] || continue
        name="${ref%@*}" digest=""
        [ "$name" = "$ref" ] || digest="@${ref##*@}"
        case "${name##*/}" in *:*) name="${name%:*}" ;; esac
        name="${name#docker.io/}" && name="${name#library/}"
        printf '%s %s%s\n' "$service" "$name" "$digest"
    done <<<"$1" | sort
}

data_dirs_inside_install() { # <install dir> -> the variable names that resolve inside it
    rx "for v in MONERO_DATA_DIR TARI_DATA_DIR P2POOL_DATA_DIR TOR_DATA_DIR DASHBOARD_DATA_DIR; do d=\$(grep -m1 \"^\$v=\" .env | cut -d= -f2-); [ -n \"\$d\" ] || continue; d=\$(cd \"\$d\" 2>/dev/null && pwd -P || printf %s \"\$d\"); case \"\$d\" in $(quote_arg "$1") | $(quote_arg "$1")/*) printf '%s\n' \"\$v\" ;; esac; done"
}

telemetry_rows_lost() { # <before-lines> <after-lines>
    comm -23 <(printf '%s\n' "$1" | carried_rows | sort) <(printf '%s\n' "$2" | carried_rows | sort) |
        awk 'NF { n[$1]++ } END { for (k in n) printf "%s:%d\n", k, n[k] }' | sort | paste -sd, -
}

# Whether the stack directory's CLI defines a function, asked in a contained bash so a CLI that
# turns on errexit when sourced (v1.20.0) cannot abort the caller.
stack_cli_has() { # <function>
    rx "bash -c 'source ./pithead >/dev/null 2>&1 </dev/null; declare -F $1 >/dev/null' 2>/dev/null"
}

start_step() { # <command...>
    local out rc=0
    out="$(mktemp)" || return 1
    "$@" >"$out" 2>&1 || rc=$?
    # Only the message's fixed text: v1.20.0's errors interpolate paths and hosts after a quote or
    # a slash ('/home/<user>', "host"), which redact does not mask, so cut there before redacting.
    [ "$rc" = 0 ] || BASELINE_START_ERROR="$(sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -E '\[ERROR\]|ERROR:' | tail -n1 | sed -E "s#['\"/].*##; s/[[:space:]]+$//" | redact | cut -c1-240)"
    rm -f "$out"
    return "$rc"
}

start_restored_baseline() {
    # shellcheck disable=SC2034 # both read by live-upgrade-support.sh:restore_upgrade_baseline
    BASELINE_START_STEP=reset-units BASELINE_START_ERROR=""
    reset_control_units_for_render "$UPGRADE_CANDIDATE_DIR" || return 1
    BASELINE_START_STEP=render
    if stack_cli_has render_derived; then
        start_step pithead render || return 1
    fi
    BASELINE_START_STEP=up
    start_step baseline_up || return 1
    BASELINE_START_STEP=status
    wait_status_ok 300 || return 1
    BASELINE_START_STEP=worker-set
    wait_for 240 5 "the exact baseline worker set" _pred_worker_set "$UPGRADE_BEFORE_WORKERS" || return 1
    BASELINE_START_STEP=mining
    wait_miner_running || return 1
    wait_stratum_hashes || return 1
    # shellcheck disable=SC2034 # read by live-upgrade-support.sh:restore_upgrade_baseline
    BASELINE_START_STEP=""
}

# Capture both volatile worker readings from one fresh response on every rollback poll.
# These variables are local to restore_upgrade_baseline (Bash dynamic scope).
_pred_upgrade_workers_capture() {
    state="$(api_state)"
    restored_workers="$(jq -r '.workers[]?.name' <<<"$state" 2>/dev/null | sort -u)"
    [ "$restored_workers" = "$UPGRADE_BEFORE_WORKERS" ] &&
        [ "$(jq_get "$state" '.proxy_workers')" -ge "$EXPECTED_WORKERS" ] 2>/dev/null
}

_worker_name_digests() {
    local name
    head -n 16 | while IFS= read -r name; do [ -z "$name" ] || printf '%s\n' "$(printf %s "$name" | sha256sum | cut -c1-8)"; done | paste -sd, -
}

upgrade_worker_set_diff() {
    local expected=$1 observed=$2 proxy=${3:-}
    printf 'expected=%s observed=%s proxy_workers=%s missing=[%s] extra=[%s]' \
        "$(grep -c . <<<"$expected" || true)" "$(grep -c . <<<"$observed" || true)" "$proxy" \
        "$(comm -23 <(printf '%s\n' "$expected") <(printf '%s\n' "$observed") | _worker_name_digests)" \
        "$(comm -13 <(printf '%s\n' "$expected") <(printf '%s\n' "$observed") | _worker_name_digests)"
}

upgrade_miner_observation_start() {
    rx 'printf "%s %s\n" "$(date +%s)" "$(systemctl show xmrig.service -p MainPID --value 2>/dev/null)"' 2>/dev/null || true
}

upgrade_miner_observation_finish() { # <target epoch and pre-restore MainPID>
    local epoch before after changed=unavailable recovery=unavailable journal
    read -r epoch before <<<"$1"
    after="$(rx 'systemctl show xmrig.service -p MainPID --value' 2>/dev/null)" || after=""
    if [[ "$before" =~ ^[1-9][0-9]*$ && "$after" =~ ^[1-9][0-9]*$ ]]; then
        changed=no
        [ "$before" = "$after" ] || changed=yes
    fi
    if [[ "$epoch" =~ ^[0-9]+$ ]] &&
        journal="$(rx "journalctl -u pithead-miner-recovery.service --since=@$epoch --no-pager -o cat -n 50" 2>/dev/null)"; then
        recovery=no
        [[ "$journal" != *'pithead-miner-recovery: active local miner disconnected for 300 seconds; restarting xmrig'* ]] || recovery=yes
    fi
    it_log "rollback miner observation: MainPID changed=$changed; recovery-agent journal line=$recovery"
}
