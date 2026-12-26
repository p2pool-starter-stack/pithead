# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-update-leg.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-update-leg.sh"
# shellcheck source=tests/os/rigmedia-refusal-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-refusal-verdict.sh"

RIGMEDIA_FALLBACK_MARKER=vfail
RIGMEDIA_FALLBACK_START_DELAY=75

_rigmedia_fallback_bundle() {
    local version=$1 wt out cert key keyring stage rc
    resolve_signing_material 1 || return 1
    cert="$(cd "$(dirname "$RAUC_CERT")" && pwd -P)/$(basename "$RAUC_CERT")" || return 1
    key="$(cd "$(dirname "$RAUC_KEY")" && pwd -P)/$(basename "$RAUC_KEY")" || return 1
    keyring="$(cd "$(dirname "$RAUC_KEYRING")" && pwd -P)/$(basename "$RAUC_KEYRING")" || return 1
    mkdir -p "$HOST_SCRATCH" || return 1
    wt=$(mktemp -d "$HOST_SCRATCH/rigmedia-fallback.XXXXXX") || return 1
    out="$HOST_SCRATCH/os-rigmedia-fallback.raucb"
    stage="$wt.stage"
    {
        git archive HEAD | tar -x -C "$wt" &&
            printf '%s\n' "$version" >"$wt/VERSION" &&
            mkdir -p "$stage/etc/systemd/system/xmrig.service.d" &&
            printf '[Service]\nExecStartPre=/bin/sh -c "sleep %s; exit 1"\n' "$RIGMEDIA_FALLBACK_START_DELAY" >"$stage/etc/systemd/system/xmrig.service.d/pithead-test-break.conf" &&
            (
                cd "$wt" &&
                    PITHEAD_UPDATER=rauc PITHEAD_TEST_SSH_PUBKEY="$(cat "$KEY.pub")" PITHEAD_TEST_MARKER="$RIGMEDIA_FALLBACK_MARKER" \
                    PITHEAD_ROOTFS_TAG="pithead-os-rootfs-$RIGMEDIA_FALLBACK_MARKER" PITHEAD_OS_SYNTHETIC_COMPOSE=1 \
                    PITHEAD_OS_COMPOSE_FILE="$PWD/docker-compose.yml" os/build-image.sh &&
                    tar --append -f os/build/pithead-root.tar --owner=0 --group=0 --mode=0644 -C "$stage" \
                        etc/systemd/system/xmrig.service.d/pithead-test-break.conf &&
                    PITHEAD_STALE_TARBALL_OK=1 PITHEAD_RAUC_CERT="$cert" PITHEAD_RAUC_KEY="$key" PITHEAD_RAUC_KEYRING="$keyring" \
                        os/rauc/mkbundle.sh --dev
            ) &&
            cp "$wt/os/rauc/build/update.raucb" "$out"
    } >>"$HOST_SCRATCH/rigmedia-fallback-build.log" 2>&1
    rc=$?
    rm -rf "$wt" "$stage"
    docker rmi "pithead-os-rootfs-$RIGMEDIA_FALLBACK_MARKER" >/dev/null 2>&1 || true
    [ "$rc" = 0 ] || return 1
    printf '%s' "$out"
}

_rigmedia_fallback_snapshot() {
    _ssh 'bash -s' <<'EOS' | tr -d '\r'
f=/data/pithead/rig-update.json
jq -nc \
    --arg slot "$(sed -n 's/.*rauc\.slot=\([AB]\).*/\1/p' /proc/cmdline)" \
    --arg marker "$(cat /etc/pithead-test-marker 2>/dev/null)" \
    --arg state "$(jq -r '.state // ""' "$f" 2>/dev/null)" \
    --arg from "$(jq -r '.from // ""' "$f" 2>/dev/null)" \
    --arg to "$(jq -r '.to // ""' "$f" 2>/dev/null)" \
    --arg reason "$(jq -r '.reason // ""' "$f" 2>/dev/null)" \
    --argjson staged "$(ls /data/pithead/data/os-update/pithead-os-* 2>/dev/null | wc -l)" \
    '{slot: $slot, marker: $marker, state: $state, from: $from, to: $to, reason: $reason, staged: $staged}'
EOS
}

_rigmedia_fallback_wait_settled() {
    local n=0
    while [ "$n" -lt 30 ]; do
        [ "$(_rigmedia_update_state)" = "rolled_back" ] && return 0
        sleep 5
        n=$((n + 1))
    done
    return 1
}

_rigmedia_fallback_wait_back() {
    local deadline=$(($(date +%s) + $2)) cmd boot
    while [ "$(date +%s)" -lt "$deadline" ]; do
        boot=$(SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _boot_id) || boot=""
        if [ -n "$boot" ] && [ "$boot" != "$3" ]; then
            cmd=$(SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _rigmedia_update_cmdline)
            [ "$(rigmedia_update_slot "$cmd" 2>/dev/null)" = "$1" ] && return 0
        fi
        sleep 10
    done
    return 1
}

rigmedia_fallback_leg() {
    local target=$1 rc running to bundle host_addr slot_before slot_new marker_before boot_before boot_new out grubenv snap other
    info "rigmedia fallback leg — a bundle whose miner never starts leaves its slot uncommitted and the stick rig returns to the old slot"
    RIGMEDIA_UPDATE_PID="" RIGMEDIA_UPDATE_SRV="" RIGMEDIA_UPDATE_VERSION=""
    running=$(_ssh 'cat /data/pithead/VERSION' 2>/dev/null | tr -d '\r\n')
    to=$(rigmedia_bump_version "$running") || {
        _rigmedia_update_abort "$target" "rigmedia fallback leg: cannot stamp a bundle newer than the running version '$running'"
        return
    }
    if ! bundle=$(_rigmedia_fallback_bundle "$to"); then
        bundle_build_evidence
        tail -n 20 "$HOST_SCRATCH/rigmedia-fallback-build.log" >&2 || true
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the miner-breaking v$to bundle build failed — read $HOST_SCRATCH/rigmedia-fallback-build.log"
        return
    fi
    host_addr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -n "$host_addr" ] || host_addr="192.168.122.1"
    _rigmedia_update_publish "$bundle" "$host_addr" "v$to"
    rc=$?
    rm -f "$bundle"
    case "$rc" in
    0) ;;
    2)
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the bench release server never answered on :$RIGMEDIA_UPDATE_PORT — this is the harness, not the product"
        return
        ;;
    *)
        _rigmedia_update_abort "$target" "rigmedia fallback leg: could not stage the release seam"
        return
        ;;
    esac
    slot_before=$(rigmedia_update_slot "$(_rigmedia_update_cmdline)") || {
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the stick rig reports no rauc.slot on its command line"
        return
    }
    marker_before=$(_ssh cat /etc/pithead-test-marker 2>/dev/null | tr -d '\r\n')
    boot_before=$(_boot_id) || {
        _rigmedia_update_abort "$target" "rigmedia fallback leg: could not read the boot id before the install reboot"
        return
    }
    out=$(_ssh "cd /data/pithead && ./pithead rig-update install 2>&1") || true
    if ! _wait_new_boot "$boot_before" 420; then
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the stick rig never rebooted after rig-update wrote the spare slot (install said: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        return
    fi
    boot_new=$(_boot_id) || boot_new=""
    slot_new=$(rigmedia_update_slot "$(_rigmedia_update_cmdline)" 2>/dev/null)
    if [ -z "$slot_new" ] || [ "$slot_new" = "$slot_before" ]; then
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the install reboot did not boot the spare slot (before: $slot_before, after: ${slot_new:-unknown})"
        return
    fi
    ok "the stick rig booted the spare slot $slot_new to try the new bundle"
    [ "$(_ssh cat /etc/pithead-test-marker 2>/dev/null | tr -d '\r\n')" = "$RIGMEDIA_FALLBACK_MARKER" ] &&
        ok "the spare slot carries the miner-breaking payload (marker $RIGMEDIA_FALLBACK_MARKER)" ||
        bad "the spare slot is not the miner-breaking payload"
    if _ssh 'systemctl is-active --quiet xmrig'; then
        bad "the miner is active on the miner-breaking slot — the payload did not break it"
    else
        ok "the miner is not active on the new slot"
    fi
    if _rigmedia_fallback_wait_back "$slot_before" 1800 "$boot_new"; then
        ok "the bootloader returned the stick rig to slot $slot_before by itself"
        _rigmedia_update_fixtures_clean
    else
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the stick rig never came back on slot $slot_before within 30 minutes of the failed boot"
        return
    fi
    _rig_mining_up 24 && ok "the stick rig mines again on slot $slot_before" ||
        bad "the stick rig is not mining after the fallback"
    _rigmedia_fallback_wait_settled && ok "the boot settled rig-update.json as rolled_back" ||
        bad "rig-update.json never settled as rolled_back (state: $(_rigmedia_update_state))"
    snap=$(_rigmedia_fallback_snapshot)
    if rigmedia_fallback_verdict "$slot_before" "$marker_before" "$running" "$to" "$snap"; then
        ok "rolled_back records from $running to $to with a reason, on slot $slot_before, old marker back, no bundle staged"
    else
        bad "the rolled_back verdict is not what the contract says: $(printf '%s' "$snap" | cut -c1-240)"
    fi
    other=$([ "$slot_before" = A ] && echo B || echo A)
    grubenv=$(_ssh 'grub-editenv /boot/efi/grub/grubenv list' 2>/dev/null | tr -d '\r')
    rigmedia_slot_bad "$grubenv" "$other" &&
        ok "the failed slot $other is marked bad (${other}_OK=0)" ||
        bad "the failed slot $other is not marked bad: ${grubenv//$'\n'/ }"
    _rigmedia_update_wait_committed "$slot_before" &&
        ok "slot $slot_before stays committed" || bad "slot $slot_before lost its commit"

    _reboot_wait reboot 300 || {
        _rigmedia_update_abort "$target" "rigmedia fallback leg: the stick rig never returned from the reboot after the fallback"
        return
    }
    case "$(_rigmedia_update_cmdline)" in
    *"rauc.slot=$slot_before"*) ok "the next boot stays on slot $slot_before, not the failed slot" ;;
    *) bad "the next boot left slot $slot_before for the failed slot" ;;
    esac
    _rig_mining_up 24 && ok "the stick rig mines unaided after the reboot" ||
        bad "the stick rig did not mine after the reboot"
    [ "$(_rigmedia_update_state)" = "rolled_back" ] &&
        ok "the rolled_back verdict survives the reboot" ||
        bad "rig-update.json lost the rolled_back verdict (state: $(_rigmedia_update_state))"
}
