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
cat >"$BIN/ssh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" = -G ] && exec "$REAL_SSH" "$@"; done
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done
shift 2
cmd="$*"
d="$FAKE_DIR"
m="$FAKE_MODE"
[ "$(cat "$d/outlet")" = on ] || exit 255
reb=0
[ "$(cat "$d/boots")" -gt 0 ] && reb=1
[ "$m" = brick ] && [ "$reb" = 1 ] && exit 255
alive() { [ -s "$d/updpid" ] && kill -0 "$(cat "$d/updpid")" 2>/dev/null; }
case "$cmd" in
'cat /proc/sys/kernel/random/boot_id') echo "boot-$(cat "$d/boots")" ;;
slot) if [ "$m" = wrongslot ] && [ "$reb" = 1 ]; then echo B; else echo A; fi ;;
update)
    echo "$$" >"$d/updpid"
    exec sleep 300
    ;;
progress)
    [ "$m" = hang ] && alive && exec sleep 300
    w=$(cat "$d/written")
    if alive && [ "$m" != stall ]; then
        case "$m" in overshoot) step=330 ;; completed) step=1000 ;; *) step=5 ;; esac
        w=$((w + step))
        [ "$w" -le 1000 ] || w=1000
        echo "$w" >"$d/written"
    fi
    echo "$((3000 + w)) 1000"
    ;;
writing) [ "$m" != idle ] && alive ;;
mining)
    [ "$m" = slowprobe ] && [ "$reb" = 1 ] && sleep 3
    if [ "$m" = nomining ] && [ "$reb" = 1 ]; then echo 0; else echo 1000.5; fi
    ;;
height) if [ "$m" = regress ] && [ "$reb" = 1 ]; then echo 50; else echo 100; fi ;;
doctor)
    if [ "$m" = nohuge ]; then
        echo '{"summary":{"fail":0},"checks":[{"status":"warn","message":"HugePages_Total is 0"}]}'
    else
        echo '{"summary":{"fail":0},"checks":[{"status":"ok","message":"HugePages reserved: 3072 total"}]}'
    fi
    ;;
msr) [ "$m" != nomsr ] ;;
hashrate)
    case "$m" in
    slow) echo 800 ;;
    hashfail)
        echo 1050
        exit 1
        ;;
    *) echo 1050 ;;
    esac
    ;;
*) exit 127 ;;
esac
EOF
cat >"$BIN/fake-outlet" <<'EOF'
#!/usr/bin/env bash
d="$FAKE_DIR"
m="$FAKE_MODE"
case "$1" in
off)
    [ "$m" = noreboot ] && exit 0
    echo off >"$d/outlet"
    echo cut >>"$d/cuts"
    ;;
on)
    case "$m" in
    onfail) exit 1 ;;
    onhang)
        if [ ! -e "$d/hung" ]; then
            touch "$d/hung"
            exec sleep 300
        fi
        ;;
    onterm)
        if [ ! -e "$d/termed" ]; then
            touch "$d/termed"
            kill -TERM "$(cat "$d/driverpid")"
            exit 1
        fi
        ;;
    noreboot | norestore) exit 0 ;;
    esac
    if [ "$(cat "$d/outlet")" = off ]; then
        echo on >"$d/outlet"
        echo $(($(cat "$d/boots") + 1)) >"$d/boots"
        echo 0 >"$d/written"
    fi
    ;;
esac
EOF
cat >"$BIN/curl" <<'EOF'
#!/usr/bin/env bash
if [ "$(cat "$FAKE_DIR/outlet")" != on ]; then
    printf '000'
    exit 7
fi
case "$FAKE_MODE" in nodash) printf '502' ;; login) printf '401' ;; *) printf '200' ;; esac
EOF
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
HIL_WRITE_TIMEOUT=5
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
    rigrole) sed -i 's/^HIL_ROLE=.*/HIL_ROLE=rig/; /^HIL_HEIGHT_CMD=/d' "$d/conf" ;;
    noheight) sed -i '/^HIL_HEIGHT_CMD=/d' "$d/conf" ;;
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
    printf 'PASS: guard %s refused\n' "$variant"
}
for v in notlisted otheroutlet prefix noack noallow badopts aliased proxied nocuts zerocut fullcut writabledir missingvar emptyon noon noroleset writableconf writableallow; do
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
