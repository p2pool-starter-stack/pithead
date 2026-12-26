# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-update-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-update-verdict.sh"

RIGMEDIA_UPDATE_PORT=8934
RIGMEDIA_UPDATE_SEED_ID=kvm-rigmedia-seed

_rigmedia_update_fixtures_clean() {
    [ -z "${RIGMEDIA_UPDATE_PID:-}" ] || kill "$RIGMEDIA_UPDATE_PID" 2>/dev/null || true
    [ -z "${RIGMEDIA_UPDATE_SRV:-}" ] || rm -rf "$RIGMEDIA_UPDATE_SRV"
    SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh 'rm -f /data/pithead/os-update-test-base' >/dev/null 2>&1 || true
    if [ -n "${RIGMEDIA_UPDATE_VERSION:-}" ]; then
        SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh "printf '%s\n' '$RIGMEDIA_UPDATE_VERSION' > /data/pithead/VERSION" >/dev/null 2>&1 || true
    fi
    RIGMEDIA_UPDATE_PID="" RIGMEDIA_UPDATE_SRV="" RIGMEDIA_UPDATE_VERSION=""
}

_rigmedia_update_abort() {
    bad "$2"
    _rigmedia_update_fixtures_clean
    _rigmedia_fail_cleanup "$1"
    return 1
}

_rigmedia_update_tor() {
    _ssh 'pgrep -x tor >/dev/null 2>&1; echo pgrep-rc=$?' 2>/dev/null | tr -d '\r'
}

_rigmedia_update_cmdline() {
    _ssh 'cat /proc/cmdline' 2>/dev/null | tr -d '\r'
}

_rigmedia_update_state() {
    _ssh "jq -r '.state // \"\"' /data/pithead/rig-update.json" 2>/dev/null | tr -d '\r\n'
}

_rigmedia_update_seed_rig_id() {
    _ssh "RIG_ID='$RIGMEDIA_UPDATE_SEED_ID' bash -s" <<'EOS'
f=/data/rigforge/data/worker/xmrig/build/config.json
jq --arg id "$RIG_ID" '.pools[0]["rig-id"] = $id' "$f" >"$f.seed" && cat "$f.seed" >"$f"
rc=$?
rm -f "$f.seed"
exit "$rc"
EOS
}

_rigmedia_update_snapshot() {
    _ssh 'bash -s' <<'EOS' | tr -d '\r'
digest() {
    local v
    v=$(cat)
    [ -z "$v" ] || printf '%s' "$v" | sha256sum | cut -d' ' -f1
}
worker=/data/rigforge/data/worker/xmrig/build/config.json
rig_id=$(jq -rs 'if length == 1 and (.[0].pools[0] | type) == "object" then .[0].pools[0]["rig-id"] // "" else error("no miner pool") end' "$worker") || exit 1
jq -nc \
    --arg role "$(cat /data/pithead/machine-role 2>/dev/null)" \
    --arg rig_json "$(digest </data/pithead/rig.json 2>/dev/null)" \
    --arg access_token "$(jq -r '.access_token // ""' /data/pithead/rig.json 2>/dev/null | digest)" \
    --arg miner_token "$(jq -r '.ACCESS_TOKEN // ""' /data/rigforge/config.json 2>/dev/null | digest)" \
    --arg rig_id "$rig_id" \
    '{role: $role, rig_json: $rig_json, access_token: $access_token, miner_token: $miner_token, rig_id: $rig_id}'
EOS
}

_rigmedia_update_identity_rows() {
    local after
    after=$(_rigmedia_update_snapshot) || after=""
    if rigmedia_update_identity_verdict "$1" "$after"; then
        ok "$2: role, rig.json, ACCESS_TOKEN and the access token are unchanged"
    else
        bad "$2: the rig's identity drifted across the update (role/rig.json/token digests, never the values)"
    fi
    if rigmedia_update_rig_id_verdict "$1" "$after"; then
        ok "$2: the miner rig-id is kept"
    elif rigmedia_update_rig_id_absent "$after" && rigmedia_update_rig_id_not_yet; then
        it_skip_leg "$2: the miner rig-id is kept" "expected-not-yet until pithead#4014 (rigforge#680) mints ids; required again once lib/pithead names rig_id" "by-design"
    else
        bad "$2: the miner rig-id was lost, changed or unreadable"
    fi
}

_rigmedia_update_wait_committed() {
    local n=0 genv=""
    while [ "$n" -lt 24 ]; do
        genv=$(_ssh 'grub-editenv /boot/efi/grub/grubenv list' 2>/dev/null | tr -d '\r')
        rigmedia_update_committed "$genv" "$1" && return 0
        sleep 10
        n=$((n + 1))
    done
    info "grubenv never showed slot $1 committed: ${genv//$'\n'/ }"
    return 1
}

_rigmedia_update_publish() {
    local tag size
    tag="v$(tr -d ' \t\r\n' <VERSION)"
    RIGMEDIA_UPDATE_SRV=$(mktemp -d) || return 1
    cp "$1" "$RIGMEDIA_UPDATE_SRV/pithead-os-$tag.raucb" || return 1
    size=$(wc -c <"$RIGMEDIA_UPDATE_SRV/pithead-os-$tag.raucb" | tr -d ' ')
    printf '{"tag_name":"%s","html_url":"http://bench.invalid/rel","assets":[{"name":"pithead-os-%s.raucb","size":%s}]}' \
        "$tag" "$tag" "$size" >"$RIGMEDIA_UPDATE_SRV/releases-latest.json"
    RIGMEDIA_UPDATE_PID=$(_serve_update_dir "$RIGMEDIA_UPDATE_SRV" "$RIGMEDIA_UPDATE_PORT") || {
        RIGMEDIA_UPDATE_PID=""
        return 2
    }
    _ssh "printf 'http://$2:$RIGMEDIA_UPDATE_PORT' > /data/pithead/os-update-test-base" || return 3
}

rigmedia_update_leg() {
    local target=$1 tag bundle host_addr aged out slot_cmd_before slot_cmd_after slot_after boot_before marker n rc snap_before
    info "rigmedia update leg — the stick's spare slot takes a bundle through pithead rig-update, no Tor while idle"
    tag="v$(tr -d ' \t\r\n' <VERSION)"
    RIGMEDIA_UPDATE_PID="" RIGMEDIA_UPDATE_SRV="" RIGMEDIA_UPDATE_VERSION=""
    if ! bundle=$(_build_bundle v2); then
        bundle_build_evidence
        _rigmedia_update_abort "$target" "rigmedia update leg: v2 bundle build failed — read /tmp/os-fault-bundle.log"
        return
    fi
    host_addr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -n "$host_addr" ] || host_addr="192.168.122.1"
    RIGMEDIA_UPDATE_VERSION=$(_ssh 'cat /data/pithead/VERSION' 2>/dev/null | tr -d '\r\n')
    if [ -z "$RIGMEDIA_UPDATE_VERSION" ]; then
        _rigmedia_update_abort "$target" "rigmedia update leg: could not read the stick rig's running VERSION, so it could not be restored after ageing it"
        return
    fi
    _rigmedia_update_publish "$bundle" "$host_addr"
    rc=$?
    case "$rc" in
    0) ;;
    2)
        _rigmedia_update_abort "$target" "rigmedia update leg: the bench release server never answered on :$RIGMEDIA_UPDATE_PORT — this is the harness, not the product"
        return
        ;;
    *)
        _rigmedia_update_abort "$target" "rigmedia update leg: could not stage the release seam (rc $rc)"
        return
        ;;
    esac
    if ! aged=$(aged_version "${tag#v}"); then
        _rigmedia_update_abort "$target" "rigmedia update leg: cannot age the running version ${tag#v} (tests/os/aged-version.sh)"
        return
    fi
    _ssh "printf '%s\n' '$aged' > /data/pithead/VERSION" ||
        {
            _rigmedia_update_abort "$target" "rigmedia update leg: could not age the stick rig's running version to $aged"
            return
        }
    _rigmedia_update_seed_rig_id ||
        {
            _rigmedia_update_abort "$target" "rigmedia update leg: could not seed a rig-id into the miner config"
            return
        }
    snap_before=$(_rigmedia_update_snapshot)
    printf '%s' "$snap_before" | jq -e --arg id "$RIGMEDIA_UPDATE_SEED_ID" '.role == "rig" and .rig_id == $id' >/dev/null 2>&1 ||
        {
            _rigmedia_update_abort "$target" "rigmedia update leg: the identity snapshot before the update is unusable"
            return
        }
    slot_cmd_before=$(_rigmedia_update_cmdline)
    rigmedia_update_slot "$slot_cmd_before" >/dev/null ||
        {
            _rigmedia_update_abort "$target" "rigmedia update leg: the stick rig reports no rauc.slot on its command line"
            return
        }
    ok "the stick rig runs slot $(rigmedia_update_slot "$slot_cmd_before") with the idle slot to install into"

    rigmedia_update_tor_idle "$(_rigmedia_update_tor)" &&
        ok "no Tor runs before the check" || bad "Tor was running before the check"
    out=$(_ssh "cd /data/pithead && ./pithead rig-update check 2>&1")
    case "$out" in
    *"running v$aged, release channel offers $tag"*)
        ok "rig-update check on the stick reports the running and published versions without installing"
        ;;
    *) bad "rig-update check did not report the seam release (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))" ;;
    esac
    rigmedia_update_tor_idle "$(_rigmedia_update_tor)" &&
        ok "no Tor runs after the check" || bad "Tor was running after the check"
    _rig_mining_up 6 && ok "the check left the stick rig mining" || bad "the stick rig stopped mining after the check"

    boot_before=$(_boot_id) ||
        {
            _rigmedia_update_abort "$target" "rigmedia update leg: could not read the boot id before the install reboot"
            return
        }
    out=$(_ssh "cd /data/pithead && ./pithead rig-update install 2>&1") || true
    if ! _wait_new_boot "$boot_before" 420; then
        _rigmedia_update_abort "$target" "rigmedia update leg: the stick rig never returned after rig-update installed the spare slot (install said: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        return
    fi
    slot_cmd_after=$(_rigmedia_update_cmdline)
    if ! rigmedia_update_slot_verdict "$slot_cmd_before" "$slot_cmd_after"; then
        _rigmedia_update_abort "$target" "the stick rig did not boot the other slot — before: $(rigmedia_update_slot "$slot_cmd_before" 2>/dev/null || echo unknown), after: $(rigmedia_update_slot "$slot_cmd_after" 2>/dev/null || echo unknown)"
        return
    fi
    slot_after=$(rigmedia_update_slot "$slot_cmd_after")
    ok "rig-update wrote the idle slot: the stick rig booted slot $slot_after instead of $(rigmedia_update_slot "$slot_cmd_before")"
    marker=$(_ssh cat /etc/pithead-test-marker 2>/dev/null | tr -d '\r\n')
    [ "$marker" = "v2" ] && ok "the new slot carries the bundle's content (marker v2)" ||
        bad "expected marker v2 on the new slot, got '$marker'"
    _rig_mining_up 24 && ok "the stick rig mines on the new slot" || bad "the stick rig stopped mining on the new slot"
    n=0
    while [ "$n" -lt 30 ]; do
        [ "$(_rigmedia_update_state)" = "updated" ] && break
        sleep 5
        n=$((n + 1))
    done
    [ "$n" -lt 30 ] && ok "the boot settled rig-update.json as updated" ||
        bad "rig-update.json never settled as updated (state: $(_rigmedia_update_state))"
    if _rigmedia_update_wait_committed "$slot_after"; then
        ok "the stick rig self-committed slot $slot_after (${slot_after}_OK=1 ${slot_after}_TRY=0) with no harness hands"
    else
        bad "the stick rig never self-committed slot ${slot_after:-unknown}"
    fi
    rigmedia_update_tor_idle "$(_rigmedia_update_tor)" &&
        ok "no Tor runs after the update" || bad "Tor was running after the update"
    _rigmedia_update_identity_rows "$snap_before" "after the update"
    [ "$(_ssh 'ls /data/pithead/data/os-update/pithead-os-* >/dev/null 2>&1; echo ls-rc=$?' 2>/dev/null | tr -d '\r\n')" = "ls-rc=2" ] &&
        ok "the staged bundle and any partial were deleted after the install" ||
        bad "a staged bundle survived the rig-update outcome"

    _reboot_wait reboot 300 || {
        _rigmedia_update_abort "$target" "rigmedia update leg: the stick rig never returned from the second boot on the new slot"
        return
    }
    case "$(_rigmedia_update_cmdline)" in
    *"rauc.slot=$slot_after"*) ok "the second boot stays on slot $slot_after" ;;
    *) bad "the second boot left slot ${slot_after:-unknown}" ;;
    esac
    _rig_mining_up 24 && ok "the stick rig mines unaided on the second boot of the new slot" ||
        bad "the stick rig did not mine on the second boot"
    _rigmedia_update_wait_committed "$slot_after" && ok "the new slot is still committed on the second boot" ||
        bad "the new slot lost its commit on the second boot"
    _rigmedia_update_identity_rows "$snap_before" "second boot"

    _channel_check_with_retry
    out="$CHANNEL_OUT"
    case "$out" in
    *"release channel offers v"*)
        ok "rig-update check on the stick reads the real release channel over Tor"
        [ "$CHANNEL_REFUSALS" -eq 0 ] || echo "rigmedia update leg: the channel refused $CHANNEL_REFUSALS attempt(s) before answering" >&2
        ;;
    *)
        if _channel_refusal "$out"; then
            bad "the external release channel refused all $CHANNEL_CHECK_ATTEMPTS Tor attempts to the stick (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        else
            bad "the Tor check did not report the channel (got: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"
        fi
        ;;
    esac
    rigmedia_update_tor_idle "$(_rigmedia_update_tor)" &&
        ok "Tor stopped after the fetch" || bad "Tor kept running after the fetch"

    _rigmedia_update_fixtures_clean
}
