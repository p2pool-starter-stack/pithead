# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034

rig_small_guest_leg() {
    local img="$1" rc=0 failed_before="$FAIL"
    local saved_serial="$SERIAL" saved_ip="$ip"
    RIG_MAIN_GUEST=("$VM" "$DISK" "$SERIAL")
    VM="$VM-small" DISK="${DISK%.img}-small.img" SERIAL="${SERIAL%.log}-small.log" ip=""
    trap '_rig_small_guest_teardown; cleanup' EXIT
    _rig_small_guest_run "$img" || rc=1
    if [ "$FAIL" -gt "$failed_before" ] && [ -s "$SERIAL" ]; then
        printf '\n===== 2 GiB rig guest console =====\n' >>"$saved_serial"
        cat "$SERIAL" >>"$saved_serial"
        info "small guest console tail: $(tr -d '\r' <"$SERIAL" | grep -v '^$' | tail -15 | tr '\n' ' ' | tail -c 900)"
    fi
    _rig_small_guest_teardown
    trap cleanup EXIT
    ip="$saved_ip"
    return "$rc"
}

_rig_small_guest_teardown() {
    if vm_destroy_or_refuse; then
        rm -f "$DISK" "$SERIAL"
    else
        info "small-guest teardown refused: the guest survived - disk and serial log kept for inspection"
    fi
    VM="${RIG_MAIN_GUEST[0]}" DISK="${RIG_MAIN_GUEST[1]}" SERIAL="${RIG_MAIN_GUEST[2]}"
}

_rig_small_guest_boot() {
    local img="$1" vierr
    vm_destroy_or_refuse || return 1
    cp "$img" "$DISK" || {
        bad "could not copy the image for the 2 GiB rig guest"
        return 1
    }
    qemu-img resize "$DISK" 40G >/dev/null 2>&1 || true
    : >"$SERIAL" && chmod 600 "$SERIAL"
    PITHEAD_KVM_MIN_AVAIL_MB=6144 kvm_preflight || return 1
    vierr=$(virt-install --name "$VM" --memory 2048 --vcpus 1 --cpu host-passthrough \
        --osinfo debian12 \
        --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=no \
        --import --disk "path=$DISK,format=raw,bus=virtio" \
        --network network=default,model=virtio --graphics none \
        --serial "file,path=$SERIAL" --noautoconsole 2>&1) || {
        bad "virt-install could not define the 2 GiB, 1 vCPU rig guest: $(printf '%s' "$vierr" | tail -3 | tr '\n' ' ' | cut -c1-300)"
        return 1
    }
    _wait_dhcp_ip 360 || {
        bad "the 2 GiB guest never took a DHCP lease (domstate: $(virsh domstate "$VM" 2>&1 | tr '\n' ' ' | cut -c1-120))"
        return 1
    }
    _wait_ssh 600 || {
        bad "the 2 GiB guest booted but its SSH never came up ($(_ssh_unreachable_reason "$ip"))"
        return 1
    }
}

_rig_small_guest_unit_line() {
    local since="$1" want='rig role: the baked hugepage reservation is released' line
    line=$(_ssh "journalctl -u pithead-hugepages -b --no-pager -o cat | grep -m1 '$want'" 2>/dev/null | tr -d '\r')
    [ -n "$line" ] || line=$(tail -c "+$((since + 1))" "$SERIAL" | tr -d '\r' | grep -am1 "$want")
    printf '%s' "$line"
}

_rig_small_guest_pool_row() {
    local pool pages=139
    pool=$(_ssh 'cat /proc/sys/vm/nr_hugepages' 2>/dev/null | tr -d '\r\n ')
    case "$pool" in
    '' | *[!0-9]*) bad "#4010: the rig's hugepage pool could not be read" ;;
    0) bad "#4010: the miner is up but RigForge reserved no hugepages for it" ;;
    *)
        [ "$pool" -le "$pages" ] &&
            ok "#4010: with the miner up, the 2 GiB rig's hugepage pool is light mode's and no more: $pool of at most $pages pages" ||
            bad "#4010: with the miner up, the 2 GiB rig's hugepage pool is $pool pages; light mode needs at most $pages and the rest is taken from the OS"
        ;;
    esac
}

_rig_small_guest_same_boot() {
    local before="$1" now
    _wait_ssh 300 || true
    now=$(_boot_id) || now=""
    if [ -n "$before" ] && [ "$now" = "$before" ]; then
        ok "#4010: the 2 GiB rig stayed on one boot through the whole mining measurement"
        return 0
    fi
    bad "#4010: the 2 GiB rig did not stay on one boot while it mined (boot id ${before:-unreadable} before, ${now:-unreadable} after)"
    return 1
}

_rig_small_guest_run() {
    local img="$1" token="" tries=0 jar body scode sysfile after mounts unitlog
    local mode rtok light hr cls summ bench="" bline="" hrsrc="sister feed" ptries=0 oom rtries=0 htries card="" ctries=0 arc=0 since=0 boot="" buses="" avail=""
    local lightre='not enough memory for RandomX dataset\|switching to slow mode\|light mode'
    local SSH_TIMEOUT=180
    info "small-guest leg (#4010) — the rig role on a 2 GiB, 1 vCPU machine: it must mine, not over-reserve"
    _rig_small_guest_boot "$img" || return 1
    ok "the appliance boots on 2 GiB and 1 vCPU ($ip)"
    while [ -z "$token" ] && [ "$tries" -lt 60 ]; do
        token=$(tr -d '\r' <"$SERIAL" | grep -oE 'pit-[A-Z0-9]{6}' | tail -1)
        [ -n "$token" ] || sleep 3
        tries=$((tries + 1))
    done
    [ -n "$token" ] || {
        bad "no one-time token printed on the 2 GiB guest's console"
        return 1
    }
    _wait_setup_page 240 || {
        bad "the 2 GiB guest never served the setup page"
        return 1
    }
    jar=$(mktemp)
    curl -fsSk -c "$jar" -d "token=$token" "https://$ip/auth" -o /dev/null 2>/dev/null || {
        bad "the token gate refused auth on the 2 GiB guest"
        rm -f "$jar"
        return 1
    }
    body="role=rig&rig_pool=127.0.0.1:22&rig_worker=kvm-rig-small"
    scode=$(curl -sSk -b "$jar" --data "$body" "https://$ip/submit" -o /dev/null -w '%{http_code}' 2>/dev/null)
    [ "$scode" = "200" ] || {
        bad "the rig submit did not return 200 on the 2 GiB guest (got ${scode:-none})"
        rm -f "$jar"
        return 1
    }
    ctries=0
    card=""
    while [ "$ctries" -lt 24 ]; do
        card=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/handoff" 2>/dev/null)
        case "$card" in *'"worker"'*) break ;; esac
        sleep 5
        ctries=$((ctries + 1))
    done
    case "$card" in
    *'"worker"'*) ok "the rig card appeared on the 2 GiB guest's page (worker + pool)" ;;
    *)
        bad "the rig submit was accepted but no card appeared — the wizard waits on an ack nobody posted"
        rm -f "$jar"
        return 1
        ;;
    esac
    case "$card" in
    *'"password"'*) bad "the rig card published a dashboard password — a rig serves no dashboard" ;;
    esac
    arc=0
    curl -sSk -b "$jar" -X POST "https://$ip/handoff-ack" -o /dev/null || arc=$?
    rm -f "$jar"
    while [ "$(_ssh 'cat /data/pithead/machine-role 2>/dev/null' | tr -d '\r\n')" != "rig" ] &&
        [ "$rtries" -lt 48 ]; do
        sleep 5
        rtries=$((rtries + 1))
    done
    [ "$(_ssh 'cat /data/pithead/machine-role 2>/dev/null' | tr -d '\r\n')" = "rig" ] || {
        bad "the 2 GiB guest never became a rig — no role marker within 240 s of the card ack (ack rc=$arc)"
        return 1
    }
    ok "the 2 GiB machine provisioned as a rig"
    _ssh 'test ! -e /run/pithead-hugepages-degraded' &&
        ok "no degraded-RAM marker on the first boot once the rig role lands, before any reboot" ||
        bad "the rig role landed but the coordinator's degraded marker is still there before the reboot"
    since=$(stat -c %s "$SERIAL")
    _reboot_wait reboot 600 || {
        bad "the 2 GiB rig guest never answered from a new boot after reboot (domstate: $(virsh domstate "$VM" 2>&1 | tr '\n' ' ' | cut -c1-120))"
        return 1
    }
    _wait_dhcp_ip 120 || true
    _wait_ssh 600 || {
        bad "the rebooted 2 GiB rig guest's SSH never came up ($(_ssh_unreachable_reason "$ip"))"
        return 1
    }
    boot=$(_boot_id) || boot=""
    htries=0
    while [ "$(_ssh 'systemctl is-active pithead-hugepages' 2>/dev/null | tr -d '\r\n')" = "activating" ] &&
        [ "$htries" -lt 40 ]; do
        sleep 5
        htries=$((htries + 1))
    done

    sysfile=$(_ssh 'tr -d "[:space:]" < /etc/sysctl.d/99-pithead-hugepages.conf 2>/dev/null' | tr -d '\r\n')
    [ "$sysfile" = "vm.nr_hugepages=3072" ] &&
        ok "the image still bakes the 3072-page default — the coordinator keeps its reservation" ||
        bad "the baked sysctl is not what the rootfs declares: '${sysfile:0:60}'"
    [ "$(_ssh 'cat /run/sysctl.d/99-zz-pithead-small-ram.conf' | tr -d '\r\n')" = "vm.nr_hugepages=0" ] &&
        ok "#4010: the small machine masks the baked reservation before systemd-sysctl applies it" ||
        bad "#4010: no early mask for the baked reservation — systemd-sysctl takes nearly all of a 2 GiB machine until /data mounts"
    htries=0
    until [ "$buses" = "active" ] || [ "$htries" -ge 12 ]; do
        [ "$htries" -eq 0 ] || sleep 5
        buses=$(_ssh 'systemctl is-active dbus avahi-daemon' | tr -d '\r' | sort -u)
        htries=$((htries + 1))
    done
    [ "$buses" = "active" ] &&
        ok "#4010: D-Bus and Avahi are up after the reboot — early boot had memory to start them" ||
        bad "#4010: D-Bus or Avahi is not up on the 2 GiB rig a minute after its boot: $(printf '%s' "$buses" | tr '\n' ' ')"
    [ "$(_ssh 'systemctl is-active pithead-hugepages' | tr -d '\r\n')" = "active" ] &&
        ok "pithead-hugepages ran and stayed active on the rig" ||
        bad "pithead-hugepages is '$(_ssh 'systemctl is-active pithead-hugepages' 2>/dev/null | tr -d '\r\n')' on the rig"
    after=$(_ssh 'systemctl show pithead-hugepages -p After --value' | tr -d '\r\n')
    case "$after" in
    *systemd-sysctl.service*)
        ok "the unit runs after systemd-sysctl — it corrects the baked sysctl, never the reverse"
        ;;
    *) bad "the unit does not come after systemd-sysctl: After=${after:-empty}" ;;
    esac
    mounts=$(_ssh 'systemctl show pithead-hugepages -p RequiresMountsFor --value' | tr -d '\r\n')
    [ -n "$mounts" ] || mounts=$(_ssh 'systemctl show pithead-hugepages -p RequiresMountsFor --value' | tr -d '\r\n')
    case "$mounts" in
    */data* | *data.mount*)
        ok "the unit waits for /data — it reads the role file rather than guessing at it (RequiresMountsFor=${mounts})"
        ;;
    *) bad "the unit does not wait for /data, so machine-role can be unreadable when it runs: RequiresMountsFor=${mounts:-empty}" ;;
    esac
    unitlog=$(_rig_small_guest_unit_line "$since")
    if [ -n "$unitlog" ]; then
        ok "the unit says what it did for the rig role: $(printf '%s' "$unitlog" | cut -c1-140)"
    else
        bad "the unit wrote no rig-role line in the journal or on the serial console — the rig branch never ran"
        info "  journal rows for the unit this boot: $(_ssh "journalctl -u pithead-hugepages -b --no-pager | tail -4" 2>/dev/null | tr '\n' ' ' | cut -c1-240)"
        info "  serial tail from this guest: $(tr -d '\r' <"$SERIAL" | grep -v '^$' | tail -2 | tr '\n' ' ' | cut -c1-240)"
    fi
    _ssh 'test ! -e /run/pithead-hugepages-degraded' &&
        ok "no degraded-RAM marker — a rig has no RAM floor to be under" ||
        bad "the rig carries the coordinator's degraded marker — it is not degraded, it has no floor"

    mode=$(_ssh "jq -r '.xmrig.randomx.mode // \"(not rendered)\"' /data/rigforge/config.json 2>/dev/null" | tr -d '\r')
    if _rig_mining_up 36; then
        ok "#4010: the rig xmrig unit is active and xmrig is running on 2 GiB and 1 vCPU — pool unanswered by design; light mode and hashrate are measured below"
        _rig_small_guest_pool_row
    else
        bad "#4010: the rig does not mine on 2 GiB (xmrig unit: $(_ssh 'systemctl is-active xmrig' 2>/dev/null | tr -d '\r\n'))"
        info "  rendered RandomX mode on this machine: ${mode:-unreadable}"
        info "  xmrig journal tail: $(_ssh 'journalctl -u xmrig -n 6 --no-pager -o cat' 2>/dev/null | tr '\n' ' ' | cut -c1-300)"
        oom=$(_ssh "journalctl -k -b --no-pager -o cat | grep -im1 -E 'out of memory|oom-kill'" 2>/dev/null | tr -d '\r' | cut -c1-160)
        [ -n "$oom" ] && info "  kernel: $oom"
        if _ssh "jq '.randomx.mode = \"auto\"' /data/rigforge/data/worker/xmrig/build/config.json >/tmp/rig-small-auto.json && mv /tmp/rig-small-auto.json /data/rigforge/data/worker/xmrig/build/config.json && systemctl restart xmrig"; then
            if _rig_mining_up 18; then
                info "  measurement: the same miner with mode auto on this 2 GiB guest mines where the rendered mode died"
            else
                info "  measurement: mode auto on this 2 GiB guest does not mine either — the failure is below the mode"
            fi
        else
            info "  measurement: could not stage the auto probe on this guest"
        fi
        return 1
    fi
    [ "$mode" = "auto" ] &&
        ok "#4010: the rig's render asks for RandomX mode auto — the machine picks the mode it can hold" ||
        bad "#4010: the rendered RandomX mode is '${mode:-unreadable}', not auto"
    light=$(_ssh "journalctl -u xmrig -b --no-pager -o cat | grep -im1 '$lightre'" 2>/dev/null | tr -d '\r')
    [ -n "$light" ] || light=$(_ssh "grep -him1 '$lightre' /data/rigforge/data/worker/xmrig/build/config.log /data/rigforge/data/worker/xmrig/*.log 2>/dev/null")
    rtok=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" | tr -d '\r')
    hr=0
    while [ "$hr" = "0" ] && [ "$ptries" -lt 6 ]; do
        sleep 10
        summ=$(_ssh "curl -s -m 5 -H \"Authorization: Bearer $rtok\" http://127.0.0.1:8081/1/summary" 2>/dev/null | tr -d '\r')
        hr=$(printf '%s' "$summ" | jq -r '[( (.hashrate.total? // ."hash-rate"? // [0]) | if type == "array" then (.[-1] // 0) else . end ), (.rigforge.tune.last_best_hs? // 0)] | max' 2>/dev/null)
        case "$hr" in '' | *[!0-9.]*) hr=0 ;; esac
        ptries=$((ptries + 1))
    done
    hrsrc="sister feed"
    if [ "$hr" = "0" ] || [ -z "$light" ]; then
        info "  a black-holed pool assigns no work, so the feed and any mode line stay silent — measuring the machine's own bench with the installed miner's RandomX settings"
        avail=$(_ssh "awk '/^MemAvailable:/{print int(\$2 / 1024)}' /proc/meminfo" | tr -cd '0-9')
        info "  memory left for the OS with the miner up: ${avail:-unreadable} MiB available"
        SSH_TIMEOUT=400
        bcmd='bx=$(readlink /proc/$(pgrep -x xmrig | head -1)/exe 2>/dev/null); [ -x "$bx" ] || bx=/data/rigforge/data/worker/xmrig/build/xmrig; timeout 100 systemctl stop xmrig; jq -c "{algo:\"randomx\",pools:[],randomx:(.randomx // {}),colors:false}" /data/rigforge/data/worker/xmrig/build/config.json >/tmp/pb4010.json; echo "bench-cfg $(cat /tmp/pb4010.json)"; echo "bench-bin $("$bx" --version 2>&1 | head -1)"; timeout 150 "$bx" -c /tmp/pb4010.json --bench=1M --print-time=10 </dev/null 2>&1 | cat >/tmp/pb4010.out; echo "bench-exit ${PIPESTATUS[0]}"; head -30 /tmp/pb4010.out; echo "bench-tail-follows"; tail -40 /tmp/pb4010.out'
        bench=$(_ssh "$bcmd")
        [ -n "$bench" ] || info "  the bench ssh session returned nothing (ssh said: $(tr '\r\n' '  ' <"$SSH_ERR" | cut -c1-200))"
        SSH_TIMEOUT=180
        bline=$(printf '%s' "$bench" | tr -d '\r' | sed -nE 's/.*speed 10s\/60s\/15m ([0-9.]+) .* ([kM]?H\/s).*/\1 \2/p' | tail -1)
        [ -n "$bline" ] || bline=$(printf '%s' "$bench" | tr -d '\r' | grep -oE '[0-9]+([.][0-9]+)? (H|kH|MH)/s' | tail -1)
        [ -z "$light" ] && light=$(printf '%s' "$bench" | tr -d '\r' | grep -im1 "$lightre")
        if [ "$hr" = "0" ] && [ -n "$bline" ]; then
            hr=$(printf '%s' "$bline" | awk '{ v = $1 + 0; if ($2 == "kH/s") v *= 1000; if ($2 == "MH/s") v *= 1000000; print v }')
            hrsrc="local bench"
        fi
        info "  bench head: $(printf '%s' "$bench" | tr '\r\n' '  ' | cut -c1-900)"
        info "  bench tail: $(printf '%s' "$bench" | tr '\r\n' '  ' | tail -c 900)"
    fi
    [ -n "$light" ] &&
        ok "the machine says it mines in light mode: $(printf '%s' "$light" | cut -c1-140)" ||
        bad "the miner is running but said nothing about light mode in its journal, logs, or its own bench — the fallback is invisible"
    cls=$(awk -v h="$hr" 'BEGIN { if (h + 0 >= 1000000) print "MH/s-class"; else if (h + 0 >= 1000) print "kH/s-class"; else if (h + 0 > 0) print "H/s-class"; else print "zero" }')
    [ "$cls" != "zero" ] &&
        ok "hashrate class recorded for a 2 GiB, 1 vCPU rig: $cls ($hr H/s, $hrsrc)" ||
        bad "neither the sister feed nor the machine's own bench produced a nonzero hashrate on the 2 GiB rig"
    _rig_small_guest_same_boot "$boot"
    _rig_small_guest_fast_mode
    if [ "$cls" = "zero" ]; then
        info "  sister feed said: $(printf '%s' "$summ" | jq -c '{hashrate: (.hashrate // ."hash-rate"), tune: (.rigforge.tune // .tune // "?")}' 2>/dev/null | cut -c1-240)"
    fi
}

_rig_small_guest_fast_mode() {
    local SSH_TIMEOUT=400 cmd out
    cmd='bx=/data/rigforge/data/worker/xmrig/build/xmrig; timeout 100 systemctl stop xmrig; printf "{\"algo\":\"randomx\",\"pools\":[],\"randomx\":{\"mode\":\"fast\"},\"colors\":false}" >/tmp/pb4010-fast.json; timeout 150 "$bx" -c /tmp/pb4010-fast.json --bench=1M --print-time=10 </dev/null 2>&1 | cat >/tmp/pb4010-fast.out; echo "fast-exit ${PIPESTATUS[0]}"; grep -E "randomx|speed 10s" /tmp/pb4010-fast.out | tail -6; journalctl -k -b --no-pager -o cat | grep -im1 -E "out of memory|oom-kill"'
    out=$(_ssh "$cmd")
    info "  measurement, forced fast mode on this guest (exit 124 = still running at the 150 s cap): $(printf '%s' "$out" | tr '\r\n' '  ' | tail -c 900)"
}
