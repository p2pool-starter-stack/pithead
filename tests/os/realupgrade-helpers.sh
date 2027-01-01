# shellcheck shell=bash
# shellcheck disable=SC2034

REALUPGRADE_REPO="p2pool-starter-stack/pithead"
REALUPGRADE_BOOT_GATE_S=900
REALUPGRADE_SOAK_S=600
REALUPGRADE_SHARE_WINDOW_S=900
REALUPGRADE_SHARE_POLL_S=15
REALUPGRADE_LEGS_DEFAULT="upgrade,soak,negctl"
REALUPGRADE_ROLLBACK_CAUSE="interrupted before the update was verified"
REALUPGRADE_CAUSE_FIX_VERSION=2.0.3
REALUPGRADE_CAUSE_SKIP_REASON="the N-2 image predates v2.0.3, the first build with the #3909/#3910 fixes (#4338)"
REALUPGRADE_SEED_UNIT="pithead-realupgrade-seed.service"
REALUPGRADE_HOST_NAME="realupgrade-box"
REALUPGRADE_LATE_ULA="fd00:2463::1"

realupgrade_old_tag() {
    local ver="$1" t best=""
    shift
    for t in "$@"; do
        [[ "$t" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        [ "${t#v}" != "$ver" ] || continue
        [ "$(printf '%s\n%s\n' "${t#v}" "$ver" | sort -V | head -n1)" = "${t#v}" ] || continue
        if [ -z "$best" ] || [ "$(printf '%s\n%s\n' "${best#v}" "${t#v}" | sort -V | tail -n1)" = "${t#v}" ]; then
            best="$t"
        fi
    done
    [ -n "$best" ] && printf '%s\n' "$best"
}

realupgrade_cause_applies() {
    [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$(printf '%s\n%s\n' "${1#v}" "$REALUPGRADE_CAUSE_FIX_VERSION" | sort -V | head -n1)" = "$REALUPGRADE_CAUSE_FIX_VERSION" ]
}

realupgrade_commit_budget_s() {
    [[ "$1" =~ ^[0-9]+$ ]] && printf '%s\n' $(($1 + $1 / 2))
}

realupgrade_legs_valid() {
    local list="$1" leg seen=""
    [ -n "$list" ] || return 1
    local IFS=,
    for leg in $list; do
        case "$leg" in upgrade | soak | negctl) seen="$seen,$leg" ;; *) return 1 ;; esac
    done
    case "$seen" in *,soak*) case "$seen" in *,upgrade*) ;; *) return 1 ;; esac ;; esac
}

realupgrade_leg_enabled() {
    case ",$2," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

realupgrade_stamp() {
    printf 'realupgrade-leg %s epoch=%s leg=%s event=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" "$1" "$2"
}

realupgrade_within_budget() {
    [[ "$1" =~ ^[0-9]+$ ]] && [[ "$2" =~ ^[0-9]+$ ]] && [ "$1" -le "$2" ]
}

realupgrade_verdict_updated() {
    printf '%s' "$1" | jq -e '.verdict.outcome == "updated"' >/dev/null 2>&1
}

realupgrade_no_offer_while_verifying() {
    printf '%s' "$1" | jq -e '.step != "reboot-pending"' >/dev/null 2>&1
}

realupgrade_fingerprint_same() {
    [ -n "$1" ] && [ "$1" = "$2" ]
}

realupgrade_sans_same() {
    [ -n "$1" ] && [ "$(printf '%s\n' "$1" | tr ',' '\n' | sort)" = "$(printf '%s\n' "$2" | tr ',' '\n' | sort)" ]
}

realupgrade_node_inputs() {
    [ -n "${PITHEAD_OS_MONERO_NODE_HOST:-}" ] && [ -n "${PITHEAD_OS_MONERO_RPC_PORT:-}" ] &&
        [ -n "${PITHEAD_OS_MONERO_ZMQ_PORT:-}" ] && [ -n "${PITHEAD_OS_TARI_NODE_HOST:-}" ] &&
        [ -n "${PITHEAD_OS_TARI_GRPC_PORT:-}" ]
}

# A restored dashboard snapshot can carry old counts, so only a rise proves a new share.
realupgrade_wait_share() {
    local deadline floor="" n
    deadline=$(($(date +%s) + REALUPGRADE_SHARE_WINDOW_S))
    while [ "$(date +%s)" -le "$deadline" ]; do
        n=$("$1" | jq -r '[.workers[]? | select(.status == "online") | .accepted // 0] | add // 0' 2>/dev/null)
        if [[ "$n" =~ ^[0-9]+$ ]]; then
            if [ -z "$floor" ] || [ "$n" -lt "$floor" ]; then
                floor=$n
            elif [ "$n" -gt "$floor" ]; then
                printf '%s\n' "$n"
                return 0
            fi
        fi
        sleep "$REALUPGRADE_SHARE_POLL_S"
    done
    return 1
}

realupgrade_sans_have_late_ula() {
    printf '%s' "$1" | grep -qi 'FD00:2463:0:0:0:0:0:1'
}

realupgrade_seed_script() {
    printf '#!/bin/sh\nset -eu\nD=/data/pithead\nHOST=%s\nULA=%s\n' "$REALUPGRADE_HOST_NAME" "$REALUPGRADE_LATE_ULA"
    cat <<'SEED'
T=$D/data/tor/cached-microdesc-consensus
[ ! -s "$T" ] || echo "realupgrade-seed: tor directory present at boot"
i=0
while [ ! -x "$D/pithead" ] && [ "$i" -lt 3600 ]; do
    sleep 5
    i=$((i + 1))
done
[ -x "$D/pithead" ] || exit 1
for f in monero tari; do
    mkdir -p "$D/data/$f"
    [ -s "$D/data/$f/realupgrade-sentinel" ] || head -c 4096 /dev/urandom | base64 >"$D/data/$f/realupgrade-sentinel"
done
[ -s "$D/data/realupgrade-seed.json" ] || printf '{"monero":"%s","tari":"%s"}\n' \
    "$(sha256sum "$D/data/monero/realupgrade-sentinel" | cut -d' ' -f1)" \
    "$(sha256sum "$D/data/tari/realupgrade-sentinel" | cut -d' ' -f1)" >"$D/data/realupgrade-seed.json"
[ -s "$D/os-update-test-base" ] || printf '%s' "$(cat /etc/pithead-realupgrade-base)" >"$D/os-update-test-base"
chown root:root "$D/os-update-test-base"
i=0
while [ ! -s "$T" ] && [ "$i" -lt 360 ]; do
    sleep 5
    i=$((i + 1))
done
[ ! -s "$T" ] || echo "realupgrade-seed: tor consensus cached"
# The address must arrive after the harness has renamed the box, so the certificate gains it late.
i=0
while [ "$(jq -r '.dashboard.host // empty' "$D/config.json" 2>/dev/null)" != "$HOST" ] && [ "$i" -lt 720 ]; do
    sleep 5
    i=$((i + 1))
done
i=0
until openssl x509 -in "$D/data/tls/wizard.crt" -noout -ext subjectAltName 2>/dev/null | grep -qi 'FD00:2463' || [ "$i" -ge 120 ]; do
    iface=$(ip -4 route show default | awk '{for (i=1; i<=NF; i++) if ($i == "dev") {print $(i+1); exit}}')
    [ -z "$iface" ] || ip -6 address replace "$ULA/128" dev "$iface" || true
    systemctl start pithead-address-watch.service || true
    sleep 5
    i=$((i + 1))
done
SEED
}

realupgrade_seed_unit() {
    printf '[Unit]\nDescription=realupgrade harness seed\nAfter=data.mount\nRequiresMountsFor=/data\n\n[Service]\nType=simple\nExecStart=/usr/local/sbin/pithead-realupgrade-seed\nStandardOutput=journal+console\n\n[Install]\nWantedBy=multi-user.target\n'
}

realupgrade_patch_root() {
    local root="$1" cert="$2" base="$3" manifest="$4" ring="$1/etc/rauc/keyring.pem" before after
    [ -s "$ring" ] && [ -s "$cert" ] && [ -d "$root/etc/systemd/system" ] || {
        printf 'realupgrade: patch refused: keyring %s cert %s unit-dir %s (keyring entry: %s)\n' \
            "$([ -s "$ring" ] && echo ok || echo missing)" "$([ -s "$cert" ] && echo ok || echo missing)" \
            "$([ -d "$root/etc/systemd/system" ] && echo ok || echo missing)" "$(ls -ld "$ring" 2>&1 | cut -c1-160)" >&2
        return 1
    }
    before=$(grep -c 'BEGIN CERTIFICATE' "$ring")
    [ "$before" -ge 1 ] || {
        printf 'realupgrade: the release keyring holds no certificate\n' >&2
        return 1
    }
    [ -z "$(tail -c1 "$ring")" ] || printf '\n' >>"$ring"
    cat "$cert" >>"$ring"
    after=$(grep -c 'BEGIN CERTIFICATE' "$ring")
    [ "$after" -gt "$before" ] || {
        printf 'realupgrade: the keyring did not grow (%s -> %s)\n' "$before" "$after" >&2
        return 1
    }
    mkdir -p "$root/usr/local/sbin" "$root/etc/systemd/system/multi-user.target.wants"
    realupgrade_seed_script >"$root/usr/local/sbin/pithead-realupgrade-seed"
    chmod 0755 "$root/usr/local/sbin/pithead-realupgrade-seed"
    realupgrade_seed_unit >"$root/etc/systemd/system/$REALUPGRADE_SEED_UNIT"
    ln -sf "../$REALUPGRADE_SEED_UNIT" "$root/etc/systemd/system/multi-user.target.wants/$REALUPGRADE_SEED_UNIT"
    printf '%s' "$base" >"$root/etc/pithead-realupgrade-base"
    printf 'debug\n' >"$root/etc/pithead-variant"
    printf 'realupgrade\n' >"$root/etc/pithead-test-marker"
    jq -nc --argjson before "$before" --argjson after "$after" '{
        planted: ["/etc/rauc/keyring.pem", "/usr/local/sbin/pithead-realupgrade-seed",
            "/etc/systemd/system/'"$REALUPGRADE_SEED_UNIT"'",
            "/etc/systemd/system/multi-user.target.wants/'"$REALUPGRADE_SEED_UNIT"'", "/etc/pithead-realupgrade-base", "/etc/pithead-variant",
            "/etc/pithead-test-marker"],
        keyring_certs_before: $before, keyring_certs_after: $after}' >"$manifest"
}

realupgrade_bundle_cert() {
    local size hex sig
    hex=$(tail -c 8 "$1" | od -An -tx1 -v | tr -d ' \n')
    [[ "$hex" =~ ^[0-9a-f]{16}$ ]] || return 1
    size=$((16#$hex))
    [ "$size" -gt 0 ] && [ "$size" -lt $(($(wc -c <"$1") - 8)) ] || return 1
    sig=$(mktemp) || return 1
    tail -c $((size + 8)) "$1" | head -c "$size" >"$sig"
    openssl pkcs7 -inform DER -in "$sig" -print_certs 2>/dev/null | awk '/BEGIN CERTIFICATE/ {p=1} p {print} /END CERTIFICATE/ {p=0}' >"$2"
    rm -f "$sig"
    grep -q 'BEGIN CERTIFICATE' "$2"
}

realupgrade_attach_and_patch() {
    local img="$1" loop mnt tries=0 rc=0 fstype
    loop=$(losetup -Pf --show "$img") || return 1
    while [ ! -e "${loop}p2" ] && [ "$tries" -lt 50 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    [ -e "${loop}p2" ] || {
        losetup -d "$loop"
        return 1
    }
    fstype=$(blkid -o value -s TYPE "${loop}p2" 2>/dev/null)
    printf 'realupgrade: slot-a filesystem type %s\n' "${fstype:-unknown}"
    mnt=$(mktemp -d) || {
        losetup -d "$loop"
        return 1
    }
    if mount "${loop}p2" "$mnt"; then
        "${5:-realupgrade_patch_root}" "$mnt" "$2" "$3" "$4" || rc=1
        umount "$mnt" || {
            printf 'realupgrade: umount of the patched root failed\n' >&2
            rc=1
        }
    else
        printf 'realupgrade: mounting %sp2 failed\n' "$loop" >&2
        rc=1
    fi
    rmdir "$mnt"
    losetup -d "$loop"
    return "$rc"
}

realupgrade_cause_row() {
    realupgrade_cause_applies "$1" || {
        printf 'skip\n'
        return 0
    }
    if printf '%s' "$2" | jq -e --arg n "$REALUPGRADE_ROLLBACK_CAUSE" '.verdict.outcome == "rolled_back" and .verdict.interrupted == true and ((.verdict.blocking // []) | any(type == "string" and contains($n)))' >/dev/null 2>&1; then
        printf 'pass\n'
    else
        printf 'fail\n'
    fi
}
