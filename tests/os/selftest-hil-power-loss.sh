#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/hil/lib.sh"
DRIVER="$HERE/hil/power-loss.sh"
TMP="$(mktemp -d)"
chmod 700 "$TMP"
BIN="$TMP/bin"
REAL_SSH="$(command -v ssh)"
export REAL_SSH
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
cleanup() {
    local p
    for p in "$TMP"/*/updpid; do
        if [ -s "$p" ]; then kill "$(cat "$p")" 2>/dev/null || true; fi
    done
    rm -rf "$TMP"
}
trap cleanup EXIT

mkdir -p "$BIN"
cp "$HERE/hil/fake-ssh.sh" "$BIN/ssh"
cp "$HERE/hil/fake-outlet.sh" "$BIN/fake-outlet"
cp "$HERE/hil/fake-curl.sh" "$BIN/curl"
chmod +x "$BIN/ssh" "$BIN/fake-outlet" "$BIN/curl"

key_of() {
    env -i PATH="$PATH" bash -c '. "$1"; . "$2"; hil_outlet_key' _ "$LIB" "$1"
}

mkconf() {
    local d="$1"
    mkdir -p "$d"
    chmod 700 "$d"
    echo on >"$d/outlet"
    echo 0 >"$d/boots"
    echo 0 >"$d/written"
    cat >"$d/conf" <<CONF
HIL_TARGET=fake-target
HIL_ROLE=appliance
HIL_OUTLET_BACKEND=cmd
HIL_OUTLET_OFF_CMD='fake-outlet off'
HIL_OUTLET_ON_CMD='fake-outlet on'
HIL_SSH_OPTS='-F /dev/null'
HIL_DASHBOARD_URL=http://dash.test/
HIL_SLOT_CMD=slot
HIL_UPDATE_CMD=update
HIL_PROGRESS_CMD=progress
HIL_WRITING_CMD=writing
HIL_MINING_CMD=mining
HIL_HEIGHT_CMD=height
HIL_DOCTOR_CMD=doctor
HIL_MSR_CMD=msr
HIL_HASHRATE_CMD=hashrate
HIL_RIG_MODEL=m1
HIL_BASELINE_FILE=$d/baseline
HIL_POLL_SLEEP=0
HIL_BOOT_TIMEOUT=2
HIL_PROBE_TIMEOUT=5
HIL_CUT_SECONDS=0
HIL_WRITE_TIMEOUT=45
HIL_OUTLET_TIMEOUT=1
CONF
    printf '# model hashrate\nm1 1000\nm0 0\nm2 1000 1\nm3 1000 x\n' >"$d/baseline"
    printf 'fake-target %s\n' "$(key_of "$d/conf")" >"$d/allow"
    chmod 600 "$d/conf" "$d/allow"
}

drive() {
    local d="$1" mode="$2"
    shift 2
    env PATH="$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE="$mode" HIL_ALLOWLIST="$d/allow" HIL_ACK_TEST_HARDWARE=yes \
        timeout 60 bash "$DRIVER" "$@"
}

prep() {
    local mode="$1" cmd="$2" d="$TMP/$1-$2"
    rm -rf "$d"
    mkconf "$d"
    case "$mode" in
    zerobase) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m0/' "$d/conf" ;;
    tight) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m2/' "$d/conf" ;;
    badtol) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m3/' "$d/conf" ;;
    absentmodel) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=absent/' "$d/conf" ;;
    rigrole) sed -i 's/^HIL_ROLE=.*/HIL_ROLE=rig/; /^HIL_HEIGHT_CMD=/d' "$d/conf" ;;
    noheight) sed -i '/^HIL_HEIGHT_CMD=/d' "$d/conf" ;;
    stall | hang) sed -i 's/^HIL_WRITE_TIMEOUT=.*/HIL_WRITE_TIMEOUT=5/' "$d/conf" ;;
    esac
    D="$d"
}

expect() {
    prep "$1" "$2"
    OUT=$(drive "$D" "$1" "$2" "$D/conf" 2>&1) && RC=0 || RC=$?
    [ "$RC" = "$3" ] || fail "$1/$2: rc=$RC want $3: $OUT"
    grep -qF -- "$4" <<<"$OUT" || fail "$1/$2: output lacks '$4': $OUT"
    printf 'PASS: %s %s -> %s\n' "$1" "$2" "$3"
}

update_gone() {
    local p
    p=$(cat "$1/updpid")
    if kill -0 "$p" 2>/dev/null; then fail "$2: the update ssh process $p was left running"; fi
}

expect good update-cuts 0 'RESULT: PASS (update-cuts)'
for c in '60 (observed 60%)' '85 (observed 85%)' '99 (observed 99%)'; do
    grep -qF "PASS: cut@$c" <<<"$OUT" || fail "good: no cut at $c: $OUT"
done
[ "$(wc -l <"$D/cuts")" = 3 ] || fail "good: expected three outlet cuts"
[ "$(cat "$D/boots")" = 3 ] || fail "good: expected three boots"
update_gone "$D" good
expect login update-cuts 0 'RESULT: PASS (update-cuts)'
expect brick update-cuts 1 'no new boot answered'
expect norestore update-cuts 1 'no new boot answered'
expect noreboot update-cuts 1 'never lost power'
expect wrongslot update-cuts 1 'booted slot changed'
expect nodash update-cuts 1 'dashboard did not answer'
expect stall update-cuts 1 'never reached 60 percent'
update_gone "$D" stall
expect hang update-cuts 1 'never reached 60 percent'
expect overshoot update-cuts 1 'missed the cut point (observed 99%'
expect completed update-cuts 1 'had completed (observed 100%)'
expect idle update-cuts 1 'no longer writing'
expect onhang update-cuts 0 'RESULT: PASS (update-cuts)'
[ -e "$D/hung" ] || fail "onhang: the fixture never hung"
expect onfail update-cuts 2 'OUTLET STILL OFF after 3 attempts'
[ "$(cat "$D/outlet")" = off ] || fail "onfail: fixture outlet should still be off"
update_gone "$D" onfail

prep onterm update-cuts
d="$D"
env PATH="$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE=onterm HIL_ALLOWLIST="$d/allow" HIL_ACK_TEST_HARDWARE=yes \
    bash "$DRIVER" update-cuts "$d/conf" >"$d/out" 2>&1 &
echo "$!" >"$d/driverpid"
rc=0
wait "$!" || rc=$?
[ -e "$d/termed" ] || fail "onterm: the fixture never sent TERM"
[ "$rc" = 130 ] || fail "onterm: rc=$rc want 130: $(cat "$d/out")"
[ "$(cat "$d/outlet")" = on ] || fail "onterm: the outlet was left off"
[ "$(wc -l <"$d/cuts")" = 1 ] || fail "onterm: the run cut power again after the interrupt"
grep -q 'outlet is back on' "$d/out" || fail "onterm: no interrupt notice: $(cat "$d/out")"
printf 'PASS: onterm update-cuts -> 130 (TERM during restore deferred until power is back)\n'

prep stall update-cuts
d="$D"
sed -i 's/^HIL_WRITE_TIMEOUT=.*/HIL_WRITE_TIMEOUT=60/' "$d/conf"
env PATH="$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE=stall HIL_ALLOWLIST="$d/allow" HIL_ACK_TEST_HARDWARE=yes \
    bash "$DRIVER" update-cuts "$d/conf" >"$d/out" 2>&1 &
dpid=$!
for _ in $(seq 100); do
    [ -s "$d/updpid" ] && break
    sleep 0.1
done
[ -s "$d/updpid" ] || fail "interrupt: the update never started"
kill -TERM "$dpid"
rc=0
wait "$dpid" || rc=$?
[ "$rc" = 130 ] || fail "interrupt: rc=$rc want 130"
update_gone "$d" interrupt
printf 'PASS: interrupt during the progress poll ends the update ssh\n'

d="$TMP/abort"
mkconf "$d"
env PATH="$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE=good LIB="$LIB" CONF="$d/conf" bash -c '
    . "$LIB"
    . "$CONF"
    hil_defaults
    hil_start_update
    for _ in $(seq 100); do
        [ -s "$FAKE_DIR/updpid" ] && break
        sleep 0.1
    done
    exit 3
' || true
[ -s "$d/updpid" ] || fail "abort: the update never started"
update_gone "$d" abort
printf 'PASS: an abort after the update starts ends the update ssh\n'

expect good mining-cut 0 'height 100 -> 100'
expect rigrole mining-cut 0 'hashing again unaided'
grep -q height <<<"$OUT" && fail "rigrole: a rig run reported a height"
expect noreboot mining-cut 1 'never lost power'
expect nomining mining-cut 1 'not hashing again'
expect slowprobe mining-cut 1 'not hashing again'
expect regress mining-cut 1 'height regressed'
expect noheight mining-cut 2 'HIL_HEIGHT_CMD is not set'
expect good rig-check 0 'RESULT: PASS (rig-check)'
expect nohuge rig-check 1 'HugePages reserved'
expect nomsr rig-check 1 'MSR probe failed'
expect slow rig-check 1 'outside'
expect hashfail rig-check 1 'hashrate command failed'
expect zerobase rig-check 1 'no positive baseline'
expect tight rig-check 1 'outside'
expect badtol rig-check 1 'invalid tolerance'
expect absentmodel rig-check 1 'no positive baseline recorded'

guard() {
    local variant="$1" d="$TMP/guard-$1" rc=0 out ack=yes allow want="allowlist pair"
    rm -rf "$d"
    mkconf "$d"
    allow="$d/allow"
    case "$variant" in
    notlisted) sed -i 's/^HIL_TARGET=.*/HIL_TARGET=prod-box/' "$d/conf" ;;
    otheroutlet) printf 'fake-target cmd:0000000000000000\n' >"$d/allow" ;;
    prefix) sed -i 's/^fake-target /fake-target-2 /' "$d/allow" ;;
    noack)
        ack=""
        echo 'HIL_ACK_TEST_HARDWARE=yes' >>"$d/conf"
        want=HIL_ACK_TEST_HARDWARE
        ;;
    noallow)
        allow=""
        want=HIL_ALLOWLIST
        ;;
    badopts)
        echo 'HIL_SSH_OPTS="-o HostName=prod-box"' >>"$d/conf"
        want="may not redirect"
        ;;
    aliased)
        printf 'Host fake-target\n  HostName prod-box\n' >"$d/sshcfg"
        echo "HIL_SSH_OPTS=\"-F $d/sshcfg\"" >>"$d/conf"
        want="ssh resolves the target"
        ;;
    proxied)
        printf 'Host fake-target\n  ProxyJump jump.test\n' >"$d/sshcfg"
        echo "HIL_SSH_OPTS=\"-F $d/sshcfg\"" >>"$d/conf"
        want="through a proxy"
        ;;
    nocuts)
        echo 'HIL_CUT_PERCENTS=""' >>"$d/conf"
        want="HIL_CUT_PERCENTS"
        ;;
    leadzero)
        echo 'HIL_CUT_PERCENTS="08 60"' >>"$d/conf"
        want="from 1 to 99"
        ;;
    badslack)
        echo 'HIL_CUT_SLACK=2.5' >>"$d/conf"
        want="HIL_CUT_SLACK must be"
        ;;
    zerotries)
        echo 'HIL_RESTORE_TRIES=0' >>"$d/conf"
        want="HIL_RESTORE_TRIES must be a whole number of at least 1"
        ;;
    zerooutlet)
        echo 'HIL_OUTLET_TIMEOUT=0' >>"$d/conf"
        want="HIL_OUTLET_TIMEOUT must be a whole number of at least 1"
        ;;
    badpoll)
        echo 'HIL_POLL_SLEEP=abc' >>"$d/conf"
        want="HIL_POLL_SLEEP must be a number"
        ;;
    badtolpct)
        echo 'HIL_TOLERANCE_PCT=x' >>"$d/conf"
        want="HIL_TOLERANCE_PCT must be a number"
        ;;
    halfbackend)
        printf '%s\n' 'HIL_OUTLET_BACKEND=half' 'outlet_half_key() { echo half:1; }' 'outlet_half_off() { fake-outlet off; }' >>"$d/conf"
        printf 'fake-target half:1\n' >"$d/allow"
        want="defines no outlet_half_on"
        ;;
    badwrite)
        echo 'HIL_WRITE_TIMEOUT=30m' >>"$d/conf"
        want="HIL_WRITE_TIMEOUT must be"
        ;;
    zerocut)
        echo 'HIL_CUT_PERCENTS="0 60"' >>"$d/conf"
        want="from 1 to 99"
        ;;
    fullcut)
        echo 'HIL_CUT_PERCENTS="60 100"' >>"$d/conf"
        want="from 1 to 99"
        ;;
    writabledir)
        chmod 770 "$d"
        want="directory is writable by group or others"
        ;;
    missingvar)
        sed -i '/^HIL_PROGRESS_CMD=/d' "$d/conf"
        want="HIL_PROGRESS_CMD is not set"
        ;;
    emptyon)
        echo "HIL_OUTLET_ON_CMD=''" >>"$d/conf"
        want="incomplete outlet configuration"
        ;;
    noon)
        sed -i '/^HIL_OUTLET_ON_CMD=/d' "$d/conf"
        want="incomplete outlet configuration"
        ;;
    noroleset)
        sed -i '/^HIL_ROLE=/d' "$d/conf"
        want="HIL_ROLE must be"
        ;;
    writableconf)
        chmod 660 "$d/conf"
        want="config file is writable by group or others"
        ;;
    writableallow)
        chmod 662 "$d/allow"
        want="allowlist is writable by group or others"
        ;;
    esac
    local cmd=update-cuts
    [ "$variant" != noroleset ] || cmd=mining-cut
    out=$(env PATH="$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE=good HIL_ALLOWLIST="$allow" HIL_ACK_TEST_HARDWARE="$ack" \
        timeout 60 bash "$DRIVER" "$cmd" "$d/conf" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "guard $variant: rc=$rc want 2: $out"
    grep -qF -- "$want" <<<"$out" || fail "guard $variant refused for the wrong reason (want '$want'): $out"
    [ ! -e "$d/cuts" ] && [ "$(cat "$d/outlet")" = on ] || fail "guard $variant touched the outlet"
    [ ! -e "$d/updpid" ] || fail "guard $variant started the update"
    printf 'PASS: guard %s refused\n' "$variant"
}
for v in notlisted otheroutlet prefix noack noallow badopts aliased proxied nocuts leadzero badslack badwrite zerotries zerooutlet badpoll badtolpct halfbackend zerocut fullcut writabledir missingvar emptyon noon noroleset writableconf writableallow; do
    guard "$v"
done

d="$TMP/barename"
mkconf "$d"
mkdir -p "$TMP/decoy"
printf 'HIL_TARGET=prod-box\n' >"$TMP/decoy/conf"
out=$(cd "$d" && env PATH="$TMP/decoy:$BIN:$PATH" FAKE_DIR="$d" FAKE_MODE=good HIL_ALLOWLIST=allow HIL_ACK_TEST_HARDWARE=yes \
    timeout 60 bash "$DRIVER" rig-check conf 2>&1) || fail "barename: the run did not use ./conf: $out"
printf 'PASS: a bare config name sources the checked file, not one on PATH\n'

k1=$(env -i HIL_OUTLET_BACKEND=cmd HIL_OUTLET_OFF_CMD=$'a\nb' HIL_OUTLET_ON_CMD=c bash -c '. "$0"; hil_outlet_key' "$LIB")
k2=$(env -i HIL_OUTLET_BACKEND=cmd HIL_OUTLET_OFF_CMD=a HIL_OUTLET_ON_CMD=$'b\nc' bash -c '. "$0"; hil_outlet_key' "$LIB")
[ -n "$k1" ] && [ "$k1" != "$k2" ] || fail "moving a line between the off and on commands kept the key ($k1)"
printf 'PASS: the cmd outlet key encodes the command pair unambiguously\n'

shelly_log="$TMP/shelly.log"
env SHELLY_LOG="$shelly_log" LIB="$LIB" bash -c '
    . "$LIB"
    curl() { printf "%s\n" "${@: -1}" >>"$SHELLY_LOG"; }
    HIL_OUTLET_BACKEND=shelly HIL_OUTLET_HOST=outlet.test HIL_OUTLET_CHANNEL=1
    outlet_off
    outlet_on
' || fail "shelly adapter failed"
printf '%s\n' 'http://outlet.test/relay/1?turn=off' 'http://outlet.test/relay/1?turn=on' | cmp -s - "$shelly_log" ||
    fail "shelly adapter URLs wrong: $(cat "$shelly_log")"
printf 'PASS: shelly adapter\n'
printf 'PASS: hil power-loss harness\n'
