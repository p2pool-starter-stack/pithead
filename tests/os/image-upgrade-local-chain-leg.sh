#!/usr/bin/env bash

LOCAL_CHAIN_LEG_NAME="local chain continuity across the image upgrade (#2225)"

_local_chain_root_usable() {
    local root="${PITHEAD_OS_LOCAL_CHAIN_ROOT:-}"
    [[ "$root" == /* ]] && [[ "$root" =~ ^[A-Za-z0-9/._-]+$ ]] && [ -d "$root" ] && [ ! -L "$root" ] &&
        [ -f "$root/chain.img" ] && [ ! -L "$root/chain.img" ] && [ -r "$root/chain.img" ] &&
        [ -d "$root/copies" ] && [ ! -L "$root/copies" ] && [ -w "$root/copies" ]
}

local_chain_copy_cleanup() {
    [ -n "${LOCAL_CHAIN_COPY:-}" ] || return 0
    rm -f -- "$LOCAL_CHAIN_COPY" || return 1
    LOCAL_CHAIN_COPY=""
}

_local_chain_sweep_stale() {
    find "$PITHEAD_OS_LOCAL_CHAIN_ROOT/copies" -maxdepth 1 -type f -name 'gate-*.img' -mmin +720 -delete
}

_local_chain_source_stat() {
    stat -c '%s %Y %i' -- "${PITHEAD_OS_LOCAL_CHAIN_ROOT}/chain.img"
}

_local_chain_attach() {
    local copy="$1" xml="$HOST_SCRATCH/local-chain-disk.xml"
    mkdir -p "$HOST_SCRATCH"
    cat >"$xml" <<EOF
<disk type='file' device='disk'>
  <driver name='qemu' type='raw'/>
  <source file='$copy'/>
  <target dev='vdz' bus='virtio'/>
  <serial>pithead-chain</serial>
</disk>
EOF
    virsh attach-device "$VM" "$xml" --config --live >/dev/null 2>&1
}

_local_chain_detach() {
    local xml="$HOST_SCRATCH/local-chain-disk.xml"
    [ -f "$xml" ] || return 0
    virsh detach-device "$VM" "$xml" --config --live >/dev/null 2>&1
}

_local_chain_stage_guest() {
    _ssh 'install -d -m 0700 /run/pithead-image-upgrade && : >/run/pithead-image-upgrade/local-chain' || return 1
    scp -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
        tests/os/local-chain-continuity.sh "root@$ip:/run/pithead-image-upgrade/" || return 1
}

_local_chain_read_results() {
    local line name value seen="" payload
    payload="$(_ssh 'cat /run/pithead-image-upgrade/local-chain-result' 2>/dev/null)" || return 1
    while IFS= read -r line; do
        name="${line%%=*}" value="${line#*=}"
        case "$name" in sentinel | lmdb | resync | rollback) ;; *) return 1 ;; esac
        case "$value" in pass | fail) ;; *) return 1 ;; esac
        case " $seen " in *" $name "*) return 1 ;; esac
        seen+="${seen:+ }$name"
        printf '%s\n' "$line"
    done <<<"$payload"
    [ "$seen" = "sentinel lmdb resync rollback" ]
}

_local_chain_report() {
    local results="$1" name value label
    while IFS='=' read -r name value; do
        case "$name" in
        sentinel) label="chain-data sentinel unchanged after the upgrade (#2225)" ;;
        lmdb) label="LMDB directory intact after the upgrade, data.mdb present with the same files (#2225)" ;;
        resync) label="no resync: data.mdb did not shrink and the gate's Monero height-prefix assertions passed (#2225)" ;;
        rollback) label="rollback net: a forced corruption of the stopped chain directory was restored to the exact pre-upgrade state (#2225)" ;;
        esac
        if [ "$value" = pass ]; then ok "$label"; else bad "$label"; fi
    done <<<"$results"
}

image_upgrade_local_chain_skip_unset() {
    [ -z "${PITHEAD_OS_LOCAL_CHAIN_ROOT:-}" ] || return 0
    it_skip_leg "$LOCAL_CHAIN_LEG_NAME" "PITHEAD_OS_LOCAL_CHAIN_ROOT is not set on this bench; the prepared copy-on-write chain root does not exist here" by-design
}

image_upgrade_local_chain_leg() {
    local copy="" head rc=0 results="" source_before source_after ip="" guest_failure=""
    [ -n "${PITHEAD_OS_LOCAL_CHAIN_ROOT:-}" ] || return 0
    info "image-upgrade local chain continuity (#2225)"
    _local_chain_root_usable || {
        bad "PITHEAD_OS_LOCAL_CHAIN_ROOT is not a directory holding chain.img and a writable copies directory (#2225)"
        return
    }
    _local_chain_sweep_stale || info "stale chain clones in the copies directory could not be swept (#2225)"
    head="$(git rev-parse HEAD)"
    source_before="$(_local_chain_source_stat)"
    copy="$PITHEAD_OS_LOCAL_CHAIN_ROOT/copies/gate-$$-$RANDOM.img"
    LOCAL_CHAIN_COPY="$copy"
    cp --reflink=always -- "$PITHEAD_OS_LOCAL_CHAIN_ROOT/chain.img" "$copy" || {
        local_chain_copy_cleanup
        bad "the gate root could not be cloned with copy-on-write (#2225)"
        return
    }
    ok "disposable copy-on-write clone of the gate root created (#2225)"
    if _vm_boot_disk "$IMAGE" && _wait_ssh 900 && _local_chain_attach "$copy" &&
        _image_upgrade_stage_guest && _local_chain_stage_guest; then
        _ssh "bash /run/pithead-image-upgrade/image-upgrade-guest.sh $head" | os_redact_addr_lines
        rc=${PIPESTATUS[0]}
        results="$(_local_chain_read_results || true)"
        [ "$rc" -eq 0 ] || guest_failure="$(_image_upgrade_read_guest_failure || true)"
    else
        rc=1
    fi
    _image_upgrade_clear_guest_inputs >/dev/null 2>&1 || true
    _local_chain_detach || bad "the chain clone could not be detached from the guest (#2225)"
    local_chain_copy_cleanup || bad "the chain clone could not be removed (#2225)"
    source_after="$(_local_chain_source_stat)"
    if [ "$source_before" = "$source_after" ]; then
        ok "the source gate root was not modified (#2225)"
    else
        bad "the source gate root changed during the run (#2225)"
    fi
    if [ -n "$results" ]; then
        _local_chain_report "$results"
    else
        bad "local chain guest run produced no verified results (exit $rc) (#2225)"
    fi
    [ "$rc" -eq 0 ] || bad "local chain upgrade gate failed in the guest (${guest_failure:-stage=unattributed exit=$rc}) (#2225)"
}
