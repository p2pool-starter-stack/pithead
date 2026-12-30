# shellcheck shell=bash
# The cross-version image-upgrade gate. The XvB routing gate lives with its own helpers in
# live-xvb-support.sh; both are sourced by run.sh through this file.
# shellcheck source=tests/integration/lib/live-upgrade-support.sh
source "$HERE/lib/live-upgrade-support.sh"
# shellcheck source=tests/integration/lib/live-tari-identity.sh
source "$HERE/lib/live-tari-identity.sh"
# shellcheck source=tests/integration/lib/live-state-support.sh
source "$HERE/lib/live-state-support.sh"
# shellcheck source=tests/integration/lib/live-xvb-support.sh
source "$HERE/lib/live-xvb-support.sh"
_pred_worker_set_capture() { # expected set, output variable in the caller
    local observed
    observed="$(worker_names)"
    [ "$observed" = "$1" ] || return 1
    printf -v "$2" '%s' "$observed"
}
run_image_upgrade_chain_probe() {
    [ -z "${IMAGE_UPGRADE_CHAIN_PROBE:-}" ] || bash -c "$IMAGE_UPGRADE_CHAIN_PROBE" >/dev/null 2>&1 ||
        it_fail "the local-chain probe read the chain directory while the candidate ran" "the probe command failed"
}

upgrade_miner_stall_diagnostic() {
    local pid sockets journal
    pid="$(rx 'systemctl show xmrig.service -p MainPID --value' 2>/dev/null)" || pid=unavailable
    sockets="$(rx "ss -Hnt state established | awk '\$3 ~ /:3333\$/ || \$4 ~ /:3333\$/ {n++; if (\$1 + 0 > m) m = \$1 + 0} END {print n + 0, m + 0}'" 2>/dev/null)" || sockets=unavailable
    journal="$(rx 'journalctl -u xmrig.service -n 4 --no-pager -o cat' 2>/dev/null | cut -c1-120 | redact | tr '\n' '|')" || journal=unavailable
    it_log "miner stall diagnostic: xmrig MainPID=${pid:-unavailable}; connections on :3333 and largest Recv-Q=${sockets:-unavailable}; xmrig journal tail=${journal:-unavailable}"
}

upgrade_workers_not_returned() {
    it_fail "workers returned after image upgrade" "the exact pre-upgrade worker set did not return"
    upgrade_miner_stall_diagnostic
}

run_image_upgrade() {
    # shellcheck disable=SC2034 # read by lib.sh's reporters to label assertions and artifacts
    IT_CURRENT_SCENARIO="image-upgrade"
    echo ""
    it_log "── cross-version image upgrade phase ────────────────"

    local before_state before_rev before_images before_revisions before_secrets before_workers before_telemetry candidate_refs fails_before="$IT_FAIL"
    local after_workers=""
    local before_monero before_monero_tip before_tari before_monero_dir before_tari_dir before_monero_id before_tari_id before_mounts before_all_refs before_first_refs candidate_all_refs before_mounts_rc capture_gaps inside_dirs
    # #2057: safety_backup() (run before this) stops and restarts the whole stack around the
    # archive, which resets p2pool's stratum session and the proxy's worker count exactly like an
    # apply does (_pred_stratum_hashes's own comment: "resets to 0 on a p2pool restart, then climbs
    # once the proxy's upstream reconnects"). A one-shot api_state() right after that restart reads
    # the reset, not the mining that was genuinely active before the backup — wait for it to
    # resettle with the same predicates every other caller already polls for, instead of a cold read.
    wait_monero_synced || true
    wait_tari_synced || true
    wait_miner_running || true
    wait_stratum_hashes || true
    before_state="$(api_state)"
    before_rev="$(dashboard_image_revision)"
    before_images="$(compose_image_ids)"
    before_revisions="$(first_party_revisions)"
    if ! before_secrets="$(upgrade_secret_fingerprints)"; then
        it_fail "upgrade secret/onion fingerprints readable" \
            "a required .env category or Tor onion-key file set is absent/unreadable; upgrade not attempted"
        return 0
    fi
    before_workers="$(worker_names)"
    before_telemetry="$UPGRADE_BEFORE_TELEMETRY"
    if [ -z "$before_telemetry" ]; then
        it_fail "archived pre-upgrade durable dashboard state is readable" "required tables are absent from the safety archive; upgrade not attempted"
        return 0
    fi
    before_monero_tip="$(monero_chain_tip)"
    before_monero="${before_monero_tip%% *}"
    before_monero_id="${before_monero_tip#* }"
    before_tari="$(jq_get "$before_state" '.sync.tari.current')"
    before_monero_dir="$(env_on_box MONERO_DATA_DIR)"
    before_tari_dir="$(env_on_box TARI_DATA_DIR)"
    before_mounts_rc=0
    before_mounts="$(stateful_mounts)" || before_mounts_rc=$?
    [ "$before_mounts_rc" = 0 ] || before_mounts=""
    before_all_refs="$(all_running_refs)" || before_all_refs=""
    before_first_refs="$(first_party_running_refs)" || before_first_refs=""
    UPGRADE_BASELINE_REGISTRY="$(first_party_registry "$before_first_refs")" || UPGRADE_BASELINE_REGISTRY=""

    if [ "$(jq_get "$before_state" '.sync.monero.state')" != "done" ] ||
        [ "$(jq_get "$before_state" '.sync.tari.state')" != "done" ] ||
        ! chain_tip_valid "$before_monero_tip" || ! height_continues 1 "$before_tari" ||
        [ "$(jq_get "$before_state" '.proxy_workers')" -lt "$EXPECTED_WORKERS" ] 2>/dev/null ||
        [ "$(jq_get "$before_state" '.stratum.total_hashes')" -le 0 ] 2>/dev/null; then
        it_fail "upgrade starts from synced chains and active mining" \
            "run --check first; need both sync states done, positive heights/hashes, and >=$EXPECTED_WORKERS workers"
        return 0
    fi
    it_pass "upgrade starts from synced chains and active mining"

    tari_block_identity_checked "$before_tari" || true
    before_tari_id="$TARI_IDENTITY"
    if [ -z "$before_monero_id" ] || [ -z "$before_tari_id" ]; then
        it_fail "pre-upgrade chain identities are readable" "$(chain_identity_failure_detail "$before_monero_id" "$before_tari_id" "$before_tari")"
        return 0
    fi
    it_pass "pre-upgrade Monero and Tari block identities captured"

    if ! revision_matches_sha "$before_rev" "$IMAGE_UPGRADE_FROM_SHA"; then
        it_fail "running image revision matches the declared old Pithead commit" \
            "image reports [$before_rev], expected exactly $IMAGE_UPGRADE_FROM_SHA; upgrade not attempted"
        return 0
    fi
    it_pass "running image revision matches the declared old Pithead commit ($before_rev)"
    if revisions_match_sha "$before_revisions" "$IMAGE_UPGRADE_FROM_SHA"; then
        it_pass "every running first-party image matches the declared old Pithead commit"
    else
        it_fail "every running first-party image matches the declared old Pithead commit" \
            "required services are absent or at least one OCI revision does not match; upgrade not attempted"
        return 0
    fi
    if ! prepare_candidate_bundle; then
        [ -z "$UPGRADE_STAGE_DIR" ] || rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR=""
        it_fail "candidate bundle and images verify against their external trust roots" \
            "stopped at ${UPGRADE_TRUST_STEP:-unattributed}; upgrade not attempted"
        return 0
    fi
    candidate_refs="$(candidate_refs_for_running_set "$(candidate_first_party_services)")" || candidate_refs=""
    candidate_all_refs="$(candidate_refs_for_running_set "$before_all_refs")" || candidate_all_refs=""
    if [ -z "$before_mounts" ] || [ -z "$before_all_refs" ] || [ -z "$before_first_refs" ] ||
        [ -z "$UPGRADE_BASELINE_REGISTRY" ] || [ -z "$candidate_refs" ] || [ -z "$candidate_all_refs" ]; then
        capture_gaps="$(upgrade_capture_gaps "$before_mounts" "$before_mounts_rc" "$before_all_refs" "$before_first_refs" \
            "$UPGRADE_BASELINE_REGISTRY" "$candidate_refs" "$candidate_all_refs")"
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR=""
        it_fail "pre-upgrade mounts and full running image set captured" "incomplete: $capture_gaps; upgrade not attempted"
        return 0
    fi
    it_pass "candidate bundle, every compose digest, first-party signatures, and exact revisions verify externally"

    {
        printf 'from_pithead_sha: %s\n' "$IMAGE_UPGRADE_FROM_SHA"
        printf 'from_dashboard_revision: %s\n' "$before_rev"
        printf 'candidate_version: %s\n' "$(tr -d '\n' <"$UPGRADE_STAGE_DIR/pithead/VERSION")"
        printf 'candidate_commit: %s\n' "$(tr -d '\n' <"$UPGRADE_STAGE_DIR/pithead/PITHEAD_COMMIT")"
        printf 'candidate_bundle_sha256: %s\n' "$(sha256_file "$UPGRADE_BUNDLE_SNAPSHOT")"
        printf 'candidate_signature_sha256: %s\n' "$(sha256_file "$UPGRADE_SIGNATURE_SNAPSHOT")"
        printf 'bundle_trusted_key_sha256: %s\n' "$(sha256_file "$UPGRADE_TRUSTED_KEY")"
        printf 'image_trusted_key_sha256: %s\n' "$(sha256_file "$UPGRADE_IMAGE_TRUSTED_KEY")"
        printf 'monero_anchor: %s %s\n' "$before_monero" "$before_monero_id"
        printf 'tari_anchor: %s\n' "$before_tari_id"
        printf '%s\n' "$before_revisions"
        printf '%s\n' "$UPGRADE_CANDIDATE_ALL_REFS"
        printf '%s\n' "$before_images"
    } >"$OUT_DIR/image-upgrade-provenance.txt"

    if ! UPGRADE_BEFORE_REFS="$(all_running_refs)"; then
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR=""
        it_fail "pre-upgrade running image refs captured for rollback" "required running image refs are unreadable; upgrade not attempted"
        return 0
    fi
    printf 'baseline_running_refs:\n%s\n' "$UPGRADE_BEFORE_REFS" >>"$OUT_DIR/image-upgrade-provenance.txt"
    UPGRADE_BEFORE_REVISIONS="$before_revisions"
    UPGRADE_BEFORE_DERIVED="$(derived_state_fingerprint)" || UPGRADE_BEFORE_DERIVED=""
    UPGRADE_BEFORE_SECRETS="$before_secrets"
    UPGRADE_BEFORE_TELEMETRY="$before_telemetry"
    UPGRADE_BEFORE_MOUNTS="$before_mounts"
    UPGRADE_BEFORE_WORKERS="$before_workers"
    UPGRADE_BEFORE_MONERO="$before_monero" UPGRADE_BEFORE_TARI="$before_tari"
    UPGRADE_BEFORE_MONERO_ID="$before_monero_id" UPGRADE_BEFORE_TARI_ID="$before_tari_id"
    if [ -z "$UPGRADE_BEFORE_DERIVED" ]; then
        [ -z "$UPGRADE_STAGE_DIR" ] || rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR="" UPGRADE_ROLLBACK_DIR=""
        it_fail "pre-upgrade derived host state captured for rollback" "could not fingerprint generated state; upgrade not attempted"
        return 0
    fi
    if ! prepare_baseline_install; then
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR="" UPGRADE_ROLLBACK_DIR=""
        it_fail "versioned baseline layout validated for exact rollback" "the live target must be a current -> pithead-v* layout"
        return 0
    fi
    inside_dirs="$(data_dirs_inside_install "$UPGRADE_BASELINE_DIR" | tr '\n' ' ')"
    if [ -n "$inside_dirs" ]; then
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR="" UPGRADE_ROLLBACK_DIR=""
        it_fail "baseline data lives outside its version dir" "${inside_dirs% } resolve inside it, where a fresh-dir upgrade strands them; upgrade not attempted"
        return 0
    fi
    if ! pithead down >/dev/null 2>&1; then
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR="" UPGRADE_ROLLBACK_DIR=""
        it_fail "quiesced writable state captured in private CoW snapshots" "pithead down did not stop the stack cleanly; upgrade not attempted"
        return 0
    fi
    if ! capture_state_snapshots "$before_mounts"; then
        rm -rf "$UPGRADE_STAGE_DIR"
        UPGRADE_STAGE_DIR="" UPGRADE_ROLLBACK_DIR=""
        it_fail "quiesced writable state captured in private CoW snapshots" "${UPGRADE_SNAPSHOT_REASON:-unattributed}; upgrade not attempted"
        return 0
    fi
    arm_upgrade_abort_restore
    if ! prepare_candidate_install; then
        it_fail "candidate staged in a fresh immutable version directory" "the live target must be a current -> pithead-v* layout with a free candidate version path"
        restore_upgrade_baseline || true
        return 0
    fi
    it_pass "verified candidate staged in a fresh version directory with exact rollback armed"

    it_step "running the candidate's supported pithead upgrade path…"
    if ! PITHEAD_APPLIANCE=0 PITHEAD_REGISTRY="$UPGRADE_CANDIDATE_REGISTRY" strict_pithead upgrade 2>&1 | redact >"$OUT_DIR/image-upgrade.log"; then
        it_fail "pithead upgrade succeeded" "see $OUT_DIR/image-upgrade.log"
        capture_artifacts "image-upgrade" "$OUT_DIR"
        return 0
    fi
    export PITHEAD_REGISTRY="$UPGRADE_CANDIDATE_REGISTRY"
    wait_status_ok 300 || it_fail "stack recovered after image upgrade" "pithead status did not become healthy"
    wait_monero_synced 300 || it_fail "Monero resynchronized after image upgrade" "sync did not reach done"
    # 1500s, not 300s: this is the same `pithead upgrade` recreate #2455 measured a tari Tor
    # reconnect at >18min for, and unlike run-matrix.sh/run-rigforge.sh's tari waits, this one
    # feeds straight into a hard it_fail with no assert_tari_synced_required lag tolerance.
    wait_tari_synced 1500 || it_fail "Tari resynchronized after image upgrade" "sync did not reach done"
    if [ "$SKIP_MINING_ASSERTS" = "1" ]; then
        after_workers="$(worker_names)"
    else
        wait_for "${BOUND_RECONNECT:-480}" 5 "the exact pre-upgrade worker set" _pred_worker_set_capture "$before_workers" after_workers ||
            upgrade_workers_not_returned
    fi
    [ "$SKIP_MINING_ASSERTS" = "1" ] || wait_stratum_hashes 360 || it_fail "hashes resumed after image upgrade" "no worker online with stratum hashes in one dashboard reading"

    local after_state after_monero after_monero_id after_monero_tip after_rev after_images after_revisions after_refs after_all_refs after_secrets after_telemetry missing_workers name safe_name
    after_state="$(api_state)"
    after_rev="$(dashboard_image_revision)"
    after_images="$(compose_image_ids)"
    after_revisions="$(first_party_revisions)"
    after_refs="$(first_party_running_refs)"
    after_all_refs="$(all_running_refs)"
    after_monero_tip="$(monero_chain_tip)"
    after_monero="${after_monero_tip%% *}"
    after_monero_id="${after_monero_tip#* }"
    if ! after_secrets="$(upgrade_secret_fingerprints)"; then
        it_fail "upgrade secret/onion fingerprints readable after upgrade" \
            "a required .env category or Tor onion-key file set is absent/unreadable"
        after_secrets="UNREADABLE"
    fi
    if ! after_telemetry="$(dashboard_durable_rows "$UPGRADE_TELEMETRY_EPOCH")"; then
        it_fail "post-upgrade durable dashboard state is readable" "required tables are absent or unreadable"
        after_telemetry="UNREADABLE"
    fi
    {
        printf 'to_pithead_sha: %s\n' "$IMAGE_UPGRADE_TO_SHA"
        printf 'to_dashboard_revision: %s\n' "$after_rev"
        printf 'monero_after: %s %s\n' "$after_monero" "$after_monero_id"
        printf 'tari_after: %s\n' "$(tari_block_identity "$(jq_get "$after_state" '.sync.tari.current')")"
        printf '%s\n' "$after_revisions"
        printf '%s\n' "$after_all_refs"
        printf '%s\n' "$after_refs"
        printf '%s\n' "$after_images"
    } >>"$OUT_DIR/image-upgrade-provenance.txt"

    if revision_matches_sha "$after_rev" "$IMAGE_UPGRADE_TO_SHA"; then
        it_pass "upgraded image revision matches the declared new Pithead commit ($after_rev)"
    else
        it_fail "upgraded image revision matches the declared new Pithead commit" \
            "image reports [$after_rev], expected exactly $IMAGE_UPGRADE_TO_SHA"
    fi
    assert_eq "running first-party containers use the signed digest-pinned candidate refs" \
        "$(canonical_refs "$after_refs")" "$(canonical_refs "$candidate_refs")"
    assert_eq "every running container uses its signed-bundle digest" \
        "$(canonical_refs "$after_all_refs")" "$(canonical_refs "$candidate_all_refs")"
    if [ "$(printf '%s\n' "$after_revisions" | cut -d' ' -f1 | sort -u)" = "$(revised_service_set "$before_revisions")" ] &&
        revisions_match_sha "$after_revisions" "$IMAGE_UPGRADE_TO_SHA"; then
        it_pass "every running first-party image matches the declared new Pithead commit"
    else
        it_fail "every running first-party image matches the declared new Pithead commit" \
            "the first-party service set changed or at least one OCI revision is absent/wrong"
    fi
    assert_ne "the running first-party image set changed" "$after_images" "$before_images"
    assert_eq "Monero data path reused across image versions" "$(env_on_box MONERO_DATA_DIR)" "$before_monero_dir"
    assert_eq "Tari data path reused across image versions" "$(env_on_box TARI_DATA_DIR)" "$before_tari_dir"
    assert_eq "persistent mounts stayed stable or moved to the candidate's copied internal state" \
        "$(normalized_stateful_mounts "$UPGRADE_CANDIDATE_DIR" "$(stateful_mounts)")" \
        "$(normalized_stateful_mounts "$UPGRADE_BASELINE_DIR" "$before_mounts")"
    run_image_upgrade_chain_probe
    assert_eq "captured Monero chain prefix survived the upgrade" "$(monero_block_identity "$((before_monero - 1))")" "$before_monero_id"
    assert_eq "Tari chain identity survived the upgrade" "$(tari_block_identity "$before_tari")" "$before_tari_id"
    if chain_tip_valid "$after_monero_tip" && height_continues "$before_monero" "$after_monero"; then
        it_pass "Monero retained the captured canonical prefix and did not regress"
    else
        it_fail "Monero retained the captured canonical prefix and did not regress" \
            "before [$before_monero], after [$after_monero]"
    fi
    if height_continues "$before_tari" "$(jq_get "$after_state" '.sync.tari.current')"; then
        it_pass "Tari retained the captured canonical prefix and did not regress"
    else
        it_fail "Tari retained the captured canonical prefix and did not regress" \
            "before [$before_tari], after [$(jq_get "$after_state" '.sync.tari.current')]"
    fi
    if [ "$(jq_get "$after_state" '.sync.monero.state')" = "done" ] && [ "$(jq_get "$after_state" '.sync.tari.state')" = "done" ]; then
        it_pass "both chains report synced after the image upgrade"
    else
        it_fail "both chains report synced after the image upgrade" "Monero or Tari sync state is not done"
    fi
    if [ "$after_secrets" = "$before_secrets" ]; then
        it_pass "wallet/proxy/dashboard/RPC/onion fingerprints survived the upgrade"
        printf '%s\n' 'wallet/proxy/dashboard/RPC/onion categories: unchanged' >"$OUT_DIR/image-upgrade-secret-continuity.txt"
    else
        it_fail "wallet/proxy/dashboard/RPC/onion fingerprints survived the upgrade" "one or more categories changed; digest values are intentionally not recorded"
        printf '%s\n' 'wallet/proxy/dashboard/RPC/onion categories: mismatch' >"$OUT_DIR/image-upgrade-secret-continuity.txt"
    fi
    missing_workers=""
    while IFS= read -r name; do
        [ -z "$name" ] && continue
        if ! grep -Fqx -- "$name" <<<"$after_workers"; then
            safe_name="$(printf '%s' "$name" | LC_ALL=C tr -d '[:cntrl:]' | cut -c1-80)"
            missing_workers="${missing_workers}${missing_workers:+,}${safe_name:-<non-printing-name>}"
        fi
    done <<<"$before_workers"
    assert_eq "pre-upgrade workers returned to the dashboard" "$missing_workers" ""
    [ "$SKIP_MINING_ASSERTS" = "1" ] || assert_num_ge "expected proxy workers resumed after upgrade" "$(jq_get "$after_state" '.proxy_workers')" "$EXPECTED_WORKERS"
    [ "$SKIP_MINING_ASSERTS" = "1" ] || assert_num_gt "stratum hashes resumed after upgrade" "$(jq_get "$after_state" '.stratum.total_hashes')" 0
    if telemetry_rows_continue "$before_telemetry" "$after_telemetry"; then
        it_pass "durable dashboard rows survived the image migration"
    else
        it_fail "durable dashboard rows survived the image migration" \
            "lost:$(telemetry_rows_lost "$before_telemetry" "$after_telemetry")$([ "$after_telemetry" != UNREADABLE ] || printf ' (after-upgrade rows unreadable)')"
    fi
    assert_upgrade_config_version
    assert_telemetry_tables_present
    [ "$IT_FAIL" -le "$fails_before" ] || capture_artifacts "image-upgrade" "$OUT_DIR"
}

assert_upgrade_config_version() {
    local config_stamp code_version recent_changes
    config_stamp=$(rx "cd '$UPGRADE_CANDIDATE_DIR' && jq -r '.config_version // empty' config.json")
    code_version=$(rx "cd '$UPGRADE_CANDIDATE_DIR' && cat VERSION")
    code_version=${code_version%%[-+]*}
    if [[ "$code_version" =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$ ]] && [ "$config_stamp" = "$code_version" ]; then
        it_pass "upgraded config stamp matches candidate VERSION core"
    else
        it_fail "upgraded config stamp matches candidate VERSION core" "release version unavailable or stamp mismatch"
    fi
    local payload
    payload=$(base64 <"$HERE/lib/config-version-audit.py" | tr -d '\n')
    recent_changes=$(rx "printf %s $(quote_arg "$payload") | base64 -d | docker exec -i dashboard python3 -" 2>/dev/null)
    if [ "$recent_changes" = clean ]; then
        it_pass "image upgrade records no config_version recent-change row"
    else
        it_fail "image upgrade records no config_version recent-change row" "recent changes unavailable or stamp key recorded"
    fi
}
