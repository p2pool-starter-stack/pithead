# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
: "${OS_RUN_SUITE:?source via the suite runner}"
_rig_mining_up() { # <tries>, 10 s apart — 0 once the xmrig unit is active with its process up
    local n=0
    while [ "$n" -lt "$1" ]; do
        _ssh "systemctl is-active --quiet xmrig && pgrep -x xmrig >/dev/null" && return 0
        sleep 10
        n=$((n + 1))
    done
    return 1
}

phase_rig() {
    info "phase: rig (the OTHER machine this image installs — mines instead of coordinating)"
    it_skip_leg "hostname identity, diagnostics, tari-mode switch and egress backstop legs" \
        "a rig has no dashboard, no control API and no compose stack at all to assert any of these against" by-design
    local img token jar body scode marker card card_tok rtok pcode ptries=0 cid cstat meta0 meta1

    img=$(_build_image v1) || {
        bad "image build failed (/tmp/os-fault-build.log)"
        return
    }

    # #1843: a disk-install rig lands its staged pithead-rig.json straight off the ESP — no
    # wizard round trip. Stage a TOKENLESS one directly there, exactly as pre-#1836 media would,
    # and boot: the guard must refuse it and fall to the setup page, never mint one unseen. This
    # spends a throwaway copy of the image; the rig boot below uses the untouched original.
    # Every staging step fails LOUDLY: a leg that silently staged nothing would boot a pristine
    # image, pass the role and page checks for the wrong reason, and report the guard proven.
    local land_disk="/srv/code/bench-vm/pithead-rig-token-landing.img" land_loop land_mnt land_tries=0 land_warn
    cp "$img" "$land_disk" || {
        bad "could not copy the image for the tokenless-landing leg"
        return
    }
    land_loop=$(losetup -Pf --show "$land_disk") || {
        bad "could not attach a loop device to the tokenless-landing image"
        return
    }
    while [ ! -e "${land_loop}p1" ] && [ "$land_tries" -lt 50 ]; do
        sleep 0.1
        land_tries=$((land_tries + 1))
    done
    [ -e "${land_loop}p1" ] || {
        bad "the tokenless-landing image's ESP partition never appeared (${land_loop}p1)"
        losetup -d "$land_loop"
        return
    }
    land_mnt=$(mktemp -d)
    mount "${land_loop}p1" "$land_mnt" || {
        bad "could not mount the tokenless-landing image's ESP (${land_loop}p1)"
        losetup -d "$land_loop"
        return
    }
    printf '{"pool":"127.0.0.1:22","worker":"kvm-rig"}' >"$land_mnt/pithead-rig.json"
    jq -e .pool "$land_mnt/pithead-rig.json" >/dev/null 2>&1 &&
        ok "the tokenless rig file reads back off the staged ESP before the boot" ||
        bad "the tokenless rig file did not read back off the staged ESP — the leg would prove nothing"
    umount "$land_mnt"
    rmdir "$land_mnt"
    losetup -d "$land_loop"
    if _vm_boot_disk "$land_disk" && _wait_ssh 240; then
        [ "$(_ssh 'cat /data/pithead/machine-role 2>/dev/null' | tr -d '\r\n')" = "rig" ] &&
            bad "a tokenless staged rig file landed anyway — the #1843 guard did not fire" ||
            ok "#1843: a tokenless staged rig file is refused, never landed as a rig"
        _wait_setup_page 120 &&
            ok "#1843: the machine falls to the setup page instead of mining unadoptably" ||
            bad "#1843: the setup page never came up after the refusal"
        # POSITIVE evidence that the guard itself ran, which the two checks above cannot give:
        # a pristine image with nothing staged passes both for the wrong reason. This line comes
        # from the guard's own else-branch (lib/pithead/12-firstboot-wizard.sh).
        land_warn=$(_ssh "journalctl -b --no-pager -o cat | grep -m1 unusable" 2>/dev/null | tr -d '\r')
        [ -n "$land_warn" ] &&
            ok "#1843: the guard ran — boot journal: $(printf '%s' "$land_warn" | os_redact_addr | cut -c1-140)" ||
            bad "#1843: no 'unusable' line in the boot journal — the guard never ran on this boot"
        # Refused is still readable: the file may carry a stratum password and a VFAT ESP keeps
        # no mode 600, so the refusal scrubs it exactly as the consumed path does.
        _ssh "test ! -e /boot/efi/pithead-rig.json" &&
            ok "#1843: the refused file was scrubbed off the ESP (it may hold a stratum password)" ||
            bad "#1843: the refused file still sits on the ESP, unprotected on VFAT"
    else
        bad "the tokenless-landing guest never answered SSH (ip: ${ip:-none})"
    fi
    rm -f "$land_disk"

    _vm_boot_disk "$img" && _wait_ssh 240 || {
        bad "guest never answered SSH (ip: ${ip:-none})"
        return
    }
    ok "image boots ($ip)"
    local tries=0
    token=""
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
    curl -fsSk -c "$jar" -d "token=$token" "https://$ip/auth" -o /dev/null 2>/dev/null || {
        bad "token was not accepted"
        rm -f "$jar"
        return
    }
    grep -q "wizard_session" "$jar" || {
        bad "auth returned no session cookie — the submit below would be unauthenticated"
        rm -f "$jar"
        return
    }

    # The pool: the guest's OWN sshd — a KVM guest has no Pithead on its LAN, and the host-side gate only
    # dials a TCP listener before committing. It deliberately does NOT prove an accepted share (the same
    # limit the coordinator's local-miner leg documents). XMRig dials it, gets no stratum and retries
    # forever, which is the point: the miner must come up and STAY up on a pool that does not answer.
    body="role=rig&rig_pool=127.0.0.1:22&rig_worker=kvm-rig"
    scode=$(curl -sSk -b "$jar" --data "$body" "https://$ip/submit" -o /dev/null -w '%{http_code}' 2>/dev/null)
    [ "$scode" = "200" ] || {
        bad "rig submit did not return 200 (got ${scode:-none})"
        rm -f "$jar"
        return
    }
    ok "rig role submitted through the wizard"
    tries=0
    while [ "$tries" -lt 24 ]; do
        card=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/handoff" 2>/dev/null)
        case "$card" in *'"worker"'*) break ;; esac
        sleep 5
        tries=$((tries + 1))
    done
    [ "$tries" -lt 24 ] || {
        bad "no rig card appeared on the page"
        rm -f "$jar"
        return
    }
    case "$card" in
    *'"password"'*) bad "the rig card published a dashboard password — a rig serves no dashboard" ;;
    *) ok "the rig card is worker + pool, with no login (a rig has none)" ;;
    esac
    card_tok=$(printf '%s' "$card" | jq -r '.token // ""' 2>/dev/null)
    curl -sSk -b "$jar" -X POST "https://$ip/handoff-ack" -o /dev/null 2>/dev/null || true
    rm -f "$jar"

    # ---- the machine that came out: a rig, not a small coordinator ------------------------
    if _rig_mining_up 36; then
        ok "the rig mines (xmrig unit active, process running) with no reboot in between"
    else
        bad "the rig never started mining (unit: $(_ssh 'systemctl is-active xmrig' 2>/dev/null || echo unknown))"
        info "  firstboot journal tail: $(_ssh "journalctl -u pithead-firstboot -n 8 --no-pager -o cat" 2>/dev/null | os_redact_addr | tr '\n' ' ' | cut -c1-300)"
    fi
    [ "$(_ssh 'cat /data/pithead/machine-role' | tr -d '\r\n')" = "rig" ] &&
        ok "the role marker says rig" || bad "the role marker is not rig"
    local ea_tbl ea_log ea_wd0 ea_wd1 ea_again
    ea_tbl=$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r') || ea_tbl=""
    ea_log=$(_ssh "journalctl -b --no-pager -o cat 2>/dev/null | grep -F 'host egress audit table'" 2>/dev/null | tr -d '\r' | sort -u | tr '\n' '|') || ea_log=""
    info "  rig egress audit journal: ${ea_log:0:300}"
    case "$ea_tbl" in
    *"hook output priority"*'comment "would_drop"'*) ok "the rig boot loaded the log-only host egress audit table (hooked output, would_drop counter)" ;;
    *) bad "no log-only host egress audit table on the rig: ${ea_tbl:0:160}" ;;
    esac
    printf '%s\n' "$ea_tbl" | grep -Eq '(^|[[:space:]])(accept|drop|reject)([[:space:]]|$)' &&
        bad "the rig's audit table carries a terminal verdict" ||
        ok "the rig's audit table drops and accepts nothing"
    case "$ea_log" in
    *"Log-only host egress audit table loaded (inet pithead_egress_audit)"* | *"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "the rig boot journal names the audit table load" ;;
    *) bad "the rig boot journal never names the audit table load" ;;
    esac
    ea_wd0=$(host_egress_audit_would_drop "$ea_tbl")
    ea_again=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman timeout 900 ./pithead local-miner 2>&1" 2>/dev/null | tr -d '\r') || ea_again=""
    info "  second setup pass audit lines: $(printf '%s\n' "$ea_again" | grep -F 'gress audit table' | os_redact_addr | tr '\n' '|' | cut -c1-300)"
    case "$ea_again" in
    *"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "a second setup pass leaves the live audit table alone (already loaded, counters keep accumulating)" ;;
    *) bad "the second setup pass did not report the audit table already loaded" ;;
    esac
    ea_wd1=$(host_egress_audit_would_drop "$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r')")
    case "$ea_wd0:$ea_wd1" in
    *[!0-9:]* | :* | *:) bad "would_drop unreadable across the second setup pass (${ea_wd0:-unreadable} -> ${ea_wd1:-unreadable})" ;;
    *) [ "$ea_wd1" -ge "$ea_wd0" ] && ok "the would_drop counter kept accumulating across the second setup pass ($ea_wd0 -> $ea_wd1)" || bad "the second setup pass reset the would_drop counter ($ea_wd0 -> $ea_wd1)" ;;
    esac
    [ -z "$(_ssh 'ls /data/pithead/config.json 2>/dev/null')" ] &&
        ok "no coordinator config was ever written (a rig has none)" ||
        bad "a config.json appeared on a rig — the coordinator contract leaked into the rig role"
    if _ssh "jq -e '.pools[0].url == \"127.0.0.1:22\" and .pools[0].user == \"kvm-rig\"' /data/rigforge/config.json >/dev/null"; then
        ok "the miner's config is derived from rig.json (pool + worker name)"
    else
        bad "the rig's miner config does not match its answers ($(_ssh "jq -c '.pools' /data/rigforge/config.json 2>/dev/null" | os_redact_addr | cut -c1-100))"
    fi
    # #1836: the rig's token guards every API, the sister feed the coordinator probes exists, and the
    # writable control path is pinned to the pool host — 127.0.0.1 here, so the guest probes itself over
    # loopback and this host, an unpinned source, is dropped (loopback answering proves the port is alive).
    rtok=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" | tr -d '\r')
    [[ "$rtok" =~ ^[0-9a-f]{32}$ ]] && ok "the miner's config carries a minted 32-hex control token" || bad "no control token in the rig's config (got '${rtok:0:8}')"
    [ -n "$card_tok" ] && [ "$card_tok" = "$rtok" ] && ok "the rig card showed the SAME token the miner enforces" || bad "the card's token ('${card_tok:0:8}') is not the miner's ('${rtok:0:8}')"
    _ssh "jq -e '.api == \"enabled\" and .control == \"enabled\" and .api_allow_from == \"127.0.0.1\" and (has(\"control_upgrade\") | not)' /data/rigforge/config.json >/dev/null" &&
        ok "sister API + control enabled, pinned to the pool host; control_upgrade untouched" ||
        bad "the rig's API keys are not what #1836 renders: $(_ssh "jq -c 'del(.pools, .ACCESS_TOKEN)' /data/rigforge/config.json" | os_redact_addr | cut -c1-120)"
    _rig_http() { _ssh "curl -s -m 5 -o /dev/null -w '%{http_code}' $*" 2>/dev/null | tr -d '\r'; }
    while [ "$ptries" -lt 12 ] && [ "$(_rig_http -H "'Authorization: Bearer $rtok'" http://127.0.0.1:8081/1/summary)" != "200" ]; do
        sleep 5
        ptries=$((ptries + 1))
    done
    [ "$ptries" -lt 12 ] && ok "the sister feed answers 200 with the token" || bad "the sister feed never answered 200 with the token"
    pcode=$(_rig_http http://127.0.0.1:8081/1/summary)
    [ "$pcode" = "401" ] && ok "the sister feed refuses without the token (401)" || bad "the sister feed answered '${pcode}' without a token"
    pcode=$(_rig_http http://127.0.0.1:8080/1/summary)
    case "$pcode" in 401 | 403) ok "XMRig's own API is closed without the token ($pcode)" ;; *) bad "XMRig's API on 8080 answered '${pcode}' with no token — still open on the LAN" ;; esac
    ptries=0
    while [ "$ptries" -lt 12 ]; do
        pcode=$(_rig_http http://127.0.0.1:8082/)
        [ -n "$pcode" ] && [ "$pcode" != "000" ] && break
        sleep 5
        ptries=$((ptries + 1))
    done
    [ -n "$pcode" ] && [ "$pcode" != "000" ] && ok "the control port listens (loopback answers $pcode)" || bad "the control port does not answer even on loopback ('${pcode}')"
    pcode=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$ip:8082/" 2>/dev/null)
    [ "${pcode:-000}" = "000" ] && ok "the control port is unreachable from an unpinned source (this host)" || bad "the control port answered '$pcode' from an unpinned source"
    # THE assertion of this phase: no stack. Not a stopped stack, not a held one — none started.
    local names
    names=$(_ssh "podman ps -a --format '{{.Names}}'" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
    if [ -z "${names// /}" ]; then
        ok "no compose stack was started — no containers exist at all on a rig"
    else
        bad "a rig started containers: '$names'"
    fi
    # Prebuilt-first, proven by identity: a recompile gives a DIFFERENT binary; a clone has no path to github.
    if _ssh "cmp -s /data/rigforge/data/worker/xmrig/build/xmrig /opt/rigforge/prebuilt/xmrig/build/xmrig"; then
        ok "the rig mines the BAKED binary byte for byte — no compile, no clone, no clearnet"
    else
        bad "the running miner is not the baked prebuilt — something compiled or fetched on first boot"
    fi
    # Removable-root tolerance: an in-memory journal, so a stick root takes no rotating writes (the role's setting, not the medium's).
    [ "$(_ssh 'systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -c "^Storage=volatile"')" != "0" ] &&
        ok "journald is volatile on a rig (a rig's root may be the stick it mines from)" ||
        bad "journald is still persistent on a rig — a USB root would take rotating writes"

    local odd_conn laddr raddr rhost tor_run fail_run
    [ "$(_ssh "systemctl is-enabled tor.service tor@default.service 2>&1" | tr -d '\r' | grep -cx masked)" = "2" ] &&
        ok "both Debian Tor units ship masked on the rig" ||
        bad "a Debian Tor unit is not masked on the rig: $(_ssh 'systemctl is-enabled tor.service tor@default.service 2>&1' | tr -d '\r\n')"
    [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
        ok "no Tor process on a freshly booted rig" ||
        bad "tor is already running on a freshly booted rig"
    ! _ssh "ss -ltn 2>/dev/null | grep -q ':9253'" &&
        ok "no Tor SOCKS listener on a freshly booted rig" ||
        bad "a SOCKS listener answers on 9253 on a freshly booted rig"
    odd_conn=""
    while read -r _ _ laddr raddr; do
        [ -n "${laddr:-}" ] || continue
        rhost="${raddr%:*}"
        case "$rhost" in
        127.* | \[::1\] | ::1) continue ;;
        esac
        case "${laddr##*:}" in 22 | 8080 | 8081 | 8082) continue ;; esac
        case "${raddr##*:}" in 22 | 53 | 123) continue ;; esac
        odd_conn="${odd_conn}${laddr##*:}->${raddr##*:} "
    done <<<"$(_ssh 'ss -Htn state established 2>/dev/null' 2>/dev/null | tr -d '\r')"
    [ -z "$odd_conn" ] &&
        ok "a rig that never ran the helper holds no off-host connection beyond pool, ssh, time sync and DNS" ||
        bad "unexpected off-host connections on a rig that never ran the helper: $odd_conn"

    tor_run=$(_ssh "PITHEAD_TOR_TIMEOUT=300 pithead-tor sh -c 'ss -ltn 2>/dev/null | grep -q 127.0.0.1:9253 && echo LISTENER-UP; curl -sS -m 90 -D - https://check.torproject.org/api/ip' 2>&1; echo rc=\$?" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
    [[ "$tor_run" == *LISTENER-UP* ]] &&
        ok "the helper holds the SOCKS listener on loopback while its command runs" ||
        bad "the caller saw no SOCKS listener during the run: $tor_run"
    [[ "$tor_run" =~ (^|[[:space:]])HTTP/[0-9.]+\ 200[[:space:]] && "$tor_run" == *'"IsTor":true'* ]] &&
        ok "the helper's command fetched over a live Tor circuit (check.torproject.org answered 200 and reported a Tor exit)" ||
        bad "check.torproject.org was not fetched over Tor during the run: $tor_run"
    [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
        ok "Tor stopped when the helper's command ended" ||
        bad "tor is still running after the helper returned"
    ! _ssh "ss -ltn 2>/dev/null | grep -q ':9253'" &&
        ok "the SOCKS listener is gone once the helper stopped" ||
        bad "the SOCKS listener outlived the helper"
    ! _ssh 'ls -d /run/pithead-tor.* >/dev/null 2>&1' &&
        ok "the helper left no state on /run" ||
        bad "state from a helper run still sits on /run"
    fail_run=$(_ssh "PITHEAD_TOR_TIMEOUT=1 pithead-tor true 2>&1; echo rc=\$?" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
    [[ "$fail_run" == *"did not complete"* ]] &&
        ok "a run whose circuit never comes up fails with a clear reason" ||
        bad "the bounded timeout produced no clear error: $fail_run"
    [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
        ok "the failed run still left no Tor process" ||
        bad "the failed run left tor running"
    ! _ssh "ss -ltn 2>/dev/null | grep -q ':9253'" &&
        ok "the failed run left no listener either" ||
        bad "the failed run left its listener up"

    # ---- reboot: pithead-boot owns a rig now, and commits its slot -------------------------
    info "reboot leg — the rig must come back mining, and commit its own slot"
    # #3204: apply on loopback, reboot, then require unchanged config_meta (no drift).
    cid=$(_ssh "curl -s -m 10 -X POST -H 'Authorization: Bearer $rtok' -H 'Content-Type: application/json' -d '{\"max_temp_c\":77}' http://127.0.0.1:8082/apply | jq -r '.change_id // empty'" 2>/dev/null | tr -d '\r\n')
    [[ "$cid" =~ ^[0-9a-f]{16}$ ]] || {
        bad "the control path did not accept a max_temp_c change"
        return
    }
    ok "the control path accepted a max_temp_c change ($cid)"
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
        cstat=$(_ssh "curl -s -m 5 -H 'Authorization: Bearer $rtok' 'http://127.0.0.1:8082/status?change_id=$cid' | jq -r '.status // empty'" 2>/dev/null | tr -d '\r\n')
        case "$cstat" in applied | rejected | rolled_back | failed) break ;; esac
        sleep 5
    done
    [ "$cstat" = "applied" ] && ok "the control change was applied" || bad "the control change ended '${cstat:-unknown}', not applied"
    meta0=$(rig_config_meta_wait "$rtok" "$cid")
    [ "$(jq -r '.last_change_id // ""' <<<"$meta0" 2>/dev/null)" = "$cid" ] &&
        ok "the rig's feed attributes the new revision to that change" || bad "config_meta does not carry the change id before the reboot: ${meta0:-unreadable}"
    _reboot_wait reboot 300 || {
        bad "the rig never returned from the reboot"
        return
    }
    _rig_mining_up 24 &&
        ok "the rig returned mining with no hands on it (its unit lives in /run and died with the reboot)" ||
        bad "the rig did not return after the reboot — its runtime unit was never re-rendered"
    [ "$(_ssh "jq -r .max_temp_c /data/rigforge/config.json" | tr -d '\r\n')" = "77" ] &&
        ok "a control-path edit (max_temp_c) survived the reboot's config rebuild (#3204)" ||
        bad "the reboot's config rebuild reverted a control-path edit (max_temp_c)"
    meta1=$(rig_config_meta_wait "$rtok")
    [ -n "$meta0" ] && [ "$meta1" = "$meta0" ] &&
        ok "no drift across the reboot: config_meta revision and last_change_id are unchanged" ||
        bad "config_meta changed across the reboot (Pithead would flag drift): $meta0 -> ${meta1:-unreadable}"
    # XMRig starts before pithead-boot finishes its final mark-good and exit, so its active state
    # alone is not proof that this RemainAfterExit unit has settled. The shared wait also proves
    # that the boot unit, rather than the condition-skipped wizard, ran this boot.
    provisioning_settled 60 && [ "$(_ssh 'systemctl is-active pithead-boot' | tr -d '\r\n')" = "active" ] &&
        ok "pithead-boot owns a provisioned rig's boot" ||
        bad "pithead-boot did not finish active on the provisioned rig boot"
    unit_ran_this_boot pithead-firstboot &&
        bad "the first-boot wizard ran again on a provisioned rig" ||
        ok "the wizard window is closed on a provisioned rig (no setup page on every boot)"
    local failed_units
    failed_units=$(_ssh "systemctl --failed --no-legend --no-pager --plain" 2>/dev/null |
        awk '$1 !~ /^[0-9a-f]{64}-[0-9a-f]+\.service$/' | tr -s ' ' | tr '\n' ';')
    [ -z "${failed_units//[; ]/}" ] && ok "no failed systemd units on the rig after the reboot" ||
        bad "failed units on the rig after the reboot: $failed_units"
    # The commit gate, rig-shaped: a rig that cannot commit rolls back every update; the pool answers nothing, and must not matter.
    local genv tries3=0
    while [ "$tries3" -lt 18 ]; do
        genv=$(_ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' ')
        case "$genv" in *A_OK=1*A_TRY=0* | *A_TRY=0*A_OK=1*) break ;; esac
        sleep 10
        tries3=$((tries3 + 1))
    done
    case "$genv" in
    *A_OK=1*A_TRY=0* | *A_TRY=0*A_OK=1*)
        ok "the rig committed its own slot on the miner running (A_OK=1 A_TRY=0), pool unanswered"
        ;;
    *) bad "the rig never self-committed — grubenv: ${genv:-unreadable}" ;;
    esac

    # ---- power cut (M13, #2067b): the reboot leg above proves a CLEAN return; this proves the
    # same "mining unaided" fact after a virsh destroy instead — the rig half of M13's Restore on
    # AC power loss, which a KVM guest cannot show (that's a firmware setting) but a real power cut
    # against a virtual disk still can.
    info "power-cut leg — the rig must come back mining after a cut, not just a clean reboot"
    local before
    before=$(_boot_id) || {
        bad "could not read the rig boot id before the power cut"
        return
    }
    virsh destroy "$VM" >/dev/null 2>&1 || {
        bad "could not cut power to the mining rig"
        return
    }
    sleep 3
    virsh start "$VM" >/dev/null 2>&1 || {
        bad "could not restore power to the mining rig"
        return
    }
    if _wait_new_boot "$before" 300; then
        ok "the rig survived a power cut — booted"
    else
        bad "the rig is BRICKED — no boot after a power cut while mining (disqualifying)"
        return
    fi
    _rig_mining_up 24 &&
        ok "the rig returned mining with no hands on it after a power cut" ||
        bad "the rig did not return mining after a power cut"
    genv=""
    tries3=0
    while [ "$tries3" -lt 18 ]; do
        genv=$(_ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' ')
        case "$genv" in *A_OK=1*A_TRY=0* | *A_TRY=0*A_OK=1*) break ;; esac
        sleep 10
        tries3=$((tries3 + 1))
    done
    case "$genv" in
    *A_OK=1*A_TRY=0* | *A_TRY=0*A_OK=1*) ok "the rig is still committed after the power cut (A_OK=1 A_TRY=0)" ;;
    *) bad "the rig is not committed after the power cut — grubenv: ${genv:-unreadable}" ;;
    esac

    rig_setup_again_legs "$card_tok" "$token" # #1318: Keep it, then Set up again as the same rig (tests/os/setup-again-leg.sh)
    rig_control_off_leg "$card_tok"           # #1867: a pool host with no IPv4 (tests/os/rig-control-off-leg.sh); restores the rig for the legs below

    # ---- A/B update: identical pipeline, identical outcome --------------------------------
    info "update leg — a rig takes a bundle exactly like a coordinator"
    local bundle
    bundle=$(_build_bundle v2) || {
        bundle_build_evidence
        bad "v2 bundle build failed — read the build output above (/tmp/os-fault-bundle.log)"
        return
    }
    _stage_bundle "$bundle" || {
        bad "staging the bundle on the rig failed"
        return
    }
    _ssh "$(_install_cmd /data/update.bundle)" || {
        bad "the v2 install failed on the rig"
        return
    }
    ok "v2 installed into the rig's spare slot"
    _reboot_wait "$(_boot_spare_cmd)" 300 || {
        bad "the rig never returned after booting the spare slot"
        return
    }
    marker=$(_ssh cat /etc/pithead-test-marker | tr -d '\r\n')
    [ "$marker" = "v2" ] && ok "the rig's spare slot booted with v2" || {
        bad "expected v2 in the rig's spare slot, got '$marker'"
        return
    }
    # The state that must survive a whole-slot replacement: the role and its answers live on
    # /data, so the new slot has to come up as the SAME rig.
    [ "$(_ssh 'cat /data/pithead/machine-role' | tr -d '\r\n')" = "rig" ] &&
        ok "the role survived the slot swap (it lives on /data, not in the image)" ||
        bad "the updated slot lost the rig role"
    _rig_mining_up 24 && ok "the rig mines again on the updated slot" ||
        bad "the rig stopped mining after the A/B update"
    # No harness mark-good: the boot that just brought the miner up must have COMMITTED — a rig commits on the
    # miner running, the same event this leg just waited for. That coupling is also why an "uncommitted
    # revert" is not observable here: on a provisioned rig the commit window closes the moment the miner is up
    # (seconds), which is the property itself, not a gap. The generic uncommitted-fallback machinery — same
    # grub.cfg, same RAUC — is proven by the update phase on an unprovisioned box, where no boot path
    # self-commits. This leg's first run asserted the revert anyway and refuted ITSELF: the rig had already
    # committed, the reboot stayed v2, and a follow-up install then targeted the wrong slot.
    local genv2 tries4=0
    while [ "$tries4" -lt 24 ]; do
        genv2=$(_ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' ')
        case "$genv2" in *B_OK=1*B_TRY=0* | *B_TRY=0*B_OK=1*) break ;; esac
        sleep 10
        tries4=$((tries4 + 1))
    done
    case "$genv2" in
    *B_OK=1*B_TRY=0* | *B_TRY=0*B_OK=1*)
        ok "the rig self-committed the UPDATED slot (B_OK=1 B_TRY=0) — no harness hands"
        ;;
    *) bad "the rig never self-committed the updated slot — grubenv: ${genv2:-unreadable}" ;;
    esac
    _reboot_wait reboot 300 || {
        bad "the rig never returned after the post-commit reboot"
        return
    }
    marker=$(_ssh cat /etc/pithead-test-marker | tr -d '\r\n')
    [ "$marker" = "v2" ] && ok "COMMIT: the update persists on the rig across reboot" ||
        bad "expected v2 on the rig after commit, got '$marker'"

    # #2063: no accepted share has ever been proven on the appliance channel — this rig's own pool
    # is its own sshd (#796), by design. A coordinator this battery itself boots in remote-node mode
    # (#2062's precondition) clears the sync gate, so the rig can mine into a real p2pool instead.
    local rn_mh="${PITHEAD_OS_MONERO_NODE_HOST:-}" rn_rpc="${PITHEAD_OS_MONERO_RPC_PORT:-}" rn_zmq="${PITHEAD_OS_MONERO_ZMQ_PORT:-}"
    if [ -z "$rn_mh" ] || [ -z "$rn_rpc" ] || [ -z "$rn_zmq" ]; then
        it_skip_leg "the rig mines an accepted share against a booted coordinator (#2063)" \
            "no reserved remote Monero node for this bench — set PITHEAD_OS_MONERO_NODE_HOST, PITHEAD_OS_MONERO_RPC_PORT and PITHEAD_OS_MONERO_ZMQ_PORT to run it" missing
    else
        rig_share_leg "$img" "$rn_mh" "$rn_rpc" "$rn_zmq" \
            "${PITHEAD_OS_MONERO_NODE_USERNAME:-}" "${PITHEAD_OS_MONERO_NODE_PASSWORD:-}" \
            "${PITHEAD_OS_TARI_NODE_HOST:-}" "${PITHEAD_OS_TARI_GRPC_PORT:-}" "$ip"
    fi

    rig_setup_again_coordinator_leg "$token" # #1318: Set up again as a coordinator, from the updated slot
}
