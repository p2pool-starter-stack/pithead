# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-update-leg.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-update-leg.sh"
# shellcheck source=tests/os/rigmedia-refusal-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-refusal-verdict.sh"

RIGMEDIA_REFUSAL_PORT=8935

_rigmedia_refusal_bundle() {
    local out=$1 version=$2 compat=$3 variant=$4 work rc=0
    resolve_signing_material 1 || return 1
    work=$(mktemp -d) || return 1
    head -c 65536 /dev/urandom >"$work/rootfs.ext4" || rc=1
    if [ "$rc" = 0 ]; then
        render_bundle_manifest "$version" "$variant" false "" |
            sed "s/^compatible=.*/compatible=$compat/" >"$work/manifest.raucm" || rc=1
    fi
    rm -f "$out"
    if [ "$rc" = 0 ]; then
        rauc bundle --cert="$RAUC_CERT" --key="$RAUC_KEY" "$work" "$out" >/dev/null || rc=1
    fi
    rm -rf "$work"
    return "$rc"
}

_rigmedia_refusal_corrupt() {
    local size
    size=$(wc -c <"$1" | tr -d ' ') || return 1
    [ "$size" -gt 4096 ] || return 1
    printf '\377%.0s' $(seq 64) | dd of="$1" bs=1 seek=$((size / 2)) conv=notrunc 2>/dev/null || return 1
    printf '\377%.0s' $(seq 64) | dd of="$1" bs=1 seek=$((size - 300)) conv=notrunc 2>/dev/null
}

_rigmedia_refusal_snapshot() {
    _ssh 'bash -s' <<'EOS' | tr -d '\r'
f=/data/pithead/rig-update.json
jq -nc \
    --arg slot "$(sed -n 's/.*rauc\.slot=\([AB]\).*/\1/p' /proc/cmdline)" \
    --arg boot "$(cat /proc/sys/kernel/random/boot_id)" \
    --arg marker "$(cat /etc/pithead-test-marker 2>/dev/null)" \
    --arg state "$(jq -r '.state // ""' "$f" 2>/dev/null)" \
    --arg reason "$(jq -r '.reason // ""' "$f" 2>/dev/null)" \
    --argjson staged "$(ls /data/pithead/data/os-update/pithead-os-* 2>/dev/null | wc -l)" \
    '{slot: $slot, boot: $boot, marker: $marker, state: $state, reason: $reason, staged: $staged}'
EOS
}

_rigmedia_refusal_serve() {
    local tag=$1 bundle=${2:-} size=4096 asset
    asset="pithead-os-$tag.raucb"
    rm -f "$RIGMEDIA_UPDATE_SRV"/pithead-os-*.raucb
    if [ -n "$bundle" ]; then
        cp "$bundle" "$RIGMEDIA_UPDATE_SRV/$asset" || return 1
        size=$(wc -c <"$bundle" | tr -d ' ')
    fi
    printf '{"tag_name":"%s","html_url":"http://bench.invalid/rel","assets":[{"name":"%s","size":%s}]}' \
        "$tag" "$asset" "$size" >"$RIGMEDIA_UPDATE_SRV/releases-latest.json"
}

_rigmedia_refusal_case() {
    local name=$1 want=$2 tag=$3 bundle=$4 out before after
    shift 4
    _rigmedia_refusal_serve "$tag" "$bundle" || {
        bad "refusal $name: could not stage the release the leg serves"
        return 1
    }
    _ssh 'rm -f /data/pithead/rig-update.json' >/dev/null 2>&1
    before=$(_rigmedia_refusal_snapshot) || before=""
    out=$(_ssh "cd /data/pithead && ./pithead rig-update install $* 2>&1") || true
    after=$(_rigmedia_refusal_snapshot) || after=""
    after=$(jq -c --arg out "$out" '. + {out: $out}' <<<"$after" 2>/dev/null) || after=""
    if rigmedia_refusal_verdict "$want" "$before" "$after"; then
        ok "refusal $name: refused with its reason, rig-update.json says refused, same slot, same boot, same marker, nothing staged"
    else
        bad "refusal $name did not hold (want '$want'; console: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200); after: $(printf '%s' "$after" | jq -c 'del(.out, .boot)' 2>/dev/null | cut -c1-200))"
    fi
    _rig_mining_up 6 && ok "refusal $name: the rig is still mining" ||
        bad "refusal $name: the rig stopped mining"
}

rigmedia_refusal_leg() {
    local target=$1 running aged older variant host_addr dir snap_before snap_after
    info "rigmedia refusal leg — seven refusals on the stick rig leave it on its slot, mining, with the reason recorded"
    RIGMEDIA_UPDATE_PID="" RIGMEDIA_UPDATE_SRV="" RIGMEDIA_UPDATE_VERSION=""
    running=$(_ssh 'cat /data/pithead/VERSION' 2>/dev/null | tr -d '\r\n')
    aged=$(aged_version "$running") && older=$(aged_version "$aged") || {
        _rigmedia_update_abort "$target" "rigmedia refusal leg: cannot age the running version '$running' twice (tests/os/aged-version.sh)"
        return
    }
    variant=$(_ssh 'cat /etc/pithead-variant' 2>/dev/null | tr -d '\r\n')
    case "$variant" in debug | release) ;; *)
        _rigmedia_update_abort "$target" "rigmedia refusal leg: the stick rig reports no build variant"
        return
        ;;
    esac
    dir=$(mktemp -d) || {
        _rigmedia_update_abort "$target" "rigmedia refusal leg: no scratch directory for the refusal bundles"
        return
    }
    if ! _rigmedia_refusal_bundle "$dir/badsig.raucb" "$running" pithead-amd64 "$variant" ||
        ! _rigmedia_refusal_corrupt "$dir/badsig.raucb" ||
        ! _rigmedia_refusal_bundle "$dir/compat.raucb" "$running" pithead-other "$variant" ||
        ! _rigmedia_refusal_bundle "$dir/older.raucb" "$older" pithead-amd64 "$variant" ||
        ! _rigmedia_refusal_bundle "$dir/equal.raucb" "$aged" pithead-amd64 "$variant"; then
        rm -rf "$dir"
        _rigmedia_update_abort "$target" "rigmedia refusal leg: could not build the signed refusal bundles on the bench host"
        return
    fi
    RIGMEDIA_UPDATE_SRV=$(mktemp -d) || {
        rm -rf "$dir"
        _rigmedia_update_abort "$target" "rigmedia refusal leg: no scratch directory for the release server"
        return
    }
    host_addr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -n "$host_addr" ] || host_addr="192.168.122.1"
    _rigmedia_refusal_serve "v$running" "" || {
        rm -rf "$dir"
        _rigmedia_update_abort "$target" "rigmedia refusal leg: could not stage the release listing the bench server answers its readiness probe with"
        return
    }
    if ! RIGMEDIA_UPDATE_PID=$(_serve_update_dir "$RIGMEDIA_UPDATE_SRV" "$RIGMEDIA_REFUSAL_PORT"); then
        RIGMEDIA_UPDATE_PID=""
        rm -rf "$dir"
        _rigmedia_update_abort "$target" "rigmedia refusal leg: the bench release server never answered on :$RIGMEDIA_REFUSAL_PORT — this is the harness, not the product"
        return
    fi
    RIGMEDIA_UPDATE_VERSION=$running
    if ! _ssh "printf 'http://$host_addr:$RIGMEDIA_REFUSAL_PORT' > /data/pithead/os-update-test-base && printf '%s\n' '$aged' > /data/pithead/VERSION"; then
        rm -rf "$dir"
        _rigmedia_update_abort "$target" "rigmedia refusal leg: could not plant the release seam and age the running version to $aged"
        return
    fi
    snap_before=$(_rigmedia_update_snapshot)
    _rigmedia_refusal_case badsig "failed signature verification" "v$running" "$dir/badsig.raucb"
    _rigmedia_refusal_case compatible "built for 'pithead-other' but this machine is" "v$running" "$dir/compat.raucb"
    _rigmedia_refusal_case older-bundle "Refusing a possible downgrade: bundle version '$older', running $aged" "v$running" "$dir/older.raucb"
    _rigmedia_refusal_case older-release "Refusing a possible downgrade: bundle version '$older', running $aged" "v$older" ""
    _rigmedia_refusal_case equal-bundle "already on v$aged, nothing to update" "v$running" "$dir/equal.raucb"
    _rigmedia_refusal_case equal-release "this rig already runs v$aged" "v$aged" ""
    _rigmedia_refusal_case ceiling "above --max-version v$aged" "v$running" "$dir/badsig.raucb" --max-version "$aged"
    rm -rf "$dir"
    snap_after=$(_rigmedia_update_snapshot)
    if rigmedia_update_identity_verdict "$snap_before" "$snap_after"; then
        ok "after the refusals: role, rig.json, ACCESS_TOKEN and the access token are unchanged"
    else
        bad "after the refusals: the rig's identity drifted (role/rig.json/token digests, never the values)"
    fi
    _rigmedia_update_fixtures_clean
}
