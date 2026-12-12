# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
: "${OS_RUN_SUITE:?source via the suite runner}"
phase_fault() {
    info "phase: fault injection — a brick is disqualifying, not deducted"
    local img bundle marker i out

    info "building v1 image (marker v1)"
    img=$(_build_image v1) || {
        bad "v1 image build failed (/tmp/os-fault-build.log)"
        return
    }
    _vm_boot_disk "$img" && _wait_ssh 300 || {
        bad "v1 guest never answered SSH"
        return
    }
    # shellcheck disable=SC2154  # shared through the assembled runner scope
    ok "v1 boots and answers SSH ($ip)"

    info "building v2 bundle (marker v2)"
    bundle=$(_build_bundle v2) || {
        bundle_build_evidence
        bad "v2 bundle build failed — read the build output above (/tmp/os-fault-bundle.log)"
        return
    }
    [ -n "$bundle" ] && [ -f "$bundle" ] || {
        bad "no update bundle produced"
        return
    }
    ok "v2 bundle built: $(basename "$bundle")"
    _stage_bundle "$bundle" || {
        bad "staging the bundle on the guest failed"
        return
    }

    # Fault A: cut power WHILE the updater is writing the spare slot. The invariant is not that
    # the update survives — it is that the box still boots something.
    local mark verdict start_out
    for i in 1 2 3; do
        info "fault A$i — destroy mid-write"
        _ssh "nohup sh -c '$(_install_cmd /data/update.bundle)' >/tmp/inst.log 2>&1 &" || true
        sleep 12
        verdict=$(fault_power_cut "$VM") || {
            bad "A$i: the power cut did not take — the domain was still up after a minute of virsh destroy, so no boot was judged: $verdict"
            return
        }
        sleep 3
        mark=$(fault_serial_cut "$SERIAL") || {
            bad "A$i: could not set the console aside before restarting the guest — its boot could not be judged, so the leg stops here"
            return
        }
        # A start that fails leaves no guest to judge: that is the harness, not a brick (#2746:
        # jobs 220 and 129 read an A1 console with not one byte after the cut).
        start_out=$(virsh start "$VM" 2>&1) || {
            bad "A$i: virsh start failed after the cut, so no boot was judged: $(tr -s '\n' ' ' <<<"$start_out" | cut -c1-200)"
            return
        }
        # A hard power cycle can hand the guest a NEW DHCP lease; without re-reading it here,
        # _wait_ssh spends its whole budget probing the address it held before the cut (#2381:
        # bench-ci job 101 read a booted, unreachable guest as BRICKED — an "all"-phase run had let
        # the lease this address was based on age out before the fault phase even started).
        _wait_dhcp_ip 60 || true
        if _wait_ssh 300; then
            marker=$(_marker)
            ok "A$i: survived a mid-write power cut — booted slot marker '$marker'"
        elif verdict=$(fault_boot_verdict "$SERIAL" "$mark"); then
            bad "A$i: $verdict — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying)"
            return
        elif [ $? -eq 2 ]; then
            bad "A$i: $verdict"
            return
        else
            bad "A$i: BRICKED — $verdict — domain: $(virsh domstate "$VM" --reason 2>&1 | head -1) (disqualifying)"
            return
        fi
    done

    # Fault C: hand the updater a CORRUPTED bundle. Three power cuts just landed on this guest,
    # so a damaged download is exactly what a real box would be holding. The bar is a clean
    # refusal — refusing to install is correct, crashing is not, and bricking is disqualifying.
    info "fault C — install a deliberately corrupted bundle"
    _ssh "dd if=/dev/urandom of=/data/update.bundle bs=1M seek=8 count=2 conv=notrunc" >/dev/null 2>&1 || true
    mark=$(fault_serial_mark "$SERIAL") || {
        bad "C: could not read the console size before the corrupt install — a failed boot after it could not be judged, so the leg stops here"
        return
    }
    local corrupt_rc=0
    out=$(_ssh "$(_install_cmd /data/update.bundle) 2>&1") || corrupt_rc=$?
    if printf '%s' "$out" | grep -qi "panic"; then
        bad "C: the updater PANICKED on a corrupt bundle instead of refusing it"
        info "  $(printf '%s' "$out" | grep -i panic | os_redact_addr | head -1 | cut -c1-150)"
    elif [ "$corrupt_rc" -eq 0 ]; then
        # The old check only asserted the absence of "panic" — an install that quietly ACCEPTED
        # the tampered bundle read as a pass. The refusal itself is the assertion.
        bad "C: a corrupted/tampered bundle was ACCEPTED (installer exited 0)"
    else
        ok "C: a corrupt bundle is refused without crashing (exit $corrupt_rc)"
    fi
    if _wait_ssh 300; then
        ok "C: still boots after being handed a corrupt bundle (marker '$(_marker)')"
    elif verdict=$(fault_boot_verdict "$SERIAL" "$mark"); then
        bad "C: $verdict — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying)"
        return
    elif [ $? -eq 2 ]; then
        bad "C: $verdict"
        return
    else
        bad "C: BRICKED — $verdict (disqualifying)"
        return
    fi

    # Fault B: cut power during the commit itself, the smallest and most dangerous window.
    # Re-stage first: the bundle on /data has just survived three power cuts and been corrupted
    # on purpose, and this leg is measuring the commit window, not bundle integrity.
    info "installing v2 fully, then destroying mid-commit"
    _stage_bundle "$bundle" || {
        bad "re-staging the bundle before the commit test failed"
        return
    }
    local before
    before=$(_boot_id) || bad "could not read the boot id before the install — a reconnect and a reboot would look alike"
    [ -n "$before" ] || return
    out=$(_ssh "$(_install_and_boot_cmd /data/update.bundle) 2>&1" || true)
    [ -n "$out" ] && info "install output: $(printf '%s' "$out" | os_redact_addr | tail -3 | tr '\n' ' ' | cut -c1-160)"
    _wait_new_boot "$before" 300 || {
        bad "guest never returned after installing v2"
        return
    }
    marker=$(_marker)
    if [ "$marker" = "v2" ]; then
        ok "installed update is running (marker v2)"
    else
        bad "expected v2 after installing and booting the spare, got '$marker'"
        return
    fi
    _ssh "nohup sh -c '$(_commit_cmd)' >/tmp/commit.log 2>&1 &" || true
    sleep 1
    verdict=$(fault_power_cut "$VM") || {
        bad "B: the power cut did not take — the domain was still up after a minute of virsh destroy, so no boot was judged: $verdict"
        return
    }
    sleep 3
    mark=$(fault_serial_cut "$SERIAL") || {
        bad "B: could not set the console aside before restarting the guest — its boot could not be judged, so the leg stops here"
        return
    }
    # A start that fails leaves no guest to judge: that is the harness, not a brick (#2746:
    # jobs 220 and 129 read an A1 console with not one byte after the cut).
    start_out=$(virsh start "$VM" 2>&1) || {
        bad "B: virsh start failed after the cut, so no boot was judged: $(tr -s '\n' ' ' <<<"$start_out" | cut -c1-200)"
        return
    }
    _wait_dhcp_ip 60 || true # same stale-lease hazard as fault A above
    if _wait_ssh 300; then
        ok "B: survived a mid-commit power cut — booted slot marker '$(_marker)'"
    elif verdict=$(fault_boot_verdict "$SERIAL" "$mark"); then
        bad "B: $verdict — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying)"
        return
    elif [ $? -eq 2 ]; then
        bad "B: $verdict"
        return
    else
        bad "B: BRICKED — $verdict — domain: $(virsh domstate "$VM" --reason 2>&1 | head -1) (disqualifying)"
        return
    fi

    # Operator-initiated rollback: a release can be bad without failing its health check, so the operator must
    # be able to put the previous version back on demand — not only wait for an automatic fallback.
    info "operator-initiated rollback"
    marker=$(_marker)
    if _reboot_wait "$(_rollback_cmd)" 300; then
        local after
        after=$(_marker)
        if [ -n "$after" ] && [ "$after" != "$marker" ]; then
            ok "operator rollback works on demand ($marker -> $after)"
        else
            bad "operator rollback did not change the running slot (still '$after')"
        fi
    else
        bad "guest did not return after an operator-initiated rollback"
        return
    fi

    # The box must still be updatable afterwards, not merely alive. Commit first: an operator who
    # has just rolled back to a known-good version would mark it good before updating again, and
    # Rugix correctly refuses to install onto a system that has not yet verified its own boot
    # ("system needs to be committed before installing an update"). Skipping the commit tested an
    # operator nobody is, and scored a safety feature as a failure.
    local out
    _ssh "$(_commit_cmd)" >/dev/null 2>&1 || true
    if out=$(_ssh "$(_install_cmd /data/update.bundle) 2>&1"); then
        ok "still updatable after fault injection"
    else
        bad "no longer accepts an update after fault injection"
        printf '%s\n' "$out" | os_redact_addr | tail -12 | sed 's/^/       /'
    fi

    phase_fault_fresh_slot_reset || info "fault F ended red; faults E and D still run"

    info "fault E — recovery-bundle with the stack down (#4038)"
    phase_fault_recovery_bundle

    # Fault D (#2067c, the #1029 class): cut power WHILE a FRESH guest's first boot is loading its
    # baked container images from the archive (lib/pithead/11-baked-images.sh) — the interrupted
    # write a real USB stick produces, on a disk this harness can actually destroy mid-write. A
    # virtual disk cannot show stick-media wear or the firmware's Restore-on-AC-Power-Loss setting
    # (#2067 says so outright); it can show this half. The repair that runs on every boot
    # (repair_broken_image_store) is unit-tested already (tests/stack) — this proves it fires from a
    # REAL virsh destroy, not just the fixture. A fresh guest is required: the guest this phase has
    # been using already has its images loaded, so the load window this leg needs is already gone.
    info "fault D — destroy mid first-boot image load (#1029 class)"
    local fresh_img
    fresh_img=$(_build_image v1) || {
        bad "D: v1 image build failed (/tmp/os-fault-build.log)"
        return
    }
    _vm_boot_disk "$fresh_img" || {
        bad "D: could not boot a fresh guest for the image-load fault"
        return
    }
    if ! wait_serial "Loading this build's container images" 180; then
        bad "D: the first-boot image load never started — cannot exercise the cut"
        return
    fi
    _wait_ssh 120 || {
        bad "D: SSH never came up while the first-boot image load ran"
        return
    }
    local before deadline=$(($(date +%s) + 120))
    before=$(_boot_id) || {
        bad "D: could not read the boot id before the image-load cut"
        return
    }
    while [ "$(date +%s)" -lt "$deadline" ]; do
        _ssh "pgrep -f '[p]odman.*load' >/dev/null" && break
        sleep 1
    done
    if _ssh "pgrep -f '[p]odman.*load' >/dev/null"; then
        ok "D: first-boot image load is active"
    else
        bad "D: the first-boot image load finished before the cut — cannot exercise the interruption"
        return
    fi
    verdict=$(fault_power_cut "$VM") || {
        bad "D: the power cut during the image load did not take — the domain was still up after a minute of virsh destroy, so no boot was judged: $verdict"
        return
    }
    sleep 3
    local serial_before
    serial_before=$(fault_serial_cut "$SERIAL") || {
        bad "D: could not set the console aside before restarting the guest — its boot could not be judged, so the leg stops here"
        return
    }
    virsh start "$VM" >/dev/null 2>&1 || {
        bad "D: could not restore power after the image-load cut"
        return
    }
    _wait_dhcp_ip 60 || true # same stale-lease hazard as fault A/B above (#2381)
    if _wait_new_boot "$before" 300; then
        ok "D: survived a power cut mid image load — booted"
    else
        # A clean refusal is an acceptable outcome too (#2067c: "repairs the store or refuses with
        # a legible console message") — only silence is disqualifying. The serial log is
        # cumulative, so admit only text written after THIS cut, never boot noise from before it.
        #
        # The match is the product's OWN narration of this damage class, both from
        # lib/pithead/11-baked-images.sh, because only those two sentences distinguish a box that
        # SAW the interrupted load from one that merely kept talking. A generic
        # /[Ee]rror|[Ff]ail|[Cc]ould not/ matches the "Failed to start ..." chatter every boot
        # emits, a bricked one included, so it greened exactly the outcome this leg exists to catch.
        local refusal deadline=$(($(date +%s) + 60)) verdict
        local legible='The container image store is damaged|Could not load the baked image archive'
        while [ "$(date +%s)" -lt "$deadline" ]; do
            refusal=$(fault_serial_since "$SERIAL" "$serial_before") || break
            grep -qE "$legible" <<<"$refusal" && break
            sleep 3
        done
        if grep -qE "$legible" <<<"${refusal:-}"; then
            ok "D: refused to continue after the interrupted load, with a legible console message"
        elif verdict=$(fault_boot_verdict "$SERIAL" "$serial_before"); then
            bad "D: $verdict — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying)"
        elif [ $? -eq 2 ]; then
            bad "D: $verdict"
        else
            # Narrowing the match makes a red actionable only if it says what the console DID say.
            bad "D: BRICKED — $verdict — domain: $(virsh domstate "$VM" --reason 2>&1 | head -1) (disqualifying)"
        fi
        return
    fi
    # The store check must come AFTER the wizard confirms it served: `_wait_ssh` only means sshd
    # answered (gated on /data.mount, not on the wizard's own load_baked_images call), so checking
    # the store immediately raced the repair-then-reload cycle load_baked_images runs before the
    # wizard ever serves — and lost that race on the very first bench run (measured).
    if _wait_setup_page 180; then
        ok "D: install-from-stick still works afterwards — the wizard serves again"
    else
        bad "D: the wizard never served after recovering from the image-load cut — the box is not usable"
    fi
    local broken
    broken=$(_ssh 'root=$(podman info --format "{{.Store.GraphRoot}}" 2>/dev/null); find "$root/overlay" -maxdepth 2 -name lower -size 0 -print -quit 2>/dev/null')
    if [ -z "$broken" ]; then
        ok "D: the image store repaired itself — no zero-length layer metadata left behind"
    else
        bad "D: the image store is still damaged after the cut: $broken"
    fi
}

# The last-resort path — never yet run against a real disk. Two legs, opt-in (destructive, and
# the recovery leg re-partitions/re-mounts a disk out from under a running guest).
#
#   leg 1  a PROVISIONED machine runs `pithead factory-reset -y` — the real command, not a
#          reimplementation of it — which arms the `pithead-reset` marker on the ESP
#          ($PRESEED_DIR/pithead-reset, default /boot/efi) and reboots. pithead-data-reset picks
#          the marker up before /data mounts, reformats it, and consumes the marker. Assert the
#          machine comes back to the wizard without bricking, the provisioned config and old
#          container images are gone, and — the reset-tier rule — host identity (SSH host-key
#          fingerprint, machine-id) is FRESH, not carried over: a handed-over box must not keep
#          the old owner's identity (os/overlay/pithead-data-reset). The reseed directive itself
#          (systemd-repart's MakeDirectories= for the overlay/var upperdirs and /pithead) is
#          proven statically against the built image in tests/os/verify-image.sh (#1092) — a
#          post-boot dir check here cannot observe a dropped entry honestly (see the comment at
#          the assertion site below).
#   leg 2  the OTHER trigger: a data partition that will not mount even after fsck. Corrupt the
#          ext4 magic on partition 4 (the fixed data slot) from the HOST, on the powered-off
#          disk, then boot and assert the box self-heals into the wizard instead of bricking.
