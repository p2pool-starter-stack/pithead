#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/realupgrade-helpers.sh
source "$HERE/realupgrade-helpers.sh"
FAILS=0
check() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then printf 'ok   %s\n' "$name"; else
        printf 'FAIL %s\n' "$name"
        FAILS=$((FAILS + 1))
    fi
}
refuses() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        printf 'FAIL %s (accepted)\n' "$name"
        FAILS=$((FAILS + 1))
    else printf 'ok   %s\n' "$name"; fi
}
eq() {
    if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"; else
        printf 'FAIL %s: want "%s" got "%s"\n' "$1" "$2" "$3"
        FAILS=$((FAILS + 1))
    fi
}

eq "old tag is the greatest published tag below the tree" v2.0.2 "$(realupgrade_old_tag 2.0.3 v2.0.1 v2.0.3 v2.0.2 v1.20.0)"
eq "old tag ignores a newer published tag" v2.0.3 "$(realupgrade_old_tag 2.0.4 v2.0.3 v2.0.5)"
eq "old tag orders numerically, not lexically" v2.0.10 "$(realupgrade_old_tag 2.1.0 v2.0.9 v2.0.10)"
eq "old tag skips pre-releases and junk" v2.0.1 "$(realupgrade_old_tag 2.0.3 v2.0.2-rc1 latest v2.0.1)"
refuses "old tag fails when nothing is older" realupgrade_old_tag 1.0.0 v1.0.0 v2.0.0

check "a build with the fixes gets the strict cause rows" realupgrade_cause_applies v2.0.3
check "a later patch gets the strict cause rows" realupgrade_cause_applies v2.0.4
check "a later build gets the strict cause rows" realupgrade_cause_applies v2.1.0
refuses "v2.0.2 predates the fixes" realupgrade_cause_applies v2.0.2
refuses "a junk tag has no cause rows" realupgrade_cause_applies latest
eq "commit budget is the gate timeout plus 50%" 1350 "$(realupgrade_commit_budget_s 900)"
refuses "commit budget refuses a non-number" realupgrade_commit_budget_s abc
check "time within budget passes" realupgrade_within_budget 1349 1350
check "time at budget passes" realupgrade_within_budget 1350 1350
refuses "time over budget fails" realupgrade_within_budget 1351 1350
refuses "an unreadable time fails" realupgrade_within_budget "" 1350

check "default legs are valid" realupgrade_legs_valid "$REALUPGRADE_LEGS_DEFAULT"
check "negative control alone is selectable" realupgrade_legs_valid negctl
check "upgrade alone is selectable" realupgrade_legs_valid upgrade
check "upgrade plus soak is selectable" realupgrade_legs_valid upgrade,soak
refuses "soak without its upgrade is refused" realupgrade_legs_valid soak
refuses "soak then negctl without upgrade is refused" realupgrade_legs_valid soak,negctl
refuses "an unknown leg is refused" realupgrade_legs_valid upgrade,bogus
refuses "an empty list is refused" realupgrade_legs_valid ""
check "leg enabled when listed" realupgrade_leg_enabled negctl upgrade,negctl
refuses "leg disabled when not listed" realupgrade_leg_enabled negctl upgrade,soak
check "a leg is not matched by substring" bash -c 'source "$1"; ! realupgrade_leg_enabled up upgrade' _ "$HERE/realupgrade-helpers.sh"

stamp=$(realupgrade_stamp soak extra-reboot)
case "$stamp" in
realupgrade-leg\ 20??-??-??T??:??:??Z\ epoch=[0-9]*\ leg=soak\ event=extra-reboot) printf 'ok   leg stamp carries a UTC time, an epoch, the leg and the event\n' ;;
*)
    printf 'FAIL leg stamp shape: %s\n' "$stamp"
    FAILS=$((FAILS + 1))
    ;;
esac

check "an updated verdict is accepted" realupgrade_verdict_updated '{"verdict":{"outcome":"updated"}}'
refuses "a rolled_back verdict is refused" realupgrade_verdict_updated '{"verdict":{"outcome":"rolled_back","blocking":["x"]}}'
refuses "an absent verdict is refused" realupgrade_verdict_updated '{"step":"verifying"}'
check "verifying is not a reboot offer" realupgrade_no_offer_while_verifying '{"step":"verifying"}'
refuses "reboot-pending while verifying is a reboot offer" realupgrade_no_offer_while_verifying '{"step":"reboot-pending"}'
check "an unchanged fingerprint passes" realupgrade_fingerprint_same AB:CD AB:CD
refuses "a changed fingerprint fails" realupgrade_fingerprint_same AB:CD EF:01
refuses "an unread fingerprint fails" realupgrade_fingerprint_same "" ""
check "SANs compare order-insensitively" realupgrade_sans_same "DNS:a,IP:1.2.3.4,IP:fd00::1" "IP:fd00::1,DNS:a,IP:1.2.3.4"
refuses "a dropped late ULA SAN fails" realupgrade_sans_same "DNS:a,IP:fd00::1" "DNS:a"

check "the late ULA is found in a served SAN list" realupgrade_sans_have_late_ula "DNS:a,IPAddress:FD00:2463:0:0:0:0:0:1"
refuses "a SAN list without the late ULA fails" realupgrade_sans_have_late_ula "DNS:a,IPAddress:192.0.2.1"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
REALUPGRADE_SHARE_WINDOW_S=2 REALUPGRADE_SHARE_POLL_S=0
state_seq() {
    local line
    line=$(head -n1 "$TMP/states")
    [ "$(wc -l <"$TMP/states")" -le 1 ] || sed -i.bak 1d "$TMP/states"
    printf '%s' "$line"
}
workers() { printf '{"workers":[{"status":"%s","accepted":%s}]}\n' "$@"; }
{
    workers online 0
    workers online 2
} >"$TMP/states"
eq "a rise in the accepted count is an accepted share" 2 "$(realupgrade_wait_share state_seq)"
{
    workers online 7
    printf '\n'
    workers online 0
    workers online 1
} >"$TMP/states"
eq "a stale count that resets and rises again is an accepted share" 1 "$(realupgrade_wait_share state_seq)"
workers online 7 >"$TMP/states"
refuses "a count that never rises is no accepted share" realupgrade_wait_share state_seq
{
    workers online 0
    workers offline 5
} >"$TMP/states"
refuses "an offline worker's count is not a share" realupgrade_wait_share state_seq
printf '{"workers":[]}\n' >"$TMP/states"
refuses "a connection with no accepted share fails" realupgrade_wait_share state_seq
inputs() {
    (
        export PITHEAD_OS_MONERO_NODE_HOST=n PITHEAD_OS_MONERO_RPC_PORT=1 PITHEAD_OS_MONERO_ZMQ_PORT=2 PITHEAD_OS_TARI_NODE_HOST=t PITHEAD_OS_TARI_GRPC_PORT="$1"
        realupgrade_node_inputs
    )
}
check "all five reserved-node inputs enable the share rows" inputs 3
refuses "a missing reserved-node input disables the share rows" inputs ""
check "the soak asserts an accepted share after the extra reboot" grep -Fq '_ru_accepted_share "soak: after the update and the extra reboot"' "$HERE/realupgrade-legs.sh"
check "the upgrade leg asserts an accepted share before the update" grep -Fq '_ru_accepted_share "upgrade: before the update"' "$HERE/phases/realupgrade.sh"
driven() (
    BROKEN=$1 CLOCK=0 OS_RUN_SUITE=1
    shift
    # shellcheck source=tests/os/phases/realupgrade.sh
    source "$HERE/phases/realupgrade.sh"
    VM=vm ip=192.0.2.9 RU_TAG=v0
    : >"$TMP/trace"
    ok() { echo ok >>"$TMP/trace"; }
    bad() { echo bad >>"$TMP/trace"; }
    date() { echo "$CLOCK"; }
    sleep() { CLOCK=$((CLOCK + $1)); }
    wait_serial() { case "$1" in *"$BROKEN"*) return 1 ;; esac }
    virsh() {
        echo "virsh $1" >>"$TMP/trace"
        [ "$1" != domstate ] || { [ "$BROKEN" = shutdown ] && echo running || echo 'shut off'; }
    }
    _wait_dhcp_ip() { :; }
    _ru_wait_state() { :; }
    _ru_tls_snapshot() { [ "$BROKEN" = ula ] && echo 'f|DNS:a' || echo 'f|DNS:a,IPAddress:FD00:2463:0:0:0:0:0:1'; }
    _ru_install_candidate() {
        echo install >>"$TMP/trace"
        return 1
    }
    _ru_save_failure() { :; }
    "$@"
)
bad_rows() { grep -c '^bad$' "$TMP/trace"; }
check "a healthy old guest is aged" driven none _ru_age_guest
check "aging power cycles the old guest" grep -q '^virsh start$' "$TMP/trace"
for step in 'consensus cached' ula shutdown 'present at boot'; do
    refuses "aging fails on: $step" driven "$step" _ru_age_guest
    eq "one bad row on: $step" 1 "$(bad_rows)"
done
refuses "negctl stops without the late ULA" driven ula _ru_negctl_leg
eq "negctl installs nothing before the late ULA" "0 1" "$(grep -c '^install$' "$TMP/trace") $(bad_rows)"
driven none _ru_negctl_leg >/dev/null 2>&1
check "negctl installs once the late ULA is served" grep -q '^install$' "$TMP/trace"

share_row() {
    _ru_state() { state_seq; }
    _ru_accepted_share window
}
{
    workers online 0
    workers online 1
} >"$TMP/states"
check "a new accepted share passes its row" driven none share_row
eq "the passing share row is ok" ok "$(cat "$TMP/trace")"
workers online 7 >"$TMP/states"
refuses "a window with no new share fails its row" driven none share_row
eq "the failing share row is bad" bad "$(cat "$TMP/trace")"

run_legs() {
    _ru_prepare() { :; }
    _ru_cleanup() { :; }
    info() { :; }
    it_skip_leg() { echo "skip $3" >>"$TMP/trace"; }
    _ru_leg_run() { echo "shares=$RU_SHARES" >>"$TMP/trace"; }
    export PITHEAD_OS_MONERO_NODE_HOST=n PITHEAD_OS_MONERO_RPC_PORT=1 PITHEAD_OS_MONERO_ZMQ_PORT=2 PITHEAD_OS_TARI_NODE_HOST=t PITHEAD_OS_TARI_GRPC_PORT="$1"
    _ru_run upgrade,soak
}
driven none run_legs 3
eq "reserved nodes switch the share rows on" shares=1 "$(cat "$TMP/trace")"
driven none run_legs ""
eq "no reserved nodes is one counted skip and no share rows" "skip missing
shares=0" "$(cat "$TMP/trace")"

G="$TMP/guest"
mkdir -p "$G/bin" "$G/data/tor" "$G/data/tls"
: >"$G/pithead"
chmod +x "$G/pithead"
printf 'consensus\n' >"$G/data/tor/cached-microdesc-consensus"
printf '{"dashboard":{"host":"%s"}}\n' "$REALUPGRADE_HOST_NAME" >"$G/config.json"
printf '#!/bin/sh\n' >"$G/bin/chown"
printf '#!/bin/sh\n' >"$G/bin/sleep"
printf '#!/bin/sh\n[ "$1" = -4 ] && { echo "default via 192.0.2.254 dev eth7"; exit; }\necho "$@" >>"%s/ip.log"\n' "$G" >"$G/bin/ip"
printf '#!/bin/sh\n: >"%s/watched"\n' "$G" >"$G/bin/systemctl"
printf '#!/bin/sh\n[ ! -e "%s/watched" ] || echo "IP Address:FD00:2463:0:0:0:0:0:1"\n' "$G" >"$G/bin/openssl"
chmod +x "$G/bin/"*
realupgrade_seed_script | sed -e "s#^D=/data/pithead\$#D=$G#" -e "s#/etc/pithead-realupgrade-base#$G/base#" >"$G/seed"
printf 'http://192.0.2.1:8932' >"$G/base"
seeded=$(PATH="$G/bin:$PATH" sh "$G/seed" 2>&1)
eq "the seed reports the warm Tor directory it booted with and the cached consensus" "realupgrade-seed: tor directory present at boot
realupgrade-seed: tor consensus cached" "$seeded"
eq "the seed adds the late ULA on the default interface once the box is renamed" "-6 address replace $REALUPGRADE_LATE_ULA/128 dev eth7" "$(cat "$G/ip.log" 2>/dev/null)"
rm -f "$G/watched" "$G/ip.log"
printf '{"dashboard":{"host":"other"}}\n' >"$G/config.json"
printf '#!/bin/sh\nprintf '\''{"dashboard":{"host":"%s"}}'\'' >"%s/config.json"\n' "$REALUPGRADE_HOST_NAME" "$G" >"$G/bin/sleep"
printf '#!/bin/sh\n[ "$1" = -4 ] && { echo "default via 192.0.2.254 dev eth7"; exit; }\njq -r .dashboard.host "%s/config.json" >>"%s/ip.log"\n' "$G" "$G" >"$G/bin/ip"
PATH="$G/bin:$PATH" sh "$G/seed" >/dev/null 2>&1
eq "the seed holds the late ULA back until the box has its pinned name" "$REALUPGRADE_HOST_NAME" "$(cat "$G/ip.log" 2>/dev/null)"
check "the seed unit prints to the serial console" grep -q 'StandardOutput=journal+console' <(realupgrade_seed_unit)
check "the upgrade leg ages the guest before it installs the candidate" bash -c 'sed -n "/^_ru_upgrade_leg()/,/^}/p" "$1" | grep -n "_ru_age_guest\|_ru_install_candidate" | head -n1 | grep -q _ru_age_guest' _ "$HERE/phases/realupgrade.sh"
mkroot() {
    mkdir -p "$1/etc/rauc" "$1/etc/systemd/system"
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/k.pem" -out "$1/etc/rauc/keyring.pem" -days 2 -subj "/CN=release" 2>/dev/null
}
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/tk.pem" -out "$TMP/test-cert.pem" -days 2 -subj "/CN=test" 2>/dev/null
mkroot "$TMP/root"
cp "$TMP/root/etc/rauc/keyring.pem" "$TMP/release-before.pem"
check "patching a root succeeds" realupgrade_patch_root "$TMP/root" "$TMP/test-cert.pem" http://192.0.2.1:8932 "$TMP/manifest.json"
eq "the keyring now holds two certs" 2 "$(grep -c 'BEGIN CERTIFICATE' "$TMP/root/etc/rauc/keyring.pem")"
check "the release cert is still first and byte-identical" bash -c 'head -c "$(wc -c <"$1")" "$2" | cmp -s - "$1"' _ "$TMP/release-before.pem" "$TMP/root/etc/rauc/keyring.pem"
check "the test cert was appended" bash -c 'tail -c "$(wc -c <"$1")" "$2" | cmp -s - "$1"' _ "$TMP/test-cert.pem" "$TMP/root/etc/rauc/keyring.pem"
check "the seed unit is enabled" test -L "$TMP/root/etc/systemd/system/multi-user.target.wants/$REALUPGRADE_SEED_UNIT"
check "the seed script is executable" test -x "$TMP/root/usr/local/sbin/pithead-realupgrade-seed"
check "the seed script parses" sh -n "$TMP/root/usr/local/sbin/pithead-realupgrade-seed"
eq "the seam base is planted" http://192.0.2.1:8932 "$(cat "$TMP/root/etc/pithead-realupgrade-base")"
eq "the manifest records the keyring change" "1 2" "$(jq -r '"\(.keyring_certs_before) \(.keyring_certs_after)"' "$TMP/manifest.json")"
eq "the scratch root carries the marker that opens the update test seam" realupgrade "$(cat "$TMP/root/etc/pithead-test-marker")"
eq "the manifest lists every planted path" 7 "$(jq '.planted | unique | length' "$TMP/manifest.json")"
check "the manifest names the test marker" jq -e '.planted | index("/etc/pithead-test-marker")' "$TMP/manifest.json"
check "every planted path exists in the root" bash -c 'jq -r ".planted[]" "$1" | while read -r p; do [ -e "$2$p" ] || [ -L "$2$p" ] || exit 1; done' _ "$TMP/manifest.json" "$TMP/root"
mkdir -p "$TMP/bare/etc/systemd/system"
refuses "a root with no keyring is refused" realupgrade_patch_root "$TMP/bare" "$TMP/test-cert.pem" http://192.0.2.1:8932 "$TMP/m2.json"
mkroot "$TMP/root2"
: >"$TMP/empty.pem"
refuses "an empty test cert is refused" realupgrade_patch_root "$TMP/root2" "$TMP/empty.pem" http://192.0.2.1:8932 "$TMP/m3.json"
eq "a refused patch leaves the keyring alone" 1 "$(grep -c 'BEGIN CERTIFICATE' "$TMP/root2/etc/rauc/keyring.pem")"
mkroot "$TMP/root3"
mkdir "$TMP/root3/etc/pithead-test-marker"
refuses "a root whose test marker cannot be written is refused" realupgrade_patch_root "$TMP/root3" "$TMP/test-cert.pem" http://192.0.2.1:8932 "$TMP/m4.json"
mkroot "$TMP/root4"
printf 'outside\n' >"$TMP/outside"
ln -s "$TMP/outside" "$TMP/root4/etc/pithead-test-marker"
refuses "a root whose test marker is a symlink is refused" realupgrade_patch_root "$TMP/root4" "$TMP/test-cert.pem" http://192.0.2.1:8932 "$TMP/m5.json"
eq "a symlinked test marker leaves its target alone" outside "$(cat "$TMP/outside")"
check "a refused test marker writes no manifest" bash -c '[ ! -e "$1" ] && [ ! -e "$2" ]' _ "$TMP/m4.json" "$TMP/m5.json"

head -c 4096 /dev/urandom >"$TMP/payload"
openssl cms -sign -binary -outform DER -signer "$TMP/test-cert.pem" -inkey "$TMP/tk.pem" -in "$TMP/payload" -out "$TMP/sig.der" 2>/dev/null
sigsize=$(wc -c <"$TMP/sig.der" | tr -d ' ')
{
    cat "$TMP/payload" "$TMP/sig.der"
    printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x' 0 0 0 0 $((sigsize >> 24 & 255)) $((sigsize >> 16 & 255)) $((sigsize >> 8 & 255)) $((sigsize & 255)))"
} >"$TMP/bundle.raucb"
check "the signer certificate is read out of a bundle" realupgrade_bundle_cert "$TMP/bundle.raucb" "$TMP/signer.pem"
check "the extracted certificate is the signing certificate" bash -c 'diff <(openssl x509 -in "$1" -noout -fingerprint) <(openssl x509 -in "$2" -noout -fingerprint)' _ "$TMP/test-cert.pem" "$TMP/signer.pem"
refuses "a bundle with a bad size trailer is refused" realupgrade_bundle_cert "$TMP/payload" "$TMP/none.pem"
eq "the scratch root now claims the debug variant the candidate carries" debug "$(tr -d '\n' <"$TMP/root/etc/pithead-variant")"
good='{"verdict":{"outcome":"rolled_back","interrupted":true,"blocking":["interrupted before the update was verified"]}}'
v202='{"verdict":{"outcome":"rolled_back","from":"2.0.2","to":"2.0.3","blocking":[]}}'
eq "the cause row is a skip on an N-2 without the fixes" skip "$(realupgrade_cause_row v2.0.2 "$v202")"
eq "the cause row passes on a fixed build that names the cause" pass "$(realupgrade_cause_row v2.0.3 "$good")"
eq "the cause row fails on a fixed build with the v2.0.2 verdict shape" fail "$(realupgrade_cause_row v2.0.3 "$v202")"
eq "the cause row fails without the interrupted flag" fail "$(realupgrade_cause_row v2.0.3 '{"verdict":{"outcome":"rolled_back","blocking":["interrupted before the update was verified"]}}')"
eq "the cause row fails on an updated verdict" fail "$(realupgrade_cause_row v2.0.3 '{"verdict":{"outcome":"updated"}}')"
check "a skipped cause row is a counted missing skip, never an info line" grep -Fq 'skip) it_skip_leg "negctl rollback cause on $RU_TAG (#3909/#3910)" "$REALUPGRADE_CAUSE_SKIP_REASON" missing ;;' "$HERE/realupgrade-legs.sh"
refuses "the cause row is never reported as info" grep -Eq 'info "negctl.*(cause|#3909)' "$HERE/realupgrade-legs.sh"
eq "the skip reason names the missing input and the tracking issue" "the N-2 image predates v2.0.3, the first build with the #3909/#3910 fixes (#4338)" "$REALUPGRADE_CAUSE_SKIP_REASON"
RUN="$HERE/run.sh"
check "the rollback cause needle is the text pithead-boot records" grep -Fq "$REALUPGRADE_ROLLBACK_CAUSE" "$HERE/../../os/overlay/pithead-boot"
check "run.sh usage line lists the phase" grep -Fq '|crossupdate|realupgrade|realupgrade-main|realupgrade-negctl|stack|' "$RUN"
check "run.sh dispatches the phase" grep -Fq 'realupgrade) _run_phase realupgrade phase_realupgrade ;;' "$RUN"
check "run.sh dispatches the split phases to their own legs" bash -c 'grep -Fq "realupgrade-main) _run_phase realupgrade-main phase_realupgrade_main ;;" "$1" && grep -Fq "realupgrade-negctl) _run_phase realupgrade-negctl phase_realupgrade_negctl ;;" "$2"' _ "$RUN" "$RUN"
refuses "no realupgrade phase is in the all arm" bash -c 'sed -n "/^all)/,/;;/p" "$1" | grep -q realupgrade' _ "$RUN"
check "the main split runs upgrade and soak only" grep -Fq 'phase_realupgrade_main() { _ru_run upgrade,soak; }' "$HERE/phases/realupgrade.sh"
check "the negctl split runs the negative control only" grep -Fq 'phase_realupgrade_negctl() { _ru_run negctl; }' "$HERE/phases/realupgrade.sh"

[ "$FAILS" -eq 0 ] || {
    printf '%d realupgrade selftest check(s) failed\n' "$FAILS" >&2
    exit 1
}
printf 'realupgrade selftest: all checks passed\n'
