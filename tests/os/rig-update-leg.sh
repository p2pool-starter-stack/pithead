# shellcheck shell=bash
rig_update_leg() {
    info "rig-update leg — channel check, refusals, install and verdict through pithead rig-update"
    local tag srv host_addr port=8933 size srv_pid bundle out aged before marker n
    tag="v$(tr -d ' \t\r\n' <VERSION)"
    if ! bundle=$(_build_bundle v1); then
        bundle_build_evidence
        bad "rig-update leg: v1 bundle build failed — read /tmp/os-fault-bundle.log"
        return
    fi
    srv=$(mktemp -d)
    cp "$bundle" "$srv/pithead-os-$tag.raucb"
    size=$(wc -c <"$srv/pithead-os-$tag.raucb" | tr -d ' ')
    printf '{"tag_name":"%s","html_url":"http://bench.invalid/rel","assets":[{"name":"pithead-os-%s.raucb","size":%s}]}' \
        "$tag" "$tag" "$size" >"$srv/releases-latest.json"
    host_addr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -n "$host_addr" ] || host_addr="192.168.122.1"
    if ! srv_pid=$(_serve_update_dir "$srv" "$port"); then
        bad "rig-update leg: the bench release server never answered on :$port — this is the harness, not the product"
        rm -rf "$srv"
        return
    fi
    _ssh "printf 'http://$host_addr:$port' > /data/pithead/os-update-test-base" || {
        bad "rig-update leg: could not plant the update-server seam on the rig"
        kill "$srv_pid" 2>/dev/null || true
        rm -rf "$srv"
        return
    }
    if ! aged=$(aged_version "${tag#v}"); then
        bad "rig-update leg: cannot age the running version ${tag#v} (tests/os/aged-version.sh)"
        kill "$srv_pid" 2>/dev/null || true
        rm -rf "$srv"
        return
    fi
    _ssh "printf '%s\n' '$aged' > /data/pithead/VERSION" || {
        bad "rig-update leg: could not age the rig's running version to $aged"
        kill "$srv_pid" 2>/dev/null || true
        rm -rf "$srv"
        return
    }

    out=$(_ssh "cd /data/pithead && ./pithead rig-update check 2>&1")
    case "$out" in
    *"running v$aged, release channel offers $tag"*)
        ok "rig-update check reports the running and published versions without installing"
        ;;
    *) bad "rig-update check did not report the seam release (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))" ;;
    esac
    [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
        ok "the seam check started no Tor" || bad "the seam check started Tor"
    rig_update_route_leg "$aged" "$tag" seam

    out=$(_ssh "cd /data/pithead && ./pithead rig-update install --max-version 2.0.0 2>&1")
    case "$out" in
    *"above --max-version"*)
        ok "rig-update refuses the published tag above --max-version, semantically"
        ;;
    *) bad "the --max-version ceiling did not refuse (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))" ;;
    esac
    if _rig_mining_up 6; then
        ok "the refusal left the rig mining"
    else
        bad "the rig stopped mining after a refusal"
    fi
    [ "$(_ssh "jq -r '.state' /data/pithead/rig-update.json" 2>/dev/null | tr -d '\r')" = "refused" ] &&
        ok "the refusal is recorded with its reason in rig-update.json" ||
        bad "the refusal did not reach the status file"

    _ssh "printf '{\"state\":\"pending\",\"from\":\"0.0.0\",\"to\":\"9.9.9\",\"ts\":1}' > /data/pithead/rig-update.json"
    out=$(_ssh "cd /data/pithead && ./pithead rig-update install 2>&1")
    case "$out" in
    *"pending a reboot"*) ok "a pending update blocks a new install until the reboot settles it" ;;
    *) bad "the pending record did not refuse a second install (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))" ;;
    esac
    [ "$(_ssh "jq -r '.to' /data/pithead/rig-update.json" 2>/dev/null | tr -d '\r')" = "9.9.9" ] &&
        ok "the refusal kept the pending record intact" || bad "the refusal clobbered the pending record"
    _ssh "rm -f /data/pithead/rig-update.json"

    if ! before=$(_boot_id); then
        bad "rig-update leg: could not read the boot id before the install reboot — a reconnect and a reboot would look alike"
        kill "$srv_pid" 2>/dev/null || true
        rm -rf "$srv"
        return
    fi
    out=$(_ssh "cd /data/pithead && ./pithead rig-update install 2>&1") || true
    if ! _wait_new_boot "$before" 420; then
        bad "rig-update leg: the rig never returned after rig-update installed the spare slot"
        kill "$srv_pid" 2>/dev/null || true
        rm -rf "$srv"
        return
    fi
    marker=$(_ssh cat /etc/pithead-test-marker | tr -d '\r\n')
    [ "$marker" = "v1" ] && ok "rig-update installed its bundle and the rig booted it" ||
        bad "expected v1 after rig-update's reboot, got '$marker'"
    _rig_mining_up 24 && ok "the rig mines again after the rig-update reboot" ||
        bad "the rig stopped mining after the rig-update reboot"
    n=0
    while [ "$n" -lt 30 ]; do
        [ "$(_ssh "jq -r '.state' /data/pithead/rig-update.json" 2>/dev/null | tr -d '\r')" = "updated" ] && break
        sleep 5
        n=$((n + 1))
    done
    [ "$n" -lt 30 ] && ok "the boot settled the verdict as updated in rig-update.json" ||
        bad "the post-boot verdict never landed in rig-update.json"
    _ssh "journalctl -b -u pithead-boot 2>/dev/null | grep -q 'verdict updated'" &&
        ok "pithead-boot's journal carries the updated verdict" ||
        bad "pithead-boot's journal has no verdict line"
    ! _ssh 'ls /data/pithead/data/os-update/pithead-os-* >/dev/null 2>&1' &&
        ok "the bundle and any partial were deleted after the install" ||
        bad "a staged bundle survived the rig-update outcome"

    _channel_check_with_retry
    out="$CHANNEL_OUT"
    case "$out" in
    *"release channel offers v"*)
        ok "rig-update check reads the real release channel over Tor"
        [ "$CHANNEL_REFUSALS" -eq 0 ] || echo "rig-update leg: the channel refused $CHANNEL_REFUSALS attempt(s) before answering" >&2
        ;;
    *)
        if _channel_refusal "$out"; then
            bad "the external release channel refused all $CHANNEL_CHECK_ATTEMPTS Tor attempts (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        else
            bad "the Tor check did not report the channel (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        fi
        ;;
    esac
    [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
        ok "Tor stopped after the check" || bad "Tor kept running after the check"
    rig_update_route_leg "$aged" "$tag" real

    _ssh 'grub-editenv /boot/efi/grub/grubenv set "ORDER=B A"' ||
        bad "rig-update leg: could not put slot B back as the boot default — the legs below will follow the wrong slot"
    _reboot_wait reboot 300 || bad "rig-update leg: the rig never returned after the boot-default was restored to slot B"
    case "$(_ssh cat /proc/cmdline 2>/dev/null | tr -d '\r')" in
    *rauc.slot=B*) ok "the rig runs slot B again for the legs below" ;;
    *) bad "the rig did not come back on slot B — cmdline: $(printf '%s' "$(_ssh cat /proc/cmdline 2>/dev/null)" | cut -c1-160)" ;;
    esac
    _rig_mining_up 24 && ok "the rig mines again after the hand-back reboot" ||
        bad "the rig stopped mining after the hand-back reboot"

    kill "$srv_pid" 2>/dev/null || true
    rm -rf "$srv"
}

rig_update_route_leg() {
    local aged="$1" tag="$2" mode="$3" cid="" rec="" st="" n=0 tok tries=36 want ok_msg probe
    probe=$(_ssh "[ -x /opt/rigforge/rigforge.sh ] || { echo no-tree; exit 0; }; [ -f /opt/rigforge/systemd/rigforge-control-update-check.path.template ] || { echo unshipped; exit 0; }; systemctl cat rigforge-control-update-check.path >/dev/null 2>&1 && echo present || echo uninstalled" 2>/dev/null | tr -d '\r\n')
    case "$probe" in
    present) ;;
    unshipped)
        it_skip_leg "RigForge POST /update-check route ($mode channel)" \
            "the image's RigForge predates the route; the leg runs once the pinned RigForge ships it" by-design
        return
        ;;
    uninstalled)
        bad "RigForge ships the update-check route but the rig has no rigforge-control-update-check.path unit ($mode channel)"
        return
        ;;
    *)
        bad "could not read from the rig whether its RigForge ships the update-check route ($mode channel, got: '${probe:-nothing}')"
        return
        ;;
    esac
    [ "$mode" = real ] && tries=84
    tok=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" | tr -d '\r')
    cid=$(_ssh "curl -s -m 10 -X POST -H 'Authorization: Bearer $tok' http://127.0.0.1:8082/update-check | jq -r '.change_id // empty'" 2>/dev/null | tr -d '\r\n')
    [[ "$cid" =~ ^[0-9a-f]{16}$ ]] || {
        bad "RigForge POST /update-check did not accept a $mode check on the rig"
        return
    }
    ok "RigForge POST /update-check accepted a $mode check on the rig ($cid)"
    while [ "$n" -lt "$tries" ]; do
        rec=$(_ssh "curl -s -m 5 -H 'Authorization: Bearer $tok' 'http://127.0.0.1:8082/status?change_id=$cid'" 2>/dev/null | tr -d '\r')
        st=$(jq -r '.status // empty' <<<"$rec" 2>/dev/null)
        case "$st" in applied | rejected | throttled | failed) break ;; esac
        sleep 5
        n=$((n + 1))
    done
    want="appliance|$aged|${tag#v}|true"
    ok_msg="RigForge's update check ran the image's rig-update check and reported the running and offered OS versions with the listing time"
    local shape
    shape=$(jq -r '.update_check | "\(.kind)|\(.os.running)|\(.os.available)|\(.os.newer)"' <<<"$rec" 2>/dev/null)
    if [ "$mode" = real ]; then
        ok_msg="RigForge's update check read the real release channel over Tor through the route with the listing time"
        shape=$(jq -r '.update_check.kind // ""' <<<"$rec" 2>/dev/null)
        want=appliance
    fi
    if [ "$st" = applied ] && [ "$shape" = "$want" ] &&
        [[ "$(jq -r '.update_check.listing_seen_at // ""' <<<"$rec" 2>/dev/null)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]]; then
        ok "$ok_msg"
    else
        bad "RigForge's $mode update check ended '${st:-unknown}' (record: $(printf '%s' "$rec" | tr '\n' ' ' | cut -c1-300))"
    fi
    if [ "$mode" = real ]; then
        [ -z "$(_ssh 'pgrep -x tor 2>/dev/null' | tr -d '\r')" ] &&
            ok "no Tor is left running after RigForge's real update check" || bad "Tor kept running after RigForge's real update check"
    fi
}
