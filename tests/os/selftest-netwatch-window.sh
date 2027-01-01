#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
PASS=0
FAIL=0
skips=""
ok() {
    PASS=$((PASS + 1))
    printf '  \033[1;32m✓\033[0m %s\n' "${1:-}"
}
bad() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1" >&2
}
info() { printf '%s\n' "$*" >>"$work/info"; }
it_warn() { :; }
it_err() { printf 'ERR: %s\n' "$1" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }
it_skip_leg() {
    skips="${skips:+$skips|}$1|$3"
    printf '  ! skipped leg %s (%s)\n' "$1" "$3"
}
_ssh() {
    case "${1:-}" in
    *journalctl*)
        [ "${JOURNAL_DOWN:-0}" = 1 ] && return 255
        printf 'Set time: 2026-01-01 00:00:01\nSet time: 2026-01-01 00:00:02\nSet time: 2026-01-01 00:00:03\nSet time: 2026-01-01 00:00:04\n'
        ;;
    *) cat "$work/ssh-out" 2>/dev/null ;;
    esac
}
getent() {
    [ "${DNS_DOWN:-0}" = 1 ] && return 2
    case "$1" in
    ahostsv4) printf '203.0.113.7     %s\n' 'STREAM www.debian.org' DGRAM RAW ;;
    *) printf '2001:db8::7     www.debian.org\n' ;;
    esac
}
plain() { sed $'s/\033\\[[0-9;]*m//g'; }
ip=192.168.122.99
SCRIPT_DIR="$HERE"
HOST_SCRATCH="$work/scratch"
# shellcheck source=tests/os/netwatch-window.sh
source "$HERE/netwatch-window.sh" || exit 1

docker() {
    case "${1:-}" in
    info | image) return 0 ;;
    rm) printf 'rm\n' >>"$work/engine-calls" ;;
    build) return 0 ;;
    esac
    return 1
}

cat >"$work/cli" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
cmd="$1"
out="$3"
case "$cmd" in
start)
    mkdir -p "$out"
    printf 'NW_PREFIX=172.28.0\nNW_TOR_IP=172.28.0.25\nNW_BOX_IP=\nNW_VANTAGE_IP=%s\nNW_STARTED=x\n' "$5" >"$out/meta.env"
    if [ "${NW_STUB_BRIDGE:-0}" = 1 ]; then printf 'tcp\t192.168.122.1\t192.168.122.1\t443\t1333\n' >"$out/flows.tsv"; elif [ "${NW_STUB_EMPTY:-0}" = 1 ]; then printf 'tcp\\t10.0.0.5\\t8.8.8.8\\t443\\t2\\n' >"$out/flows.tsv"; else printf 'tcp\t192.168.122.99\t140.211.10.1\t443\t4\n' >"$out/flows.tsv"; fi
    ;;
stop)
    if [ "${NW_STUB_STOP:-0}" = 1 ]; then exit 2; fi
    exit 0
    ;;
verify)
    [ "${NW_MODE:-}" = perimeter ] || {
        printf 'stub: verify lost the perimeter vantage\n' >&2
        exit 2
    }
    [ -n "${NW_RESOLVER_IP:-}" ] || {
        printf 'stub: verify lost the resolver\n' >&2
        exit 2
    }
    case "${NW_STUB_VERIFY:-clean}" in
    clean)
        printf 'netwatch: 5 unique flows observed\nnetwatch: every observed flow is permitted by the config.\n'
        ;;
    die)
        printf 'netwatch: verify needs --config config.json\n' >&2
        exit 2
        ;;
    unexpected)
        printf 'netwatch: 3 unique flows observed\nnetwatch: 1 UNEXPECTED flow(s):\n  tcp 192.168.122.99 -> 203.0.113.7:80  x18  [CLEARNET-PLAINTEXT-HTTP-egress]\n  tcp 192.168.122.99 -> 198.51.100.9:80  x1  [CLEARNET-PLAINTEXT-HTTP-egress]\n'
        exit 1
        ;;
    dead)
        printf 'netwatch: NO FLOWS RECORDED — the capture is dead, not the network clean.\n' >&2
        exit 2
        ;;
    esac
    ;;
esac
EOF
NW_CLI="$work/cli"
printf '{}\n' >"$work/ssh-out"

row=$(netwatch_verdict_row "w" 0 "detail")
case "$row" in *✓*non-required*) ok ;; *) bad "the clean verdict row is not a green non-required row: $row" ;; esac
row=$(netwatch_verdict_row "w" 1 "detail")
case "$row" in *✗*non-required*) ok ;; *) bad "the unexpected-flow row is not red: $row" ;; esac
row=$(netwatch_verdict_row "w" 2 "detail")
case "$row" in *✗*DEAD*) ok ;; *) bad "the dead-capture row is not a red DEAD row: $row" ;; esac
[ "$FAIL" = 0 ] && [ "$PASS" = 3 ] && ok "verdict rows never touch the phase counters" ||
    bad "verdict rows changed PASS/FAIL (pass=$PASS fail=$FAIL)"

have() { return 1; }
skips=""
netwatch_window_start "engineless window" >/dev/null 2>&1
[ -z "${NW_WINDOW:-}" ] && ok "a host with no engine records no capture" || bad "a capture started without an engine"
case "$skips" in *"engineless window window|missing"*) ok ;; *) bad "the engineless start did not skip as missing: skips=$skips" ;; esac
out=$(netwatch_window_stop "engineless window" 2>&1)
[ -z "$out" ] && ok "stopping a never-started window records nothing" || bad "stop of an unstarted window emitted: $out"
have() { command -v "$1" >/dev/null 2>&1; }

out=$(netwatch_window_start "first boot (Test)" 2>&1 && netwatch_window_stop "first boot (Test)" 2>&1)
out=$(plain <<<"$out")
case "$out" in *"✓ netwatch first boot (Test): 5 recorded flows"*) ok ;; *) bad "the clean window row is missing: $out" ;; esac
case "$out" in *"NON-REQUIRED"*) bad "the clean row must not read as required" ;; *) ok ;; esac
meta="$HOST_SCRATCH/pithead-netwatch/first-boot-Test-/meta.env"
grep -qx 'NW_BOX_IP=192.168.122.99' "$meta" && ok "stop recorded the live guest address in the capture metadata" ||
    bad "meta.env never learned the guest address: $(tr '\n' ' ' <"$meta" 2>/dev/null)"

export NW_STUB_VERIFY=unexpected
out=$(netwatch_window_start "u" 2>&1 && netwatch_window_stop "u" 2>&1 | plain)
case "$out" in *"✗ netwatch u (non-required leg, #4988): 1 unexpected flow(s) among 3 recorded"*) ok ;; *) bad "the unexpected-flow window row is wrong: $out" ;; esac
redacted=$(printf '%s\n' "$out" | sed -E 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ipv4>/g')
flow='netwatch unexpected: tcp src <ipv4> dst <ipv4> port 80'
grep -qxF "     $flow events 18 [CLEARNET-PLAINTEXT-HTTP-egress] dst-host: www.debian.org" <<<"$redacted" && ok "a flow to the clock-check host is still named after address redaction" ||
    bad "the matched flow is not named after address redaction: $redacted"
grep -qxF "     $flow events 1 [CLEARNET-PLAINTEXT-HTTP-egress]" <<<"$redacted" && ok "a flow to another destination is attributed to nothing" ||
    bad "the unmatched flow was labelled or lost: $redacted"
context="     netwatch context: 4 htpdate 'Set time:' line(s) in the guest setup journals in this window (attributes no flow)"
[ "$(grep -cxF "$context" <<<"$out")" = 1 ] && ok "the htpdate runs are reported once, as window context" ||
    bad "the htpdate window context is missing or repeated: $out"
out=$(
    JOURNAL_DOWN=1
    netwatch_window_start "j" 2>&1 && netwatch_window_stop "j" 2>&1 | plain
)
grep -qxF '     netwatch context: guest setup journals not read, htpdate runs in this window unknown' <<<"$out" && ok "a failed journal read says so" ||
    bad "a failed journal read was not reported as unread: $out"
out=$(
    DNS_DOWN=1
    netwatch_window_start "n" 2>&1 && netwatch_window_stop "n" 2>&1 | plain
)
grep -qxF '     netwatch context: www.debian.org not resolved on the KVM host, no flow could be matched to it' <<<"$out" && ok "a failed clock-check host lookup says so" ||
    bad "a failed clock-check host lookup was silent: $out"
export NW_STUB_VERIFY=dead
out=$(netwatch_window_start "d" 2>&1 && netwatch_window_stop "d" 2>&1 | plain)
case "$out" in *"DEAD CAPTURE — no flows at all were recorded"*) ok ;; *) bad "the dead-capture window row is wrong: $out" ;; esac
export NW_STUB_STOP=1
out=$(netwatch_window_start "s" 2>&1 && netwatch_window_stop "s" 2>&1 | plain)
case "$out" in *"DEAD CAPTURE — the recorder was not recording until the window closed"*) ok ;; *) bad "the stopped-recorder row is wrong: $out" ;; esac
unset NW_STUB_STOP
export NW_STUB_VERIFY=die
out=$(netwatch_window_start "k" 2>&1 && netwatch_window_stop "k" 2>&1 | plain)
case "$out" in *"could not judge the capture: netwatch: verify needs --config config.json"*) ok ;; *) bad "a classifier refusal is mislabelled as a dead capture: $out" ;; esac
case "$out" in *"no flows at all"*) bad "a classifier refusal claimed an empty capture: $out" ;; *) ok ;; esac
unset NW_STUB_VERIFY
export NW_STUB_EMPTY=1 NW_STUB_VERIFY=dead
: >"$work/info"
netwatch_window_start "e" >/dev/null 2>&1 && netwatch_window_stop "e" >/dev/null 2>&1
grep -qx 'netwatch: 0 of 1 recorded flows touch the guest or the virbr0 subnet; the rest is bench-side host traffic, including the host talking to its own bridge address' "$work/info" &&
    ok "a capture with nothing in scope reports a clean 0 of 1" || bad "the scope line is garbled: $(cat "$work/info")"
unset NW_STUB_EMPTY NW_STUB_VERIFY
export NW_STUB_BRIDGE=1 NW_STUB_VERIFY=dead
: >"$work/info"
netwatch_window_start "bridge" >/dev/null 2>&1 && netwatch_window_stop "bridge" >/dev/null 2>&1
grep -qx 'netwatch: 0 of 1 recorded flows touch the guest or the virbr0 subnet; the rest is bench-side host traffic, including the host talking to its own bridge address' "$work/info" &&
    ok "a bridge-to-bridge flow leaves the verdict but its number is still printed" || bad "the bridge-to-bridge flow was judged or its number was not printed: $(cat "$work/info")"
unset NW_STUB_BRIDGE NW_STUB_VERIFY
: >"$work/engine-calls"
out=$(
    netwatch_window_start "a" >/dev/null 2>&1
    NW_WINDOW=a
    netwatch_window_abort 2>&1 | plain
)
case "$out" in *"✗ netwatch a (non-required leg, #4988): DEAD CAPTURE — the phase ended before the window closed"*) ok ;; *) bad "an unclosed window printed no aborted row: $out" ;; esac
netwatch_window_start "a2" >/dev/null 2>&1
: >"$work/engine-calls"
netwatch_window_abort >/dev/null 2>&1
[ -z "${NW_WINDOW:-}" ] && grep -q rm "$work/engine-calls" && ok "an abort tears the recorder container down and closes the window" ||
    bad "the abort left the recorder or the window behind (NW_WINDOW=${NW_WINDOW:-} calls=$(cat "$work/engine-calls"))"
out=$(netwatch_window_abort 2>&1)
[ -z "$out" ] && ok "an abort with no open window records nothing" || bad "abort of no window emitted: $out"
[ "$FAIL" = 0 ] && ok "red netwatch rows never entered the phase counters (fail=$FAIL)" || bad "netwatch rows leaked into FAIL: $FAIL"

htpdate_row() {
    (
        HTP_ENABLED=$1 HTP_ACTIVE=$2
        _ssh() { case "$1" in *is-enabled*) echo "$HTP_ENABLED" ;; *) echo "$HTP_ACTIVE" ;; esac }
        netwatch_htpdate_row 2>&1 | plain
    )
}
for st in masked:inactive disabled:inactive; do
    row=$(htpdate_row "${st%:*}" "${st#*:}")
    case "$row" in *"✓ htpdate daemon is ${st%:*} and inactive"*) ok ;; *) bad "the htpdate row refused $st: $row" ;; esac
done
for st in enabled:active enabled:inactive masked:active :; do
    row=$(htpdate_row "${st%:*}" "${st#*:}")
    case "$row" in "FAIL: htpdate daemon may poll"*) ok ;; *) bad "the htpdate row passed $st: $row" ;; esac
done
printf '{}\n' >"$work/ssh-out"

NW_MINING_MINUTES=0 out=$(netwatch_mining_hour "Test role" 2>&1 | plain)
case "$out" in *"✓ netwatch one hour of mining (Test role): 5 recorded flows"*) ok ;; *) bad "the zero-minute mining-hour row is wrong: $out" ;; esac

printf 'tcp\t10.0.0.5\t8.8.8.8\t443\t2\ntcp\t192.168.122.99\t140.211.10.1\t443\t4\ntcp\t192.168.122.1\t192.168.122.99\t22\t9\nudp\t192.168.122.99\t192.168.122.1\t53\t1\nudp\t192.168.5.9\t1.1.1.1\t53\t7\ntcp\t192.168.122.1\t192.168.122.1\t443\t1333\n' >"$work/flows"
kept=$(netwatch_scope_flows 192.168.122.99 192.168.122.1 <"$work/flows" | grep -c .)
[ "$kept" = 3 ] && ok "the vantage scope keeps only the guest and virbr0 flows, never a bridge-to-bridge flow" ||
    bad "the vantage scope kept $kept of 6 rows (want the 3 touching the guest subnet, bridge-to-bridge dropped)"
printf 'tcp\t192.168.122.99\t192.168.122.1\t443\t4\ntcp\t192.168.122.1\t192.168.122.99\t22\t9\ntcp\t192.168.122.1\t192.168.122.1\t443\t1333\n' >"$work/flows"
scoped=$(netwatch_scope_flows 192.168.122.99 192.168.122.1 <"$work/flows")
if [ "$(printf '%s\n' "$scoped" | grep -c .)" = 2 ] && grep -qx 'tcp	192.168.122.99	192.168.122.1	443	4' <<<"$scoped" && grep -qx 'tcp	192.168.122.1	192.168.122.99	22	9' <<<"$scoped" && ! grep -q '192.168.122.1	192.168.122.1' <<<"$scoped"; then
    ok "appliance-to-bridge flows stay in scope while a bridge-to-bridge flow is dropped"
else
    bad "appliance-to-bridge flows were dropped or a bridge-to-bridge flow survived: $scoped"
fi

_netwatch_meta_set "$work/m" NW_KEY "a b"
[ "$(grep -c '^NW_KEY=' "$work/m")" = 1 ] && grep -qx 'NW_KEY=a b' "$work/m" && ok "meta rewrite replaces in place" ||
    bad "meta rewrite duplicated or mangled the key: $(tr '\n' ';' <"$work/m")"

printf '\nos netwatch-window selftest: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
