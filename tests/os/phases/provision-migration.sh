# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
: "${OS_RUN_SUITE:?source via the suite runner}"
# shellcheck source=tests/os/migration-same-version-fallback.sh
source "$SCRIPT_DIR/migration-same-version-fallback.sh" || return $?
# shellcheck source=tests/os/migration-recovery.sh
source "$SCRIPT_DIR/migration-recovery.sh" || return $?

# ---- no room for the Tari migration (#2645): the migrating bundle is refused, nothing installed ----
# The staged data_migration bundle meets a /data filled to 1 GiB free, below the 5 GiB margin alone,
# so the local Tari node's data.mdb plus the margin cannot fit whatever its size. The refusal must
# leave both slots' RAUC records, the /data floor and the migration marker as they were. The filler
# then goes, and the caller's install below is the has-room case. The filler is fallocated on
# data.mdb's own filesystem, so no bytes are written; any leftover from an aborted run is removed.
# Returns 2 only when the filler is still there, the one failure the install below cannot survive.
_phase_provision_migration_space_refusal() {
    local db mode mount fill rauc_before rauc_after floor_before out rc
    mode=$(_ssh "sed -n 's/^TARI_MODE=//p' /data/pithead/.env" | tr -d '\r')
    db=$(_ssh "cd /data/pithead && bash -c '. ./pithead && tari_local_db_file'" | tr -d '\r')
    if [ "$mode" != "local" ] || [ -z "$db" ]; then
        bad "the space refusal needs a local Tari node with a database to measure: TARI_MODE='$mode', data.mdb '${db:-none}'"
        return 1
    fi
    mount=$(_ssh "df -P '$db' | awk 'NR==2{print \$6}'" | tr -d '\r')
    fill="$mount/.pithead-space-fixture"
    _ssh "rm -f '$fill'"
    rauc_before=$(_ssh "rauc status --detailed --output-format=shell 2>/dev/null" |
        grep -E '^RAUC_(BOOT_PRIMARY|SLOT_STATUS_(BUNDLE_HASH|INSTALLED_TIMESTAMP|ACTIVATED_TIMESTAMP)_[0-9]+)=')
    floor_before=$(_ssh "cat /data/pithead/.os-data-floor 2>/dev/null" | tr -d ' \r\n')
    if [ -z "$rauc_before" ]; then
        bad "rauc status carried no slot records to compare — the refusal's 'nothing installed' cannot be checked"
        return 1
    fi
    if ! _ssh "a=\$(df -Pk '$mount' | awk 'NR==2{print \$4}') && fallocate -l \$((a - 1048576))K '$fill'"; then
        _ssh "rm -f '$fill'"
        bad "could not fill $mount to 1 GiB free for the space refusal"
        return 1
    fi
    out=$(_ssh "cd /data/pithead && ./pithead os-update /data/update.bundle --yes 2>&1")
    rc=$?
    _ssh "rm -f '$fill'"
    if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "Refusing: this update declares a chain data migration"; then
        ok "os-update refused the data_migration bundle with $mount at 1 GiB free (rc=$rc)"
    else
        bad "os-update did not refuse the data_migration bundle on a full $mount (rc=$rc): $(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
        return 1
    fi
    if printf '%s' "$out" | grep -qE "GiB free on $mount \(Tari's data.mdb plus a 5 GiB margin\), and it has [01] GiB free"; then
        ok "the refusal names the volume, the size needed and the size free"
    else
        bad "the refusal does not name the volume, the size needed and the size free: $(printf '%s' "$out" | os_redact_addr | tail -1)"
    fi
    rauc_after=$(_ssh "rauc status --detailed --output-format=shell 2>/dev/null" |
        grep -E '^RAUC_(BOOT_PRIMARY|SLOT_STATUS_(BUNDLE_HASH|INSTALLED_TIMESTAMP|ACTIVATED_TIMESTAMP)_[0-9]+)=')
    if [ "$rauc_after" = "$rauc_before" ] && ! printf '%s' "$out" | grep -q "Installing OS update bundle"; then
        ok "nothing was installed: every slot's RAUC record is unchanged"
    else
        bad "the refused update changed a slot: RAUC records before/after differ or rauc install ran"
    fi
    if _ssh "test ! -e /data/pithead/.os-migration-pending" &&
        [ "$(_ssh "cat /data/pithead/.os-data-floor 2>/dev/null" | tr -d ' \r\n')" = "$floor_before" ]; then
        ok "the refusal left the /data floor (${floor_before:-none}) and the migration marker as they were"
    else
        bad "the refused update wrote the migration marker or moved the /data floor"
    fi
    if _ssh "test ! -e '$fill'"; then
        ok "the space fixture is gone; the install below is the has-room case"
    else
        bad "the space fixture could not be removed from $mount"
        return 2
    fi
}
_phase_provision_migration() {
    # ---- migration hold (#851): a data_migration update starts the chain only POST-commit ----
    # The deadlock rule's automatic-fallback half: on the first boot of a flagged bundle, pithead-boot must
    # bring the stack up WITHOUT the chain services, commit on that reduced stack, and only then start monerod
    # — so a failed health check still falls back onto /data the old OS can read. The journal lines are the
    # race-free evidence (the hold and the release are both logged); the podman poll additionally proves
    # monerod never ran while the slot was uncommitted.
    info "migration leg — build a data_migration bundle, install via os-update, boot it"
    # Credentials are read by the existing authenticated approval helpers through dynamic scope.
    # shellcheck disable=SC2034,SC2154
    local DASH_USER="$pv_user" DASH_PASS="$pv_pass"
    migration_prepare_old || {
        bad "the selected pre-fix baseline could not be provisioned and verified"
        return 1
    }
    local mig_bundle
    mig_bundle=$(PITHEAD_DATA_MIGRATION=true PITHEAD_MIN_OS_VERSION="$(tr -d ' \n' <VERSION)" _build_bundle vmig) || {
        bundle_build_evidence
        bad "migration bundle build failed — read the build output above (/tmp/os-fault-bundle.log)"
        return 1
    }
    # All bundle builds overwrite update.raucb. Retain the good bundle before the fault build.
    mig_bundle=$(preserve_migration_bundle "$mig_bundle") || {
        bad "could not retain the good migration bundle for fallback recovery"
        return 1
    }
    _stage_bundle "$mig_bundle" || {
        bad "staging the migration bundle failed"
        return 1
    }
    # Not gating: a failed sub-leg is its own row, and the install below still runs, unless the
    # filler is still on /data, where that install would be refused for the fixture's fault.
    _phase_provision_migration_space_refusal
    [ "$?" -ne 2 ] || return 1
    migration_seed_old || {
        bad "the existing old dashboard snapshot could not be seeded and independently verified"
        return 1
    }
    # os-update is the path that writes the pending marker (a bare rauc install does not) — and
    # this is also the first tier-4 exercise of os-update against a REAL bundle: it needs
    # unsquashfs on the appliance to read the manifest back, which CI's stubbed rauc never shows.
    local ou_out ou_rc
    ou_out=$(_ssh "cd /data/pithead && ./pithead os-update /data/update.bundle --yes 2>&1")
    ou_rc=$?
    if [ "$ou_rc" -ne 0 ]; then
        osupdate_failure_evidence "$ou_rc" "$ou_out" # both transport ends + the console, at the moment of death
        bad "pithead os-update failed on the guest — see the guest evidence above, and do not restate the cause without reading it"
        return 1
    fi
    marker=$(_ssh "cat /data/pithead/.os-migration-pending 2>/dev/null" | tr -d ' \r\n')
    if [ -n "$marker" ]; then
        ok "os-update left the migration-pending marker ($marker)"
    else
        bad "no migration-pending marker after installing a data_migration bundle"
        return 1
    fi
    _reboot_wait reboot 300 || {
        bad "guest never returned after booting the migration bundle"
        return 1
    }
    local recovery_allowed=1 candidate_commit
    candidate_commit=$(_ssh 'cat /opt/pithead/BUILD_COMMIT' | tr -d '\r\n')
    if [[ "$candidate_commit" =~ ^[0-9a-f]{40}$ ]] && [ "$candidate_commit" = "$(git rev-parse HEAD)" ]; then
        ok "migration candidate BUILD_COMMIT $candidate_commit matches the tested head"
    else
        bad "the migration boot did not load the tested candidate source"
        recovery_allowed=0
    fi
    if migration_release_wait; then
        if [ "$(_marker)" = vmig ] && _ssh 'slot=$(sed -n "s/.*rauc.slot=\([AB]\).*/\1/p" /proc/cmdline); test -n "$slot" && grub-editenv /boot/efi/grub/grubenv list | grep -qx "${slot}_OK=1"'; then
            ok "the migrating slot committed unattended and released the chain services"
        else
            bad "the released migrating slot is not marked good in the bootloader"
            recovery_allowed=0
        fi
        # shellcheck disable=SC2154 # pv_user/pv_pass are set by the initial leg (phase-level locals).
        assert_appliance_hostname_identity fixture-next "A/B update" "$pv_user" "$pv_pass"
    else
        migration_release_deadline_evidence
        if [ -n "$migration_release_line" ]; then
            bad "the migrating slot never reached the post-commit release — the boot journal ended the wait at round $migration_release_rounds with [$migration_release_line] — read the guest evidence above before blaming the hold"
        else
            bad "the migrating slot never reached the post-commit release — the hold deadlocked the gate it was built not to (waited at least $((migration_release_rounds * 5))s of polls for the release line; guest evidence above)"
        fi
        return 1
    fi
    if [ "$migration_release_early" = 0 ]; then
        ok "monerod never ran while the slot was uncommitted"
    else
        bad "monerod ran BEFORE the commit — the migration would beat the fallback decision"
        recovery_allowed=0
    fi
    if _ssh "journalctl -u pithead-boot -b | grep -q 'holding chain services'"; then
        ok "boot journal shows the chain hold"
    else
        bad "no 'holding chain services' line in the boot journal — the hold path never ran"
        recovery_allowed=0
    fi
    if _ssh 'slot=$(sed -n "s/.*rauc.slot=\([AB]\).*/\1/p" /proc/cmdline); version=$(tr -d "[:space:]" </data/pithead/VERSION); test -n "$slot" && journalctl -u pithead-boot -b -o cat | grep -Fxq "pithead-boot: migration marker claimed: $version|$slot"'; then
        ok "the candidate recorded its durable migration claim with the booted A/B slot"
    else
        bad "the boot journal does not prove the candidate owned its migration marker"
        recovery_allowed=0
    fi
    # /run is fresh on this boot. This is the ordinary commit gate's final status record,
    # captured before mark-good and the release up; it proves actual stopped states.
    if _ssh "grep -Eq 'p2pool[[:space:]]+(created|exited|stopped)[[:space:]]' /run/pithead-boot-status.log && grep -Eq 'xmrig-proxy[[:space:]]+(created|exited|stopped)[[:space:]]' /run/pithead-boot-status.log"; then
        ok "the ordinary pre-commit gate observed P2Pool and the proxy stopped with the carried release"
    else
        bad "the ordinary pre-commit gate did not record both mining services stopped"
        recovery_allowed=0
    fi
    # After the release: monerod back up, marker consumed.
    local mig_node_up=0
    for _ in $(seq 60); do
        if _ssh "podman inspect monerod tari | jq -e 'length == 2 and all(.[]; .State.Running == true)' >/dev/null"; then
            mig_node_up=1
            break
        fi
        sleep 5
    done
    if [ "$mig_node_up" = 1 ]; then
        ok "local Monero and Tari services started post-commit before recovery reconfiguration"
    else
        bad "local Monero or Tari did not start after the commit"
        recovery_allowed=0
    fi
    if _ssh "test -f /data/pithead/.os-migration-pending"; then
        bad "the migration-pending marker survived the commit"
        recovery_allowed=0
    else
        ok "the migration-pending marker was consumed"
    fi
    local recovered_since
    CLEARNET_FIXTURE_DIAG=""
    recovered_since=$(_ssh 'date +%s' | tr -d '\r\n') || recovered_since=""
    if [ "$recovery_allowed" != 1 ]; then
        bad "post-commit mining recovery was not proved; remote configuration cannot replace missing hold or commit evidence"
    elif ! [[ "$recovered_since" =~ ^[0-9]+$ ]]; then
        bad "post-commit mining recovery was not proved; the guest clock could not be read, so mining readiness was not attempted"
    elif ! migration_remote_recovery; then
        bad "post-commit mining recovery was not proved; remote reconfiguration was not confirmed applied, so mining readiness was not attempted${CLEARNET_FIXTURE_DIAG:+; clearnet fixture: $CLEARNET_FIXTURE_DIAG}"
    elif migration_wait_for_mining "$recovered_since"; then
        ok "after the recorded hold and unattended commit, reserved nodes are synced, mining services are healthy and hashes advance"
    else
        migration_mining_deadline_evidence "$recovered_since"
        bad "post-commit mining recovery was not proved; mining never became ready after the applied remote commit — guest evidence above"
    fi
    approval_restore_pending || {
        bad "the migration leg could not restore its original Tari configuration"
        return 1
    }
    # With the marker gone, a chain node that dies on its migration must reach the operator (#2588).
    phase_provision_chain_fault_after_release "$pv_user" "$pv_pass"
    if ! phase_provision_same_version_fallback; then
        bad "the data-floor fallback leg was not exercised: the same-version fallback left no verified committed guest"
        rm -f "$mig_bundle"
        return 1
    fi
    phase_provision_floor_fallback_leg "$mig_bundle"
    rm -f "$mig_bundle"
}
