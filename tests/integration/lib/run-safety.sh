# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
validate_backup_only_args() {
    [ "$BACKUP_ONLY" = 1 ] || return 0
    local option
    for option in ${!RUN_@} CHECK_ONLY READINESS KEEP_STATE ONLY_SCENARIO RIG_NAME RIG_HOST; do
        if [ "${!option}" != 0 ] && [ -n "${!option}" ]; then
            it_err "--backup-only cannot be combined with scenarios, other phases, a rig, --check, --readiness or --keep."
            exit 2
        fi
    done
}

safety_backup() {
    if [ "$SAFETY_BACKUP" != "1" ]; then
        [ "$RUN_ROTATE_ONION" != "1" ] || arm_safety_abort_restore
        return 0
    fi
    [ "$RUN_IMAGE_UPGRADE" != "1" ] || UPGRADE_TELEMETRY_EPOCH="$(rx 'date +%s')"
    it_log "Taking a safety backup before destructive scenarios (pithead backup -y)…"
    local listing member stack_dir stack_root candidate
    stack_dir="$(rx 'pwd')" && stack_root="$(rx 'pwd -P')" || {
        it_fail "safety backup source directory resolved" "cannot verify archive destinations"
        return 1
    }
    case "$stack_dir:$stack_root" in /*:/*) ;; *)
        it_fail "safety backup source directory resolved" "expected an absolute directory"
        return 1
        ;;
    esac
    if ! pithead backup -y --no-encrypt >"$OUT_DIR/backup.log" 2>&1; then
        candidate="$(sed -n 's/^.*Backup written to: //p' "$OUT_DIR/backup.log" | tail -n1)"
        it_fail "safety backup created" "see $OUT_DIR/backup.log"
        if [ -n "$candidate" ] && rx "test -f $(quote_arg "$candidate") && test ! -L $(quote_arg "$candidate")"; then
            SAFETY_RESTORE_FAILED=1
            SAFETY_ARCHIVE="$candidate"
            it_warn "backup is valid but stack restart failed; retaining $SAFETY_ARCHIVE"
        fi
        return 1
    fi
    candidate="$(sed -n 's/^.*Backup written to: //p' "$OUT_DIR/backup.log" | tail -n1)"
    case "${candidate%/*}" in "$stack_dir/backups" | "$stack_root/backups") ;; *) candidate="" ;; esac
    [[ "${candidate##*/}" =~ ^pithead-backup-[0-9]{8}-[0-9]{6}\.tar\.gz$ ]] || candidate=""
    if [ -z "$candidate" ] || ! rx "test -f $(quote_arg "$candidate") && test ! -L $(quote_arg "$candidate") && archive_dir=\$(cd -P -- $(quote_arg "${candidate%/*}") && pwd -P) && backups_dir=\$(cd -P -- $(quote_arg "$stack_root/backups") && pwd -P) && test -n \"\$archive_dir\" && test \"\$archive_dir\" = \"\$backups_dir\""; then
        it_fail "safety backup archive located" "the successful backup did not name a regular archive in $stack_root/backups; nothing removed"
        return 1
    fi
    SAFETY_ARCHIVE="$candidate"
    it_log "Safety backup: $SAFETY_ARCHIVE"
    backup_prune rx backups "$SAFETY_ARCHIVE"
    if ! listing="$(rx "tar -tzf $(quote_arg "$SAFETY_ARCHIVE") 2>/dev/null")"; then
        it_fail "safety backup archive readable" "tar could not read the complete archive"
        safety_cleanup
        return 1
    fi
    for member in config.json .env; do
        if printf '%s\n' "$listing" | grep -Fx -e "${stack_root#/}/$member" -e "./${stack_root#/}/$member" \
            -e "${stack_dir#/}/$member" -e "./${stack_dir#/}/$member" >/dev/null; then
            it_pass "backup archive contains $member"
        else
            it_fail "backup archive contains $member" "required member missing"
            safety_cleanup
            return 1
        fi
    done
    wait_status_ok 240 || {
        it_fail "stack recovered after safety backup" "pithead status did not become healthy"
        _SAFETY_RECOVERING=1
        local recovery_dir="$OUT_DIR/safety-backup-recovery"
        if mkdir -p "$recovery_dir"; then
            rx "docker compose ps" 2>&1 | redact >"$recovery_dir/compose-ps.txt" || true
            rx "$IT_PITHEAD status" 2>&1 | redact >"$recovery_dir/health-check.txt" || true
        fi
        safety_restore_exact && safety_cleanup || true
        _SAFETY_RECOVERING=0
        return 1
    }
    if [ "$RUN_IMAGE_UPGRADE" = "1" ]; then
        if ! UPGRADE_BEFORE_TELEMETRY="$(archived_dashboard_durable_rows "$SAFETY_ARCHIVE" "$UPGRADE_TELEMETRY_EPOCH")" ||
            [ -z "$UPGRADE_BEFORE_TELEMETRY" ]; then
            it_fail "safety archive durable dashboard state is readable" "the archived database or a required table is absent"
            safety_cleanup
            return 1
        fi
    fi
}

# Restore the box to the exact pre-test baseline and VERIFY it landed: config byte-identical and
# every wallet/proxy/dashboard/RPC/onion secret category unchanged. A rollback that is not
# verified is not a rollback — on any failure the archive is retained for manual recovery.
safety_secret_drift_categories() { # <baseline category=hash lines> <actual category=hash lines>
    local category baseline actual drift=""
    while IFS='=' read -r category baseline; do
        [ -n "$category" ] || continue
        actual="$(sed -n "s/^${category}=//p" <<<"$2")"
        [ "$actual" = "$baseline" ] || drift="${drift:+$drift,}$category"
    done <<<"$1"
    printf '%s' "$drift"
}

safety_restore_exact() {
    local restored_secrets restore_output restore_rc=0 sr_dir="${OUT_DIR:-}/safety-restore"
    pithead down >/dev/null 2>&1 || true
    SAFETY_RESTORE_FAIL_REASON=""
    restore_output="$(pithead restore -y "$SAFETY_ARCHIVE" 2>&1)" || restore_rc=$?
    restore_output="${restore_output//"$SAFETY_ARCHIVE"/<safety-archive>}"
    if [ -n "${OUT_DIR:-}" ]; then
        printf '%s\n' "$restore_output" | redact | tail -c 65536 >"$OUT_DIR/safety-restore.log" || true
    fi
    if [ "$restore_rc" -ne 0 ]; then
        SAFETY_RESTORE_FAIL_REASON="pithead restore returned non-zero (rc $restore_rc)${OUT_DIR:+; see $OUT_DIR/safety-restore.log}"
    elif ! it_run_logged "$sr_dir" up baseline_up; then
        SAFETY_RESTORE_FAIL_REASON="stack did not come back up (rc $IT_STEP_RC)${IT_STEP_LOG:+; see $IT_STEP_LOG}"
    elif ! wait_status_ok 240; then
        SAFETY_RESTORE_FAIL_REASON="pithead status did not become healthy within 240s"
    elif [ "$(rx 'cat config.json' 2>/dev/null)" != "$BASELINE_CONFIG" ]; then
        SAFETY_RESTORE_FAIL_REASON="restored config.json does not match the baseline byte-for-byte"
    elif ! restored_secrets="$(upgrade_secret_fingerprints)"; then
        SAFETY_RESTORE_FAIL_REASON="restored secret categories are unreadable"
    elif [ "$restored_secrets" != "$BASELINE_EXACT_SECRET_FP" ]; then
        SAFETY_RESTORE_FAIL_REASON="restored secret categories do not match the baseline: $(safety_secret_drift_categories "$BASELINE_EXACT_SECRET_FP" "$restored_secrets")"
    fi
    if [ -n "$SAFETY_RESTORE_FAIL_REASON" ]; then
        SAFETY_RESTORE_FAILED=1
        # This function's FIRST act is `pithead down`. A rollback that then fails has stopped the
        # stack and, without this, returns leaving it stopped — strictly worse than never having
        # tried, because the box mines nothing until a human notices. Put the containers back with
        # a plain `up`: the run is already marked unverified and the archive already retained, so
        # this is about not abandoning the box, not about claiming the restore worked.
        pithead up >/dev/null 2>&1 || true
        wait_status_ok 240 || true
        return 1
    fi
    it_log "rollback complete — exact config and wallet/proxy/dashboard/RPC/onion baseline verified."
    _XVB_RESTORE_ARMED=0
    _SAFETY_RESTORE_ARMED=0
}

# On a failed run, roll the box back to the pre-test safety backup.
safety_rollback_if_failed() {
    [ "$SAFETY_BACKUP" = "1" ] && [ -n "$SAFETY_ARCHIVE" ] || return 0
    [ "$IT_FAIL" -gt 0 ] || return 0
    it_warn "failures detected — rolling back to the safety backup ($SAFETY_ARCHIVE)…"
    safety_restore_exact || {
        it_fail "safety rollback restored the exact healthy baseline" "$SAFETY_RESTORE_FAIL_REASON; archive retained at $SAFETY_ARCHIVE"
        return 1
    }
}

safety_abort_restore() {
    local original_rc=$? restore_failed=0
    [ -z "${RESET_DASHBOARD_DECOY_DASHBOARD:-}" ] || reset_dashboard_remove_blocker || restore_failed=1
    if [ -n "${HARDENING_ONION_SNAPSHOT:-}" ] && ! hardening_onion_restore; then
        restore_failed=1
        it_warn "interrupted hardening could not restore its onion baseline; recovery copies retained"
    fi
    if [ "${ROTATE_ONION_RESTORE_ARMED:-0}" = "1" ] && ! rotate_onion_restore; then
        restore_failed=1
        it_warn "interrupted onion rotation could not restore its original identity"
    fi
    if [ "${BACKUP_ONLY:-0}" = 1 ] && [ "${_SAFETY_RECOVERING:-0}" = 1 ]; then
        restore_failed=1
        it_warn "interrupted safety recovery; archive retained at ${SAFETY_ARCHIVE:-<none>}"
    elif [ "${BACKUP_ONLY:-0}" = 1 ]; then
        safety_cleanup || restore_failed=1
    elif [ -n "${SAFETY_ARCHIVE:-}" ] && [ "$_SAFETY_RESTORE_ARMED" = 1 ] && [ "${SAFETY_RESTORE_FAILED:-0}" = 0 ]; then
        it_warn "interrupted destructive run — restoring the safety backup"
        safety_restore_exact || restore_failed=1
    elif [ -n "${SAFETY_ARCHIVE:-}" ] && [ "$_SAFETY_RESTORE_ARMED" = 1 ]; then
        # A restore already failed this run. Retrying it here would repeat its opening `pithead
        # down` and fail the same way, so the run would END with the stack stopped even after the
        # in-run restore had put it back. One attempt, then hand the box to a human with the
        # archive still on it.
        it_warn "a rollback already failed this run — not retrying at exit; archive retained at ${SAFETY_ARCHIVE:-<none>}"
    fi
    reset_dashboard_cleanup || restore_failed=1
    [ -z "$_SAFETY_FOREIGN_TRAP" ] || eval "$_SAFETY_FOREIGN_TRAP"
    [ "$restore_failed" = 0 ] || exit 1
    return "$original_rc"
}

arm_safety_abort_restore() {
    local cur
    cur="$(trap -p EXIT)"
    _SAFETY_RESTORE_ARMED=1
    case "$cur" in *safety_abort_restore*) return 0 ;; esac
    if [ -n "$cur" ]; then
        local -a parsed
        eval "parsed=($cur)"
        _SAFETY_FOREIGN_TRAP="${parsed[2]}"
    fi
    trap safety_abort_restore EXIT
}

reset_dashboard_remove_blocker() {
    rx "ids=\$(docker ps -aq --filter label=pithead.itest=reset-dashboard-blocker) && { [ -z \"\$ids\" ] || docker rm -f \$ids; }" >/dev/null 2>&1 || {
        it_fail "reset-dashboard name blocker removed" "could not remove the labelled p2pool blocker container"
        return 1
    }
}

reset_dashboard_cleanup() {
    [ -n "${RESET_DASHBOARD_DECOY_DASHBOARD:-}" ] || return 0
    if [ -n "${BASELINE_CONFIG:-}" ] && ! push_config "$BASELINE_CONFIG"; then
        it_fail "reset-dashboard baseline config restored" "cleanup failed; decoy paths and safety archive retained"
        return 1
    fi
    if ! rx "rm -rf -- $(quote_arg "$RESET_DASHBOARD_DECOY_DASHBOARD") $(quote_arg "$RESET_DASHBOARD_DECOY_P2POOL")" >/dev/null 2>&1; then
        it_fail "reset-dashboard decoys removed" "cleanup failed; decoy paths and safety archive retained"
        return 1
    fi
    RESET_DASHBOARD_DECOY_DASHBOARD=""
    RESET_DASHBOARD_DECOY_P2POOL=""
}

# Remove the generated safety archive once we're done (kept on --keep, or if restore failed).
safety_cleanup() {
    reset_dashboard_cleanup || return 1
    [ -n "$SAFETY_ARCHIVE" ] || return 0
    if [ "$SAFETY_RESTORE_FAILED" != "0" ]; then
        it_warn "retaining the safety backup after a failed rollback: $SAFETY_ARCHIVE"
    elif [ "$KEEP_STATE" = "1" ]; then
        it_warn "--keep: leaving the safety backup at $SAFETY_ARCHIVE"
    else
        if ! rx "rm -f -- $(quote_arg "$SAFETY_ARCHIVE") $(quote_arg "${SAFETY_ARCHIVE%/*}/.pithead-e2e-safety/${SAFETY_ARCHIVE##*/}") && test ! -e $(quote_arg "$SAFETY_ARCHIVE") && test ! -L $(quote_arg "$SAFETY_ARCHIVE")" >/dev/null 2>&1; then
            it_fail "safety backup archive removed" "cleanup failed; unencrypted archive retained"
            return 1
        fi
        it_step "removed the safety backup archive"
    fi
}

# --- Restore + summary ------------------------------------------------------
restore_baseline() {
    [ "$KEEP_STATE" = "1" ] && {
        it_warn "--keep set: leaving the box on the last scenario."
        return
    }
    [ -z "$BASELINE_CONFIG" ] && return
    it_log "Restoring original config.json and re-applying…"
    # A restore that reports a warning and moves on leaves the next run on an unknown baseline.
    # Every step is binding, and the config/secret state is re-read and compared afterwards.
    local br_dir="${OUT_DIR:-}/baseline-restore"
    if ! it_run_logged "$br_dir" config-write push_config "$BASELINE_CONFIG"; then
        SAFETY_RESTORE_FAILED=1
        it_fail "restore original config and healthy stack" \
            "config write returned non-zero (rc $IT_STEP_RC)${IT_STEP_LOG:+; see $IT_STEP_LOG}; safety archive retained"
        return 1
    elif ! it_run_logged "$br_dir" apply pithead apply -y; then
        SAFETY_RESTORE_FAILED=1
        it_fail "restore original config and healthy stack" \
            "pithead apply returned non-zero (rc $IT_STEP_RC)${IT_STEP_LOG:+; see $IT_STEP_LOG}; safety archive retained"
        return 1
    elif ! wait_status_ok 240; then
        SAFETY_RESTORE_FAILED=1
        it_fail "restore original config and healthy stack" \
            "pithead status did not become healthy within 240s${IT_STEP_LOG:+; see $IT_STEP_LOG for the apply}; safety archive retained"
        return 1
    fi
    if [ "$(rx 'cat config.json')" != "$BASELINE_CONFIG" ] ||
        [ "$(secret_fingerprint)" != "$BASELINE_SECRET_FP" ]; then
        SAFETY_RESTORE_FAILED=1
        it_fail "restore exact config and secrets" "post-restore verification failed; safety archive retained"
        return 1
    fi
    it_pass "original config and secrets restored exactly"
}

restore_run_baseline() {
    hardening_onion_settle
    if [ "$_UPGRADE_RESTORE_ARMED" = "1" ]; then
        restore_upgrade_baseline
    else
        safety_rollback_if_failed
        restore_baseline
    fi
    [ "$SAFETY_RESTORE_FAILED" = 0 ] && _SAFETY_RESTORE_ARMED=0
    safety_cleanup
}

summary() {
    echo ""
    it_log "════════════════ summary ════════════════"
    it_log "passed:  $IT_PASS"
    it_log "skipped: $IT_SKIPPED scenarios, $IT_SKIPPED_PHASES phases, $IT_SKIPPED_LEGS legs"
    # #1083: the totals above say how much did not run; this line says how much of that is a GAP.
    # Five stable skips read as "known and fine" for months precisely because one number could not
    # tell an accepted absence from an uncovered path. Only "missing" is the second kind.
    it_log "  of which: $IT_SKIPPED_MISSING missing (an input would have run it), $IT_SKIPPED_BY_DESIGN by-design (this run's mode excludes it), $IT_SKIPPED_COVERED covered elsewhere"
    # Name what did not run (#1365). The count says how big the hole is; only the names say
    # where it is, and a summary that cannot distinguish "checked and clean" from "never ran"
    # is not a verdict. Goes to stderr with the other warnings so a log split by stream keeps
    # the omissions next to the reasons that caused them.
    if [ -n "$IT_SKIPPED_NAMES" ]; then
        it_warn "did NOT run:"
        echo -e "$IT_SKIPPED_NAMES" >&2
    fi
    if [ "$IT_ALERT_REFUSED" -gt 0 ]; then
        it_warn "third-party refusals: $IT_ALERT_REFUSED (an environment fact, not a stack failure — #424)"
        echo -e "$IT_ALERT_REFUSED_NAMES" >&2
    fi
    if [ "$IT_FAIL" -gt 0 ]; then
        it_err "failed:  $IT_FAIL"
        echo -e "$IT_FAILED_NAMES" >&2
        it_err "Artifacts for failed scenarios are under $OUT_DIR/"
        return 1
    fi
    it_log "failed:  0"
    it_log "All assertions passed. Artifacts/manifest under $OUT_DIR/"
    return 0
}

# --- RigForge integration phase (--rigforge) --------------------------------
# self-skips when the bench has no RigForge feed.
