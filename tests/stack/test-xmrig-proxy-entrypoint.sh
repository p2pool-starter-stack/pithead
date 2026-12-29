# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== unit: xmrig-proxy wrapper entrypoint argv (#152/#261) =="
XP_ENTRY="$ROOT/build/xmrig-proxy/entrypoint.sh"
xp_argv() {
    local d
    mk_tmpdir d
    printf '#!/bin/sh\nfor a in "$@"; do printf "[%%s]" "$a"; done\n' >"$d/xmrig-proxy"
    chmod +x "$d/xmrig-proxy"
    PATH="$d:$PATH" ENTRYPOINT_RUN_DIR="$d" PROXY_STRATUM_PASSWORD="$1" sh "$XP_ENTRY" --http-no-restricted --donate-level=0
    rm -rf "$d"
}
assert_eq "xmrig-proxy entrypoint: unset password appends no flag (#152)" \
    "$(xp_argv '')" "[--http-no-restricted][--donate-level=0]"
assert_eq "xmrig-proxy entrypoint: set password appends --access-password (#152)" \
    "$(xp_argv 's3cret')" "[--http-no-restricted][--donate-level=0][--access-password=s3cret]"
xp_tls_argv() {
    local d
    mk_tmpdir d
    printf '#!/bin/sh\nfor a in "$@"; do printf "[%%s]" "$a"; done\n' >"$d/xmrig-proxy"
    chmod +x "$d/xmrig-proxy"
    PATH="$d:$PATH" ENTRYPOINT_RUN_DIR="$d" PROXY_STRATUM_PASSWORD='' PROXY_STRATUM_TLS="$1" PROXY_TLS_MOUNT="$2" sh "$XP_ENTRY" -b 0.0.0.0:3333
    rm -rf "$d"
}
mk_tmpdir XPTLS
printf 'cert' >"$XPTLS/cert.pem"
printf 'key' >"$XPTLS/key.pem"
assert_eq "xmrig-proxy entrypoint: TLS on + keypair appends the cert flags (#261)" \
    "$(xp_tls_argv true "$XPTLS")" "[-b][0.0.0.0:3333][--tls-cert=$XPTLS/cert.pem][--tls-cert-key=$XPTLS/key.pem]"
assert_eq "xmrig-proxy entrypoint: TLS off appends nothing (#261)" \
    "$(xp_tls_argv false "$XPTLS")" "[-b][0.0.0.0:3333]"
rm -f "$XPTLS/key.pem"
assert_eq "xmrig-proxy entrypoint: TLS on but keypair incomplete appends nothing (#261)" \
    "$(xp_tls_argv true "$XPTLS")" "[-b][0.0.0.0:3333]"
rm -rf "$XPTLS"
xp_tls_err() {
    { xp_tls_argv "$1" "$2" >/dev/null; } 2>&1
}
mk_tmpdir XPTLS
assert_eq "xmrig-proxy entrypoint: TLS on with no key pair starts with the same argv" \
    "$(xp_tls_argv true "$XPTLS" 2>/dev/null)" "[-b][0.0.0.0:3333]"
assert_eq "xmrig-proxy entrypoint: TLS on with no key pair and a closed stderr starts with the same argv" \
    "$(xp_tls_argv true "$XPTLS" 2>&-)" "[-b][0.0.0.0:3333]"
_xp_err=$(xp_tls_err true "$XPTLS")
assert_eq "xmrig-proxy entrypoint: TLS on with no key pair prints one line" "$(printf '%s\n' "$_xp_err" | grep -c .)" 1
assert_contains "xmrig-proxy entrypoint: no key pair names both files" "$_xp_err" "missing: $XPTLS/cert.pem and $XPTLS/key.pem"
assert_contains "xmrig-proxy entrypoint: no key pair says it starts without TLS" "$_xp_err" "starting without TLS"
assert_contains "xmrig-proxy entrypoint: no key pair names apply" "$_xp_err" "./pithead apply"
assert_eq "xmrig-proxy entrypoint: TLS off with no key pair prints nothing" "$(xp_tls_err false "$XPTLS")" ""
printf 'key' >"$XPTLS/key.pem"
_xp_err=$(xp_tls_err true "$XPTLS")
assert_contains "xmrig-proxy entrypoint: missing cert is named" "$_xp_err" "missing: $XPTLS/cert.pem"
assert_not_contains "xmrig-proxy entrypoint: present key is not named" "$_xp_err" "key.pem"
assert_eq "xmrig-proxy entrypoint: TLS on with only the key starts with the same argv" \
    "$(xp_tls_argv true "$XPTLS" 2>/dev/null)" "[-b][0.0.0.0:3333]"
printf 'cert' >"$XPTLS/cert.pem"
assert_eq "xmrig-proxy entrypoint: TLS on with the key pair prints nothing" "$(xp_tls_err true "$XPTLS")" ""
rm -f "$XPTLS/key.pem"
_xp_err=$(xp_tls_err true "$XPTLS")
assert_contains "xmrig-proxy entrypoint: missing key is named" "$_xp_err" "missing: $XPTLS/key.pem"
assert_not_contains "xmrig-proxy entrypoint: present cert is not named" "$_xp_err" "cert.pem"
rm -f "$XPTLS/cert.pem"
rmdir "$XPTLS"

echo "== unit: a new stratum key pair restarts a running xmrig-proxy (#4668) =="
mk_tmpdir XPK
mkdir -p "$XPK/bin" "$XPK/tls"
cat >"$XPK/bin/docker" <<'DK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$XPK_LOG"
[ "$1" != inspect ] || { echo "${PROXY_RUNNING:-true}"; exit 0; }
DK
cat >"$XPK/bin/openssl" <<'OS'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    case "$1" in -keyout) : >"$2" ;; -out) : >"$2" ;; esac
    shift
done
OS
chmod +x "$XPK/bin/docker" "$XPK/bin/openssl"
xpk_ensure() {
    : >"$XPK_LOG"
    rm -f "$XPK/tls/cert.pem" "$XPK/tls/key.pem"
    (cd "$XPK" && PATH="$XPK/bin:$PATH" XPK_LOG="$XPK_LOG" PROXY_RUNNING="$1" bash -Eeuo pipefail -c \
        'source "$1"; ensure_owner() { :; }; STRATUM_TLS=true PROXY_TLS_DIR="$2" ensure_stratum_tls_cert' _ "$STACK" "$XPK/tls") >"$XPK/ensure.out" 2>&1
}
XPK_LOG="$XPK/docker.log"
xpk_ensure true
assert_rc "ensure_stratum_tls_cert runs with a running proxy" "$?" 0
assert_eq "ensure_stratum_tls_cert wrote the pair" "$(test -f "$XPK/tls/cert.pem" && test -f "$XPK/tls/key.pem" && echo yes)" yes
assert_contains "new key pair restarts a running xmrig-proxy" "$(cat "$XPK_LOG")" "compose restart xmrig-proxy"
xpk_ensure false
assert_not_contains "new key pair leaves a stopped xmrig-proxy alone" "$(cat "$XPK_LOG")" "compose restart"
: >"$XPK_LOG"
(cd "$XPK" && PATH="$XPK/bin:$PATH" XPK_LOG="$XPK_LOG" bash -Eeuo pipefail -c \
    'source "$1"; ensure_owner() { :; }; STRATUM_TLS=true PROXY_TLS_DIR="$2" ensure_stratum_tls_cert' _ "$STACK" "$XPK/tls") >"$XPK/ensure.out" 2>&1
assert_rc "ensure_stratum_tls_cert runs with an existing pair" "$?" 0
assert_eq "an existing key pair restarts nothing" "$(cat "$XPK_LOG")" ""
unset XPK XPK_LOG

echo "== p2pool and xmrig-proxy entrypoints rate-limit only their known retry lines (#4159) =="
RL_BIN="$SANDBOX/retry-filter/bin"
RL_CLOCK="$SANDBOX/retry-filter/clock"
RL_RUN="$SANDBOX/retry-filter/run"
mkdir -p "$RL_BIN" "$RL_CLOCK" "$RL_RUN"
cat >"$RL_BIN/emit" <<'STUB'
#!/bin/sh
for i in 1 2 3 4 5; do echo "$RL_RETRY"; echo "$RL_OTHER"; done
echo "ERROR real failure"
echo "$RL_RETRY" >&2
echo "partial-no-newline" | tr -d '\n'
exit "${RL_EXIT:-0}"
STUB
cat >"$RL_BIN/pairs" <<'STUB'
#!/bin/sh
for i in 1 2 3 4 5; do echo "$RL_RETRY"; echo "$RL_OTHER"; done
STUB
cat >"$RL_BIN/drain" <<'STUB'
#!/bin/sh
terms=0
trap 'terms=$((terms + 1)); echo "$terms" >"$RL_STATE/terms"; [ "$terms" -lt "${RL_TERMS:-1}" ] || { echo term >"$RL_STATE/termfile"; echo "stopping on TERM"; exit 5; }' TERM
echo $$ >"$RL_STATE/pidfile"
(
    i=0
    while [ ! -e "$RL_STATE/release" ] && [ "$i" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done
) &
while :; do sleep 0.1; done
STUB
cat >"$RL_BIN/exitcode" <<'STUB'
#!/bin/sh
trap 'sleep 0.5; exit "$RL_EXITCODE"' TERM
echo $$ >"$RL_STATE/pidfile"
while :; do sleep 0.1; done
STUB
cat >"$RL_BIN/window" <<'STUB'
#!/bin/sh
trap : TERM
echo $$ >"$RL_STATE/pidfile"
i=0
while [ ! -e "$RL_STATE/release" ] && [ "$i" -lt 500 ]; do
    sleep 0.02
    i=$((i + 1))
done
exit "$RL_EXITCODE"
STUB
cat >"$RL_BIN/gone-before-check" <<'STUB'
kill() {
    if [ "$1" = -0 ]; then
        : >"$RL_STATE/release"
        for _ in $(seq 1 100); do
            builtin kill -0 "$2" 2>/dev/null || break
            sleep 0.05
        done
    fi
    builtin kill "$@"
}
STUB
cat >"$RL_BIN/ticks" <<'STUB'
#!/bin/sh
echo $$ >"$RL_STATE/pidfile"
i=0
while [ "$i" -lt 100 ]; do
    echo tick 2>/dev/null || exit 141
    sleep 0.05
    i=$((i + 1))
done
STUB
cat >"$RL_CLOCK/date" <<'STUB'
#!/bin/sh
read -r now <"$RL_NOW"
tail -n +2 "$RL_NOW" >"$RL_NOW.next"
mv "$RL_NOW.next" "$RL_NOW"
echo "$now"
STUB
chmod +x "$RL_BIN/emit" "$RL_BIN/pairs" "$RL_BIN/drain" "$RL_BIN/exitcode" "$RL_BIN/window" "$RL_BIN/ticks" "$RL_CLOCK/date"
rl_shown() {
    local line shown=""
    while IFS= read -r line; do
        case $line in
        "$1") shown="$shown R" ;;
        "$2") shown="$shown O" ;;
        "[$3] "*" similar lines hidden in the last minute")
            line=${line#"[$3] "}
            shown="$shown H${line%% *}"
            ;;
        esac
    done
    printf '%s' "${shown# }"
}
rl_once="" rl_other="" rl_hidden="" rl_err="" rl_tail="" rl_rc="" rl_term="" rl_again="" rl_drain="" rl_many="" rl_pipe="" rl_exitcode="" rl_window=""
rl_esc=$(printf '\033')
for svc in p2pool xmrig-proxy; do
    cp "$RL_BIN/emit" "$RL_BIN/$svc"
    case $svc in
    p2pool)
        retry="NOTICE  ${rl_esc}[0;36m2026-12-12 10:00:00.0000${rl_esc}[0m ${rl_esc}[0;90mP2Pool ${rl_esc}[0mmonerod is busy syncing, trying again in 1 second${rl_esc}[0m
NOTICE  ${rl_esc}[0;36m2026-12-12 10:00:01.0000${rl_esc}[0m ${rl_esc}[0;90mP2Pool ${rl_esc}[0mmonerod is not synchronized, trying again in 1 second${rl_esc}[0m"
        other="WARNING ${rl_esc}[0;36m2026-12-12 10:00:02.0000${rl_esc}[0m ${rl_esc}[0;90mP2Pool ${rl_esc}[1;33mget_info RPC request to host 172.28.0.25:18081 failed: Error (empty response), trying again in 1 second${rl_esc}[0m"
        ;;
    *)
        retry="[2026-12-12 10:00:00.000]  ${rl_esc}[1;37mnet     ${rl_esc}[0m 10.0.0.1:3333 ${rl_esc}[0;31mconnect error: ${rl_esc}[0m${rl_esc}[1;31m\"connection refused\"${rl_esc}[0m"
        other="[2026-12-12 10:00:01.000]  ${rl_esc}[1;37mnet     ${rl_esc}[0m 10.0.0.1:3333 ${rl_esc}[0;31mread error: ${rl_esc}[0m${rl_esc}[1;31m\"connection refused\"${rl_esc}[0m"
        ;;
    esac
    rl_sh='bash'
    [ "$svc" != xmrig-proxy ] || rl_sh='sh'
    out=$(PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_RETRY="$retry" RL_OTHER="$other" RL_EXIT=7 "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" --flag 2>&1)
    rc=$?
    rl_once="$rl_once $svc:$(printf '%s\n' "$out" | grep -cF -e "$retry")"
    rl_other="$rl_other $svc:$(printf '%s\n' "$out" | grep -cF -e "$other")"
    rl_hidden="$rl_hidden $svc:$(printf '%s\n' "$out" | sed -n 's/^\[.*\] \([0-9]*\) similar lines hidden in the last minute$/\1/p' | tr '\n' ,)"
    rl_err="$rl_err $svc:$(printf '%s\n' "$out" | grep -c 'ERROR real failure')"
    rl_tail="$rl_tail $svc:$(printf '%s\n' "$out" | grep -c 'partial-no-newline')"
    rl_rc="$rl_rc $svc:$rc"
    cp "$RL_BIN/pairs" "$RL_BIN/$svc"
    printf '%s\n' 1000 1001 1059 1060 1060 1061 1119 1120 500 501 >"$RL_RUN/now"
    rl_first=${retry%%$'\n'*}
    out=$(PATH="$RL_CLOCK:$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_NOW="$RL_RUN/now" RL_RETRY="$rl_first" RL_OTHER="$other" "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" 2>&1)
    rl_again="$rl_again $svc:$(printf '%s\n' "$out" | rl_shown "$rl_first" "$other" "$svc")"
    rm -f "$RL_RUN/pidfile" "$RL_RUN/termfile" "$RL_RUN/release"
    cp "$RL_BIN/drain" "$RL_BIN/$svc"
    PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_STATE="$RL_RUN" "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" >"$RL_RUN/drain.out" 2>&1 &
    rl_pid=$!
    for _ in $(seq 1 50); do
        [ -s "$RL_RUN/pidfile" ] && [ -L "$RL_RUN/$svc.proc" ] && break
        sleep 0.1
    done
    rl_daemon=$(cat "$RL_RUN/pidfile" 2>/dev/null)
    rl_same=no
    [ "$(readlink "$RL_RUN/$svc.proc")" = "/proc/$rl_daemon" ] && rl_same=yes
    kill -TERM "$rl_pid" 2>/dev/null
    for _ in $(seq 1 50); do
        kill -0 "$rl_daemon" 2>/dev/null || break
        sleep 0.1
    done
    kill -TERM "$rl_pid" 2>/dev/null
    sleep 0.3
    rl_held=no
    kill -0 "$rl_pid" 2>/dev/null && rl_held=yes
    : >"$RL_RUN/release"
    wait "$rl_pid" 2>/dev/null
    rl_drain="$rl_drain $svc:$rl_held:$?:$(grep -c 'stopping on TERM' "$RL_RUN/drain.out")"
    rl_term="$rl_term $svc:$rl_same:$(cat "$RL_RUN/termfile" 2>/dev/null)"
    rm -f "$RL_RUN/pidfile" "$RL_RUN/terms"
    PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_STATE="$RL_RUN" RL_TERMS=5 "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" >/dev/null 2>&1 &
    rl_pid=$!
    for _ in $(seq 1 50); do
        [ -s "$RL_RUN/pidfile" ] && break
        sleep 0.1
    done
    for rl_n in 1 2 3 4 5; do
        kill -TERM "$rl_pid" 2>/dev/null
        for _ in $(seq 1 50); do
            [ "$(cat "$RL_RUN/terms" 2>/dev/null)" = "$rl_n" ] && break
            sleep 0.05
        done
    done
    wait "$rl_pid" 2>/dev/null
    rl_many="$rl_many $svc:$?:$(cat "$RL_RUN/terms" 2>/dev/null)"
    rm -f "$RL_RUN/pidfile"
    cp "$RL_BIN/exitcode" "$RL_BIN/$svc"
    for rl_code in 255 127 200; do
        rm -f "$RL_RUN/pidfile"
        PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_STATE="$RL_RUN" RL_EXITCODE="$rl_code" "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" >/dev/null 2>&1 &
        rl_pid=$!
        for _ in $(seq 1 50); do
            [ -s "$RL_RUN/pidfile" ] && break
            sleep 0.1
        done
        kill -TERM "$rl_pid" 2>/dev/null
        wait "$rl_pid" 2>/dev/null
        rl_exitcode="$rl_exitcode $svc:$rl_code:$?"
    done
    cp "$RL_BIN/window" "$RL_BIN/$svc"
    for rl_code in 5 255 127; do
        rm -f "$RL_RUN/pidfile" "$RL_RUN/release"
        BASH_ENV="$RL_BIN/gone-before-check" PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_STATE="$RL_RUN" RL_EXITCODE="$rl_code" bash "$ROOT/build/$svc/entrypoint.sh" >/dev/null 2>&1 &
        rl_pid=$!
        for _ in $(seq 1 50); do
            [ -s "$RL_RUN/pidfile" ] && break
            sleep 0.1
        done
        for _ in $(seq 1 50); do
            [ -e "$RL_RUN/release" ] && break
            kill -TERM "$rl_pid" 2>/dev/null
            sleep 0.1
        done
        wait "$rl_pid" 2>/dev/null
        rl_window="$rl_window $svc:$rl_code:$?"
    done
    rm -f "$RL_RUN/release"
    rm -f "$RL_RUN/pidfile"
    cp "$RL_BIN/ticks" "$RL_BIN/$svc"
    PATH="$RL_BIN:$PATH" ENTRYPOINT_RUN_DIR="$RL_RUN" RL_STATE="$RL_RUN" "$rl_sh" "$ROOT/build/$svc/entrypoint.sh" >/dev/null 2>&1 &
    rl_pid=$!
    for _ in $(seq 1 50); do
        [ -s "$RL_RUN/pidfile" ] && break
        sleep 0.1
    done
    rl_daemon=$(cat "$RL_RUN/pidfile" 2>/dev/null)
    for rl_child in $(pgrep -P "$rl_pid"); do
        [ "$rl_child" = "$rl_daemon" ] || kill -KILL "$rl_child" 2>/dev/null
    done
    wait "$rl_pid" 2>/dev/null
    rl_pipe="$rl_pipe $svc:$?"
done
assert_eq "known retry line shows once per minute" "${rl_once# }" "p2pool:1 xmrig-proxy:1"
assert_eq "another retry line shows once per minute on its own limit" "${rl_other# }" "p2pool:1 xmrig-proxy:1"
assert_eq "hidden repeats are counted per limit" "${rl_hidden# }" "p2pool:11,4, xmrig-proxy:5,4,"
assert_eq "a retry line hidden at 59 seconds shows again at 60 after its hidden count, and again when the clock steps back" "${rl_again# }" "p2pool:R O H1 R H1 O H1 R H1 O xmrig-proxy:R O H1 R H1 O H1 R H1 O"
assert_eq "a non-retry error line passes through" "${rl_err# }" "p2pool:1 xmrig-proxy:1"
assert_eq "a final line without a newline passes through" "${rl_tail# }" "p2pool:1 xmrig-proxy:1"
assert_eq "the child's exit status propagates" "${rl_rc# }" "p2pool:7 xmrig-proxy:7"
assert_eq "the proc link names the daemon and TERM to the wrapper reaches it" "${rl_term# }" "p2pool:yes:term xmrig-proxy:yes:term"
assert_eq "a second stop signal during the drain keeps waiting and exits with the daemon's status" "${rl_drain# }" "p2pool:yes:5:1 xmrig-proxy:yes:5:1"
assert_eq "a dead filter breaks the daemon's next write instead of blocking it" "${rl_pipe# }" "p2pool:141 xmrig-proxy:141"
assert_eq "five stop signals while the daemon is still stopping are all forwarded and end with its status" "${rl_many# }" "p2pool:5:5 xmrig-proxy:5:5"
assert_eq "a daemon that exits 255 or 127 on TERM keeps its status, and one that exits 200 keeps it after the daemon is seen gone" "${rl_exitcode# }" "p2pool:255:255 p2pool:127:127 p2pool:200:200 xmrig-proxy:255:255 xmrig-proxy:127:127 xmrig-proxy:200:200"
assert_eq "a daemon already gone at the first check after a stop signal, both wrappers under bash: exit 5 is still collected, and 255 or 127 reads as the stop signal's status" "${rl_window# }" "p2pool:5:5 p2pool:255:143 p2pool:127:143 xmrig-proxy:5:5 xmrig-proxy:255:143 xmrig-proxy:127:143"
