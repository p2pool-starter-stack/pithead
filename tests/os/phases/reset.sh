# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
# shellcheck source=tests/os/phases/reset-config.sh
source "$SCRIPT_DIR/phases/reset-config.sh" || return $?
# shellcheck source=tests/os/phases/reset-slot.sh
source "$SCRIPT_DIR/phases/reset-slot.sh" || return $?
# shellcheck source=tests/os/coordinator-setup-again-leg.sh
source "$SCRIPT_DIR/coordinator-setup-again-leg.sh" || return $?
_phase_reset_body() {
    info "phase: reset (factory-reset ESP marker + wedged-/data recovery — opt-in, destructive)"
    local img token tries jar scode names deadline handoff reset_user reset_pass

    info "provisioning the guest that legs 0 and 1 both run against"
    img=$(_build_image v1) || {
        bad "image build failed (/tmp/os-fault-build.log)"
        return
    }
    _vm_boot_disk "$img" && _wait_ssh 240 || {
        bad "guest never answered SSH (ip: ${ip:-none})"
        return
    }
    ok "image boots ($ip)"

    token="" tries=0
    while [ -z "$token" ] && [ "$tries" -lt 40 ]; do
        token=$(tr -d '\r' <"$SERIAL" | grep -oE 'pit-[A-Z0-9]{6}' | tail -1)
        [ -n "$token" ] || sleep 3
        tries=$((tries + 1))
    done
    [ -n "$token" ] || {
        bad "no one-time token ever appeared on the console"
        return
    }
    _wait_setup_page 120 || {
        bad "wizard gate never served"
        return
    }

    jar=$(mktemp)
    curl -fsSk -c "$jar" -d "token=$token" "https://$ip/auth" -o /dev/null 2>/dev/null &&
        grep -q "wizard_session" "$jar" || {
        bad "token was not accepted"
        rm -f "$jar"
        return
    }
    scode=$(curl -sSk -b "$jar" --data "monero_wallet=$HARNESS_WALLET&tari_wallet=$HARNESS_TARI&tari_mode=local&pool=nano&stratum_password=true" \
        "https://$ip/submit" -o /dev/null -w '%{http_code}' 2>/dev/null)
    [ "$scode" = "200" ] || {
        bad "config submit did not return 200 (got ${scode:-none})"
        rm -f "$jar"
        return
    }
    tries=0
    while [ "$tries" -lt 24 ]; do
        handoff=$(curl -fsSk -b "$jar" -m 5 --max-filesize 1048576 "https://$ip/api/handoff" 2>/dev/null) || handoff=""
        printf '%s' "$handoff" | jq -e '.password | type == "string" and length > 0' >/dev/null 2>&1 && break
        sleep 5
        tries=$((tries + 1))
    done
    [ "$tries" -lt 24 ] || {
        bad "no credentials handoff appeared on the page"
        rm -f "$jar"
        return
    }
    reset_user=$(printf '%s' "$handoff" | jq -er '.username | select(length > 0)') &&
        reset_pass=$(printf '%s' "$handoff" | jq -er '.password | select(length > 0)') || {
        bad "initial coordinator card did not carry a login"
        rm -f "$jar"
        return
    }
    scode=$(curl -sSk -b "$jar" -m 20 -X POST "https://$ip/handoff-ack" -o /dev/null -w '%{http_code}' 2>/dev/null)
    [ "$scode" = 200 ] || {
        bad "initial coordinator handoff acknowledgement failed"
        rm -f "$jar"
        return
    }
    rm -f "$jar"
    ok "config submitted and provisioning released"

    if ! _ssh "for i in \$(seq 120); do [ -f /data/pithead/config.json ] && exit 0; sleep 2; done; exit 1"; then
        bad "the submitted config never became /data/pithead/config.json"
        return
    fi
    ok "provisioned: config installed by the host"

    names="" deadline=$(($(date +%s) + 1500))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        names=$(SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh "podman ps --format '{{.Names}}'" 2>/dev/null | tr '\n' ' ')
        case "$names" in
        *dashboard*caddy* | *caddy*dashboard*) break ;;
        esac
        sleep 15
    done
    case "$names" in
    *dashboard*caddy* | *caddy*dashboard*)
        ok "stack containers are running ahead of the reset ($names)"
        ;;
    *)
        bad "stack never came up before the reset — running: '${names:-none}'"
        stack_never_up_evidence # #2043: the guest is recycled next, so ask it now
        return
        ;;
    esac
    # A listed stack is not a finished provisioning: `up` may still wait on tor's healthcheck and hold the mutation lock (#1945, #2648, #2661).
    if provisioning_settled 900 && ! provisioning_setup_failed; then
        ok "provisioning finished before the day-two legs ($(provisioning_state))"
    else
        bad "provisioning never finished, or its setup failed; the day-two legs cannot run ($(provisioning_state))"
        return
    fi

    if _ssh 'cd /data/pithead && bash -s' <"$SCRIPT_DIR/../integration/lib/restore-dashboard-guest.sh"; then
        ok "CLI restore refreshes dashboard configuration and running energy cost (#3432)"
    else
        bad "CLI restore leaves dashboard configuration or running energy cost stale (#3432)"
        return
    fi

    phase_coordinator_setup_again "$reset_user" "$reset_pass" || return

    if _phase_reset_config; then
        _rc3591_dump "after leg 0"
        _phase_reset_slot || return
    else
        it_skip_leg reset-slot "leg 0 did not finish" missing
        return
    fi
    _rc3591_dump "before factory-reset leg"
    rc3591_dumped=1

    # ---- leg 1: factory-reset must wipe /data and return a FRESH machine to the wizard ----
    info "leg 1 — factory-reset must wipe /data and return a FRESH machine to the wizard"
    # Baseline, captured on the machine ABOUT to be wiped.
    local id_before fp_before images_before
    id_before=$(_ssh cat /etc/machine-id)
    fp_before=$(_ssh ssh-keygen -lf /data/ssh/ssh_host_ed25519_key 2>/dev/null | awk '{print $2}')
    images_before=$(_ssh "podman images --format '{{.Repository}}'" 2>/dev/null | tr '\n' ' ')
    if [ -n "$id_before" ] && [ -n "$fp_before" ] && printf '%s' "$images_before" | grep -q dashboard; then
        ok "pre-reset baseline: machine-id $id_before, host-key $fp_before, images present ($images_before)"
    else
        bad "could not capture a full pre-reset baseline (id: ${id_before:-none}, fp: ${fp_before:-none}, images: ${images_before:-none})"
        return
    fi

    # The real command an operator runs — not a reimplementation of it (factory_reset() in
    # `pithead`). It arms the ESP marker and reboots; the ssh connection drops with the reboot.
    if _reboot_wait "cd /data/pithead && ./pithead factory-reset -y" 300; then
        ok "guest returned after the factory-reset reboot"
    else
        bad "guest never returned after factory-reset — BRICKED"
        return
    fi

    if _wait_setup_page 120; then
        ok "machine comes back UNPROVISIONED — the wizard token gate serves again"
    else
        bad "no wizard gate after factory-reset — the machine did not return to first-boot"
    fi
    if _ssh "test -f /data/pithead/config.json"; then
        bad "the provisioned config.json survived factory-reset"
    else
        ok "the provisioned config is gone"
    fi
    # #1092: a post-boot `test -d` here is true by construction, not a check of the reseed. The overlay/var +
    # var-work upperdirs cannot be observed missing at this point — with no `nofail` on that fstab line
    # (os/rauc/populate-slot.sh), a missing upperdir fails local-fs.target on this read-only root and the box
    # never answers SSH, so the leg would already have bailed above at "guest never returned after
    # factory-reset — BRICKED". And /data/pithead is recreated by pithead-sync's own `mkdir -p` on every boot
    # (os/overlay/pithead-sync) whether or not repart seeded it, so its presence here proves the sync script
    # ran, not that the seed worked. The seeding mechanism itself — systemd-repart's MakeDirectories= for all
    # three dirs — is asserted statically against the built image in tests/os/verify-image.sh, the one place
    # that can actually observe a dropped entry. What THIS leg proves is the pair above: the reformat+reboot
    # cycle didn't brick, and it landed back at an unprovisioned wizard. The dashboard image is BAKED into the
    # OS image (the wizard archive) and legitimately reloaded onto the fresh store by the post-reset wizard
    # boot — its presence proves nothing. The wipe probe is an image that only ever arrives by PULL at
    # provision time: monerod.
    local images_after
    images_after=$(_ssh "podman images --format '{{.Repository}}'" 2>/dev/null | tr '\n' ' ')
    if printf '%s' "$images_after" | grep -q monero; then
        bad "the OLD container store survived factory-reset (still has: $images_after)"
    else
        ok "container store was recreated — no pulled stack images survive the wipe (podman images: ${images_after:-none})"
    fi

    # The reset-tier rule (os/overlay/pithead-data-reset): /data/ssh and /data/pithead/machine-id
    # are deliberately NOT reseeded, so both regenerate — a handed-over box keeps nothing OF THE
    # OWNER'S. A bare inequality already caught one real bug (a dbus-baked machine-id shared by
    # every image, fixed in the rootfs Dockerfile) but cannot pass HERE even when the product is
    # right: with that bake gone, systemd's next first-boot source inside a VM is the DMI product
    # UUID (machine-id(5) — VM-only; real hardware falls through to random), and this leg reboots
    # ONE VM, so the "fresh" id is deterministically the same. The honest assert: the regenerated
    # id is the PLATFORM's (DMI-derived — machine identity, like a serial number) or it changed
    # (the real-hardware shape). Only an id that is neither proves owner state carried over.
    local id_after fp_after dmi_id
    id_after=$(_ssh cat /etc/machine-id)
    fp_after=$(_ssh ssh-keygen -lf /data/ssh/ssh_host_ed25519_key 2>/dev/null | awk '{print $2}')
    dmi_id=$(_ssh "cat /sys/class/dmi/id/product_uuid 2>/dev/null" | tr -d '-' | tr 'A-F' 'a-f')
    if [ -n "$id_after" ] && { [ "$id_after" != "$id_before" ] || [ "$id_after" = "$dmi_id" ]; }; then
        ok "machine-id regenerated from the platform after factory-reset ($id_after${dmi_id:+, matches DMI})"
    else
        bad "machine-id survived factory-reset (before: $id_before, after: ${id_after:-none}, dmi: ${dmi_id:-none}) — the old owner's identity carried over"
    fi
    if [ -n "$fp_after" ] && [ "$fp_after" != "$fp_before" ]; then
        ok "SSH host-key fingerprint is FRESH after factory-reset ($fp_before -> $fp_after)"
    else
        bad "SSH host-key fingerprint survived factory-reset (before: $fp_before, after: ${fp_after:-none})"
    fi

    # ---- one-shot wipe marker (#1208): the note just recorded surfaces once, then stays silent ---
    info "leg 1 continued — the factory-reset just recorded must surface exactly once"
    # The wizard that just served the setup page above (the factory-reset leg's own
    # _wait_setup_page, not leg 0's) is the FIRST surfacing:
    # stage_wizard_spool ran as part of that very boot and called publish_data_wipe_note, which
    # reads and consumes the one-shot marker record_wipe armed during the reset. This is a
    # deliberate factory-reset (the operator asked for it via `pithead factory-reset -y`), so
    # recovery is false — informational, never a WARN — but it is still a real note that must be
    # shown exactly once.
    local wiped_json
    wiped_json=$(_ssh "cat /data/pithead/data/firstboot/data-wiped.json 2>/dev/null")
    if printf '%s' "$wiped_json" | grep -q '"reason":"factory-reset requested"' &&
        printf '%s' "$wiped_json" | grep -q '"recovery":false'; then
        ok "the wizard's spool carried the factory-reset note (recovery:false) — the first surfacing happened"
    else
        bad "the wizard's spool did not carry the factory-reset note after the wipe ($wiped_json)"
    fi
    if _ssh "test -f /boot/efi/pithead-data-wiped.pending" 2>/dev/null; then
        bad "the one-shot marker is still armed after the wizard already surfaced the note — it will re-surface forever (#1208)"
    else
        ok "the one-shot marker was consumed by the first surfacing"
    fi
    # A same-boot re-run of doctor still shows it: the marker is spent, but the tmpfs cache that
    # answers repeat reads within one boot session has not been cleared yet (only a reboot clears
    # it) — an operator running doctor twice in one sitting should see consistent output, not have
    # it flicker to silence mid-session. leg 2 below reboots the guest for real, which is where
    # this note finally goes silent for good — checked at the end of that leg.
    local doctor_out
    doctor_out=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman ./pithead doctor 2>&1" 2>/dev/null)
    if printf '%s' "$doctor_out" | grep -q "Data reset:"; then
        ok "doctor still shows the note within the SAME boot — consistent, not flickering silent mid-session"
    else
        bad "doctor went silent within the SAME boot the wizard just surfaced the note in — the cache is not surviving the subshell it must run in (#1208)"
    fi

    # ---- leg 2: a wedged /data must be REPAIRED, not erased --------------------------------
    info "leg 2 — a corrupt data-partition superblock must be repaired, with /data still there afterwards"
    # A sentinel standing in for what /data actually holds: the wallets, the Tor onion private keys,
    # the dashboard database and both synced chains. Until #1062 this leg asked only whether the box
    # came back to the wizard, which a full reformat satisfies — so a green battery certified the
    # data loss (#1087). The question is not "did it boot", it is "is the irreplaceable thing still
    # there". A reformat cannot pass this.
    _ssh "mkdir -p /data/pithead && printf 'IRREPLACEABLE-KEY-MATERIAL\n' > /data/pithead/.battery-sentinel && sync" || {
        bad "could not plant the /data survival sentinel"
        return
    }
    # Leg 1's factory reset was a REAL wipe and correctly recorded one, so the note already exists
    # here. What leg 2 must not do is add to it: the count is the question, not the presence.
    local wipes_before
    wipes_before=$(_ssh "wc -l < /boot/efi/pithead-data-wiped 2>/dev/null" | tr -cd '0-9')
    [ -n "$wipes_before" ] || wipes_before=0
    _ssh "systemctl poweroff" 2>/dev/null || true
    tries=0
    while [ "$tries" -lt 60 ]; do
        [ "$(virsh domstate "$VM" 2>/dev/null)" = "shut off" ] && break
        sleep 5
        tries=$((tries + 1))
    done
    [ "$(virsh domstate "$VM" 2>/dev/null)" = "shut off" ] || {
        bad "guest never powered off cleanly before corrupting the data partition"
        return
    }

    # Corrupt the ext4 magic (2 bytes at offset 1080 — the 1024-byte superblock plus s_magic at
    # 0x38) on partition 4, the fixed data slot pithead-data-reset itself derives by number. Done
    # from the HOST against the powered-off disk, via a loop device with partition scanning:
    # dd'ing a MOUNTED filesystem's superblock risks the live kernel writing the correct bytes
    # straight back before the corruption is ever read at the next mount.
    local loopdev
    loopdev=$(losetup -f) || {
        bad "no free loop device to corrupt the data partition"
        return
    }
    if losetup -P "$loopdev" "$DISK"; then
        have udevadm && udevadm settle 2>/dev/null
        sleep 1
        if [ -b "${loopdev}p4" ] &&
            dd if=/dev/zero of="${loopdev}p4" bs=1 seek=1080 count=2 conv=notrunc >/dev/null 2>&1; then
            ok "corrupted the ext4 magic on the data partition (${loopdev}p4)"
        else
            bad "could not corrupt ${loopdev}p4 (partition node missing or dd failed)"
            losetup -d "$loopdev" 2>/dev/null || true
            return
        fi
    else
        bad "losetup -P failed to attach $DISK"
        return
    fi
    losetup -d "$loopdev" 2>/dev/null || true

    virsh start "$VM" >/dev/null 2>&1 || {
        bad "guest would not start after the corruption"
        return
    }
    if _wait_ssh 300; then
        ok "guest survived a wedged /data — no brick"
    else
        bad "BRICKED — no boot after a corrupt data-partition superblock (disqualifying)"
        return
    fi
    if _wait_setup_page 120; then
        ok "the box came back usable after the corrupt superblock"
    else
        bad "no wizard gate after the wedged-/data recovery — the box did not come back usable"
    fi
    # The assertion that a reformat cannot satisfy: `fsck -p` refuses a corrupt primary superblock,
    # so before #1062 this partition was handed to mkfs.ext4 -F and the sentinel died with it.
    if [ "$(_ssh "cat /data/pithead/.battery-sentinel 2>/dev/null" | tr -d '\r')" = "IRREPLACEABLE-KEY-MATERIAL" ]; then
        ok "/data SURVIVED the corrupt superblock — it was repaired, not erased (#1062)"
    else
        bad "DATA LOSS — /data was reinitialized rather than repaired; a real box loses its wallets and onion keys here (#1062)"
    fi
    # And the wipe log must not have grown: a repair is not a wipe, and evidence that cries wolf
    # is worse than none — the operator would restore from backup over a machine that kept its data.
    local wipes_after
    wipes_after=$(_ssh "wc -l < /boot/efi/pithead-data-wiped 2>/dev/null" | tr -cd '0-9')
    [ -n "$wipes_after" ] || wipes_after=0
    if [ "$wipes_after" = "$wipes_before" ]; then
        ok "the ESP wipe log did not grow ($wipes_before line(s), from leg 1's real factory reset) — a repair is not recorded as a wipe"
    else
        bad "a repaired /data recorded a wipe on the ESP ($wipes_before -> $wipes_after) — the evidence would cry wolf"
    fi
    # Leg 1's own wipe SHOULD be in there: the recording path is real, not dead code.
    if [ "$wipes_before" -gt 0 ] 2>/dev/null; then
        ok "leg 1's factory reset was recorded on the ESP ($wipes_before line(s))"
    else
        bad "leg 1 reformatted /data and left no record on the ESP — a wiped machine is indistinguishable from a fresh one (#1062)"
    fi

    # ---- one-shot wipe marker, the other half (#1208): a NEW boot finally goes silent ----------
    # The corrupt-superblock recovery above powered the guest off and back on for real — tmpfs is
    # cleared, so the same-boot cache from leg 1 is gone. The .pending marker stayed consumed
    # (leg 2 repaired /data rather than wiping it, so nothing re-armed it). This boot never ran
    # doctor or the wizard yet, so this is the FIRST read of a truly new boot: it must be silent.
    local doctor_out2
    doctor_out2=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman ./pithead doctor 2>&1" 2>/dev/null)
    if printf '%s' "$doctor_out2" | grep -q "Data reset:"; then
        bad "doctor still reports leg 1's factory-reset note on a genuinely NEW boot — it re-surfaces forever (#1208)"
    else
        ok "a genuinely new boot is silent — the historic wipe surfaced once and stays surfaced only within its own boot"
    fi
}

phase_reset() {
    local rc=0 rc3591_dumped=0
    _phase_reset_body || rc=$?
    [ "$rc3591_dumped" = 1 ] || _rc3591_dump "reset phase exit rc=$rc"
    return "$rc"
}
