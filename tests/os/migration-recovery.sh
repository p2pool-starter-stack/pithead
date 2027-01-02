# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
# The runner selects a cached old image; only merged, pre-fix source may seed this proof.
migration_old_commit_valid() {
    local commit="$1" pr_commits ref refs ordered base_commit merge_base stamp rank seen=0
    MIGRATION_BASE_REF="" MIGRATION_BASE_COMMIT=""
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
    refs=$(git for-each-ref --format='%(refname)' 'refs/remotes/origin/develop*' 'refs/heads/develop*')
    ordered=$(while read -r ref; do
        [[ "$ref" =~ ^refs/(remotes/origin|heads)/develop(-v[0-9]+(\.[0-9]+)*)?$ ]] || continue
        base_commit=$(git rev-parse --verify "$ref^{commit}" 2>/dev/null) || continue
        merge_base=$(git merge-base HEAD "$base_commit" 2>/dev/null) || continue
        stamp=$(git show -s --format=%ct "$merge_base" 2>/dev/null) || continue
        case $ref in
        refs/remotes/*) rank=0 ;;
        *) rank=1 ;;
        esac
        printf '%s %s %s\n' "$stamp" "$rank" "$ref"
    done <<<"$refs" | sort -k1,1nr -k2,2n -k3,3)
    while read -r _ _ ref; do
        [ -n "$ref" ] || continue
        base_commit=$(git rev-parse --verify "$ref^{commit}" 2>/dev/null) || continue
        seen=1
        git merge-base --is-ancestor "$commit" "$base_commit" || continue
        pr_commits=$(git rev-list "$base_commit..HEAD") || return 1
        if printf '%s\n' "$pr_commits" | grep -Fxq "$commit"; then continue; fi
        MIGRATION_BASE_REF=$ref
        MIGRATION_BASE_COMMIT=$base_commit
        return 0
    done <<<"$ordered"
    [ "$seen" = 1 ] ||
        echo "migration baseline: no develop line (develop or a develop-vN release line) resolves to a commit" >&2
    return 1
}

migration_prepare_old() {
    [ -f "${PITHEAD_OLD_IMAGE:-}" ] || {
        bad "old_image=true did not provide a cached baseline"
        return 1
    }
    _vm_boot_disk "$PITHEAD_OLD_IMAGE" && _wait_ssh 900 || return 1
    local old_commit old_version
    old_commit=$(_ssh 'cat /opt/pithead/BUILD_COMMIT' | tr -d '\r\n') || return 1
    migration_old_commit_valid "$old_commit" || {
        bad "selected old BUILD_COMMIT is not merged pre-fix source outside this PR: $old_commit"
        return 1
    }
    old_version=$(_ssh 'cat /opt/pithead/VERSION' | tr -d '[:space:]') || return 1
    [ "$old_version" = "$(tr -d '[:space:]' <VERSION)" ] || {
        bad "the selected old image cannot exercise the equal-version upgrade"
        return 1
    }
    ok "selected old BUILD_COMMIT $old_commit is an ancestor of base $MIGRATION_BASE_REF $MIGRATION_BASE_COMMIT, outside candidate PR $(git rev-parse HEAD); shared VERSION $old_version"
    _wizard_provision_capture 0 local || return 1
    # The captured old-image login replaces the credentials of the disposable initial guest.
    # shellcheck disable=SC2034 # phase-scoped credentials are used by all later legs.
    pv_user="$DASH_USER" pv_pass="$DASH_PASS"
    provisioning_settled 900 && ! provisioning_setup_failed || return 1
    local live proposed result
    live=$(sensitive_live_config) || return 1
    proposed=$(printf %s "$live" | jq -c '.dashboard.host="fixture-next" | .local_miner.enabled=true | .xvb.enabled=false | .monero.mode="local" | .tari.mode="local"') || return 1
    sensitive_preview "$(dashboard_config_body "$proposed")" || return 1
    result=$(approval_commit "$APPROVAL_REQUEST_ID") && tari_commit_verdict "$result" || return 1
    _ssh "jq -e '.monero.mode == \"local\"' /data/pithead/config.json >/dev/null" || return 1
    ok "verified pre-fix baseline is provisioned with local chains and a miner"
}

migration_seed_old() {
    local payload image persisted=0 out="" rc=0 polls="${MIGRATION_SEED_POLLS:-30}"
    payload=$(base64 <"$SCRIPT_DIR/migration-release-snapshot.py" | tr -d '\n')
    image=$(_ssh "podman inspect dashboard --format '{{.Image}}'" | tr -d '\r\n') || {
        info "seed: could not read the old dashboard image ID"
        return 1
    }
    [[ "$image" =~ ^(sha256:)?[0-9a-f]{64}$ ]] || {
        info "seed: the old dashboard image ID is malformed: $image"
        return 1
    }
    ok "selected old dashboard image ID $image supplies its own persisted-state writer"
    for _ in $(seq "$polls"); do
        out=$(SSH_TIMEOUT=60 _ssh "exec 2>&1; podman exec dashboard python3 -c 'import json, sqlite3; from mining_dashboard.config.config import DB_FILE_PATH; db=sqlite3.connect(\"file:\"+DB_FILE_PATH+\"?mode=ro\", uri=True); row=db.execute(\"SELECT value FROM kv_store WHERE key = ?\", (\"snapshot_latest_data\",)).fetchone(); value=json.loads(row[0]) if row else None; raise SystemExit(0 if isinstance(value, dict) and value else 1)'") && rc=0 || rc=$?
        if [ "$rc" -eq 0 ]; then
            persisted=1
            break
        fi
        sleep 2
    done
    if [ "$persisted" != 1 ]; then
        info "seed: no persisted snapshot after $polls polls; last exit $rc, output: $(printf %s "$out" | tail -n 5 | tr "\n" "|" | os_redact_addr)"
        info "seed: dashboard state: $(_ssh "podman ps -a --filter name=dashboard --format '{{.Status}}'; podman logs --tail 5 dashboard 2>&1" 2>&1 | tr '\n' '|' | os_redact_addr)"
        return 1
    fi
    out=$(_ssh "exec 2>&1; ef=\$(mktemp) || exit 1; trap 'rm -f \"\$ef\"' EXIT; podman inspect dashboard --format '{{range .Config.Env}}{{println .}}{{end}}' >\"\$ef\" || { echo \"writer setup: reading the dashboard environment failed: exit \$?\"; exit 1; }; podman stop dashboard >/dev/null || { echo \"writer setup: podman stop dashboard failed: exit \$?\"; exit 1; }; printf %s '$payload' | base64 -d | podman run --rm -i --network none --volumes-from dashboard --user 1000:1000 --env-file \"\$ef\" --entrypoint python3 '$image' -; r=\$?; [ \$r -eq 0 ] || echo \"old writer container exit \$r\"; exit \$r") && rc=0 || rc=$?
    if [ "$rc" -ne 0 ]; then
        info "seed: the old writer failed, ssh exit $rc, output: $(printf %s "$out" | tail -n 5 | tr '\n' '|' | os_redact_addr)"
        return 1
    fi
    ok "the inspected old writer seeded its existing release snapshot without changing database ownership or mode"
}

migration_services_healthy() {
    _ssh "podman inspect p2pool xmrig-proxy | jq -e 'length == 2 and all(.[]; .State.Running == true and .State.Health.Status == \"healthy\")' >/dev/null && systemctl is-active --quiet xmrig"
}

migration_wait_for_mining() { # <guest timestamp>; fresh readings must show advancing hashes
    local since="$1" deadline=$(($(date +%s) + 1800)) payload sample hashes previous=0
    payload=$(base64 <"$SCRIPT_DIR/migration-readiness.py" | tr -d '\n')
    while [ "$(date +%s)" -lt "$deadline" ]; do
        sample=$(SSH_TIMEOUT=20 _ssh "printf %s '$payload' | base64 -d | podman exec -i dashboard python3 - '$since'" 2>/dev/null) || sample=""
        read -r _ _ hashes <<<"$sample"
        if [[ "$sample" =~ ^ready\ [0-9]+\ [0-9]+$ ]] && migration_services_healthy; then
            [ "$previous" -gt 0 ] && [ "$hashes" -gt "$previous" ] && return 0
            previous=$hashes
        else
            previous=0
        fi
        sleep 5
    done
    return 1
}

migration_mining_deadline_evidence() {
    printf '     --- post-commit mining deadline: guest state at the deadline (#4357) ---\n'
    SSH_TIMEOUT=60 _ssh "podman inspect p2pool xmrig-proxy --format '{{.Name}} {{.State.Status}} {{.State.Health.Status}}' 2>/dev/null || true
systemctl is-active xmrig 2>/dev/null || true
jq -c '{monero: .monero.mode, tari: .tari.mode}' /data/pithead/config.json 2>/dev/null || true
if test -e /data/pithead/data/control/.os1966-original-config.json; then echo restore-snapshot-present; else echo restore-snapshot-absent; fi" 2>/dev/null |
        tr -d '\r\033' | os_redact_addr | sed 's/^/     · /'
    local payload sample
    payload=$(base64 <"$SCRIPT_DIR/migration-readiness.py" | tr -d '\n')
    sample=$(SSH_TIMEOUT=20 _ssh "printf %s '$payload' | base64 -d | podman exec -i dashboard python3 - '$1'" 2>/dev/null) || :
    printf '     · readiness sample at deadline: %s\n' "${sample:-unavailable}"
}

migration_remote_recovery() {
    local live proposed result port
    local mh="${PITHEAD_OS_MONERO_NODE_HOST:-}" rpc="${PITHEAD_OS_MONERO_RPC_PORT:-}" zmq="${PITHEAD_OS_MONERO_ZMQ_PORT:-}"
    local th="${PITHEAD_OS_TARI_NODE_HOST:-}" grpc="${PITHEAD_OS_TARI_GRPC_PORT:-}"
    [ -n "$mh" ] && [ -n "$th" ] || return 1
    for port in "$rpc" "$zmq" "$grpc"; do
        [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || return 1
    done
    mh=$(remote_node_v4 "$mh") || return 1
    approval_capture_restore_snapshot && reserved_node_clearnet_fixture || return 1
    live=$(sensitive_live_config) || return 1
    proposed=$(remote_node_proposal "$live" "$mh" "$rpc" "$zmq" "${PITHEAD_OS_MONERO_NODE_USERNAME:-}" "${PITHEAD_OS_MONERO_NODE_PASSWORD:-}" "$th" "$grpc") || return 1
    sensitive_preview "$(dashboard_config_body "$proposed")" || return 1
    result=$(approval_commit "$APPROVAL_REQUEST_ID") && tari_commit_verdict "$result"
}

MIGRATION_RELEASE_WAIT_ROUNDS=${MIGRATION_RELEASE_WAIT_ROUNDS:-240}
MIGRATION_RELEASE_TERMINAL='slot left uncommitted|never became healthy|this is failure|NOT a bad slot|migration marker could not be assigned'
migration_release_early=0
migration_release_line=""
migration_release_rounds=0

# shellcheck disable=SC2034 # migration_release_rounds and migration_release_early are read by the phase leg
migration_release_wait() {
    migration_release_early=0
    migration_release_line=""
    migration_release_rounds=0
    local _
    for _ in $(seq "$MIGRATION_RELEASE_WAIT_ROUNDS"); do
        migration_release_rounds=$_
        if SSH_TIMEOUT=20 _ssh "journalctl -u pithead-boot -b 2>/dev/null | grep -q 'chain services released'"; then
            return 0
        fi
        migration_release_line=$(SSH_TIMEOUT=20 _ssh "journalctl -u pithead-boot -b -o cat 2>/dev/null | grep -m1 -E '$MIGRATION_RELEASE_TERMINAL' || journalctl -u pithead-boot -b -1 -o cat 2>/dev/null | grep -m1 -E '$MIGRATION_RELEASE_TERMINAL'" | tr -d '[:cntrl:]')
        if [ -n "$migration_release_line" ]; then
            return 1
        fi
        if SSH_TIMEOUT=20 _ssh "podman ps --format '{{.Names}}' 2>/dev/null | grep -qx monerod" &&
            ! SSH_TIMEOUT=20 _ssh "journalctl -u pithead-boot -b 2>/dev/null | grep -q 'chain services released'"; then
            migration_release_early=1
        fi
        sleep 5
    done
    return 1
}

migration_release_deadline_evidence() {
    printf '     --- migration release deadline: guest state at the deadline (#3957) ---\n'
    SSH_TIMEOUT=60 _ssh "echo '-- boot journal, current boot (last 25) --'
          journalctl -u pithead-boot -b -o cat 2>/dev/null | grep -viE 'password|token|secret' | tail -25
          echo '-- boot journal, previous boot — the candidate after an automatic fallback (last 25) --'
          journalctl -u pithead-boot -b -1 -o cat 2>/dev/null | grep -viE 'password|token|secret' | tail -25
          echo '-- gate progress --'
          journalctl -u pithead-boot -b -o cat 2>/dev/null | grep -E 'still starting|holding chain services|migration marker claimed' | tail -3
          echo '-- last doctor verdict --'
          jq -c '[.checks[]? | select(.status == \"fail\" or .status == \"warn\")] | .[0:4]' /run/pithead-boot-doctor.json 2>/dev/null
          echo '-- status record (blocking rows) --'
          grep -E '✗|⚠' /run/pithead-boot-status.log 2>/dev/null | head -8
          echo '-- slots --'
          sed -n 's/.*rauc.slot=\([AB]\).*/booted slot=\1/p' /proc/cmdline
          rauc status --detailed --output-format=shell 2>/dev/null | grep -E '^RAUC_(BOOT_PRIMARY|SLOT)' | head -20
          grub-editenv /boot/efi/grub/grubenv list 2>/dev/null | grep -E '_OK=|_TRY_COUNT' | head -8
          echo '-- migration and update state --'
          echo marker=\$(cat /data/pithead/.os-migration-pending 2>/dev/null)
          echo boot-failures=\$(cat /data/pithead/.boot-gate-failures 2>/dev/null)
          cat /data/pithead/data/os-update/in-flight.json 2>/dev/null
          echo '-- failed units --'
          systemctl --failed --no-legend 2>/dev/null | head -10
          echo '-- containers --'
          podman ps -a --format '{{.Names}} {{.Status}}' 2>/dev/null | head -15" 2>/dev/null |
        tr -d '\r\033' | os_redact_addr | sed 's/^/     · /'
}
