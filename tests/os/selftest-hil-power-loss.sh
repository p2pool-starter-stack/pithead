#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/hil/lib.sh"
DRIVER="$HERE/hil/power-loss.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

mkconf() {
    local d="$1"
    mkdir -p "$d"
    echo on >"$d/outlet"
    echo A >"$d/slot"
    echo 100 >"$d/height"
    echo 0 >"$d/progress"
    : >"$d/cut"
    printf 'fake-target fake\n' >"$d/allow"
    cat >"$d/conf" <<CONF
HIL_TARGET=fake-target
HIL_OUTLET_BACKEND=fake
HIL_DASHBOARD_URL=http://127.0.0.1:9/
HIL_SLOT_CMD=slot
HIL_UPDATE_CMD=update
HIL_PROGRESS_CMD=progress
HIL_MINING_CMD=mining
HIL_HEIGHT_CMD=height
HIL_DOCTOR_CMD=doctor
HIL_MSR_CMD=msr
HIL_HASHRATE_CMD=hashrate
HIL_RIG_MODEL=m1
HIL_BASELINE_FILE=$d/baseline
HIL_SSH_OPTS="-F /dev/null"
HIL_POLL_SLEEP=0
HIL_BOOT_TIMEOUT=2
HIL_CUT_SECONDS=0
HIL_WRITE_TIMEOUT=2
CONF
    printf '# model hashrate\nm1 1000\nm0 0\nm2 1000 1\nm3 1000 x\n' >"$d/baseline"
}

run() {
    local mode="$1" cmd="$2" d="$TMP/$1-$2"
    rm -rf "$d"
    mkconf "$d"
    case "$mode" in
    zerobase) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m0/' "$d/conf" ;;
    tight) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m2/' "$d/conf" ;;
    badtol) sed -i 's/^HIL_RIG_MODEL=.*/HIL_RIG_MODEL=m3/' "$d/conf" ;;
    esac
    OUT=$(
        env HIL_ALLOWLIST="$d/allow" HIL_ACK_TEST_HARDWARE=yes LIB="$LIB" FAKE_MODE="$mode" FAKE_DIR="$d" bash -c '
            . "$LIB"
            outlet_fake_off() { echo off >"$FAKE_DIR/outlet"; echo cut >>"$FAKE_DIR/cut"; }
            outlet_fake_on() {
                [ "$FAKE_MODE" = onfail ] && return 1
                [ "$FAKE_MODE" = norestore ] || echo on >"$FAKE_DIR/outlet"
            }
            hil_start_update() {
                if [ "$FAKE_MODE" = fastupdate ]; then (exit 0) & else (exec sleep 30) & fi
                HIL_UPDATE_PID=$!
                echo "$HIL_UPDATE_PID" >"$FAKE_DIR/updpid"
            }
            hil_wait_back() { [ "$(cat "$FAKE_DIR/outlet")" = on ] && [ "$FAKE_MODE" != nodash ]; }
            hil_ssh() {
                local o
                o=$(cat "$FAKE_DIR/outlet")
                [ "$o" = on ] || return 255
                [ "$FAKE_MODE" = brick ] && [ -s "$FAKE_DIR/cut" ] && return 255
                case "$1" in
                true) return 0 ;;
                slot) if [ "$FAKE_MODE" = wrongslot ] && [ -s "$FAKE_DIR/cut" ]; then echo B; else cat "$FAKE_DIR/slot"; fi ;;
                progress)
                    [ "$FAKE_MODE" = stuck ] && { echo "1 100"; return 0; }
                    p=$(cat "$FAKE_DIR/progress")
                    echo $((p + 20)) >"$FAKE_DIR/progress"
                    echo "$p 100"
                    ;;
                mining) [ "$FAKE_MODE" = nomining ] && [ -s "$FAKE_DIR/cut" ] && return 1; return 0 ;;
                height) if [ "$FAKE_MODE" = regress ] && [ -s "$FAKE_DIR/cut" ]; then echo 50; else cat "$FAKE_DIR/height"; fi ;;
                doctor) case "$FAKE_MODE" in
                    nohuge) echo "{\"summary\":{\"fail\":0},\"checks\":[{\"status\":\"warn\",\"message\":\"HugePages_Total is 0\"}]}" ;;
                    *) echo "{\"summary\":{\"fail\":0},\"checks\":[{\"status\":\"ok\",\"message\":\"HugePages reserved: 3072 total\"}]}" ;;
                    esac ;;
                msr) [ "$FAKE_MODE" != nomsr ] ;;
                hashrate) case "$FAKE_MODE" in slow) echo 800 ;; *) echo 1050 ;; esac ;;
                esac
            }
            hil_main "$1" "$2"
        ' fake "$cmd" "$d/conf" 2>&1
    ) && RC=0 || RC=$?
}

expect() {
    run "$1" "$2"
    [ "$RC" = "$3" ] || fail "$1/$2: rc=$RC want $3: $OUT"
    grep -qF -- "$4" <<<"$OUT" || fail "$1/$2: output lacks '$4': $OUT"
    printf 'PASS: %s %s -> %s\n' "$1" "$2" "$3"
}

expect good update-cuts 0 'RESULT: PASS (update-cuts)'
[ "$(grep -c 'PASS: cut@' <<<"$OUT")" = 3 ] || fail "good: expected three cuts: $OUT"
[ "$(wc -l <"$TMP/good-update-cuts/cut")" = 3 ] || fail "good: expected three outlet cuts"
expect brick update-cuts 1 'no SSH after power restore'
expect norestore update-cuts 1 'no SSH after power restore'
expect wrongslot update-cuts 1 'booted slot changed'
expect nodash update-cuts 1 'dashboard did not serve'
expect stuck update-cuts 1 'never reached 60 percent'
for m in good stuck; do
    if kill -0 "$(cat "$TMP/$m-update-cuts/updpid")" 2>/dev/null; then fail "$m: the update process was left running"; fi
done
expect fastupdate update-cuts 1 'update finished before the cut point'
expect onfail update-cuts 2 'OUTLET STILL OFF'
expect good mining-cut 0 'height 100 -> 100'
expect nomining mining-cut 1 'not mining again'
expect regress mining-cut 1 'height regressed'
expect good rig-check 0 'RESULT: PASS (rig-check)'
expect nohuge rig-check 1 'HugePages reserved'
expect nomsr rig-check 1 'MSR probe failed'
expect slow rig-check 1 'outside'
expect zerobase rig-check 1 'no positive baseline'
expect tight rig-check 1 'outside'
expect badtol rig-check 1 'invalid tolerance'

guard() {
    local variant="$1" d="$TMP/guard-$1" rc=0 out key
    mkconf "$d"
    sed -i 's/^HIL_OUTLET_BACKEND=.*/HIL_OUTLET_BACKEND=cmd/' "$d/conf"
    printf "HIL_OUTLET_OFF_CMD='touch %s/touched'\nHIL_OUTLET_ON_CMD=true\n" "$d" >>"$d/conf"
    key=$(env HIL_OUTLET_BACKEND=cmd HIL_OUTLET_OFF_CMD="touch $d/touched" HIL_OUTLET_ON_CMD=true bash -c '. "$0"; hil_outlet_key' "$LIB")
    printf 'fake-target %s\n' "$key" >"$d/allow"
    local ack=yes allow="$d/allow" want="allowlist pair"
    case "$variant" in
    notlisted) echo 'HIL_TARGET=prod-box' >>"$d/conf" ;;
    otheroutlet) printf 'fake-target cmd:0000000000000000\n' >"$d/allow" ;;
    prefix) printf 'fake-target-2 %s\n' "$key" >"$d/allow" ;;
    noack)
        ack=""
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
    missingvar)
        sed -i '/^HIL_PROGRESS_CMD=/d' "$d/conf"
        want="HIL_PROGRESS_CMD is not set"
        ;;
    control)
        out=$(env HIL_ALLOWLIST="$allow" HIL_ACK_TEST_HARDWARE=yes LIB="$LIB" CONF="$d/conf" bash -c '. "$LIB"; . "$CONF"; HIL_ALLOWLIST_ENV="$HIL_ALLOWLIST"; HIL_ACK_ENV=yes; hil_check_target' 2>&1) ||
            fail "guard control refused a valid cmd-backend pair: $out"
        [ ! -e "$d/touched" ] || fail "guard control touched the outlet"
        printf 'PASS: guard control accepted a valid pair\n'
        return
        ;;
    esac
    out=$(env HIL_ALLOWLIST="$allow" HIL_ACK_TEST_HARDWARE="$ack" bash "$DRIVER" update-cuts "$d/conf" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "guard $variant: rc=$rc want 2: $out"
    grep -qF -- "$want" <<<"$out" || fail "guard $variant refused for the wrong reason (want '$want'): $out"
    [ ! -e "$d/touched" ] || fail "guard $variant touched the outlet"
    printf 'PASS: guard %s refused\n' "$variant"
}
for v in control notlisted otheroutlet prefix noack noallow badopts aliased proxied nocuts missingvar; do guard "$v"; done

wait_back() {
    env LIB="$LIB" CODE="$1" bash -c '
        . "$LIB"
        curl() { printf "%s" "$CODE"; }
        HIL_DASHBOARD_URL=http://x HIL_BOOT_TIMEOUT=1 HIL_POLL_SLEEP=0
        hil_wait_back
    '
}
wait_back 200 || fail "hil_wait_back refused a 200"
! wait_back 503 || fail "hil_wait_back accepted a 503"
printf 'PASS: dashboard probe\n'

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
