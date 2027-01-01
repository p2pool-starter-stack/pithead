#!/usr/bin/env bash
#
# Self-test for the remote-node endpoint overrides (#1491) — the ports resolve_overrides emits
# for monero.mode=remote, and run.sh's refusal of a host:port string.
#
# pithead renders monero.remote.host and monero.remote.rpc_port SEPARATELY
# (lib/pithead/99-remainder.sh), so a "host:port" passed as the host is appended to a second
# time and reaches the box as host:port:port. The harness could not express a non-default port
# at all before #1491, which is why remote mode could only ever be pointed at 18081/18083.
#
# These cases live in their own file rather than in selftest.sh because that file sits
# exactly on its recorded budget ceiling, and ceilings only go down.
#
# Run: tests/integration/selftest/selftest-remote-endpoint.sh
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"

assert_absent() { case "$2" in *"$3"*) it_fail "$1" "[$2] should not carry [$3]" ;; *) it_pass "$1" ;; esac }

echo "== remote endpoint: ports are emitted only when set, and only in remote mode (#1491) =="

BASELINE_PRUNE=1
REMOTE_MONERO_HOST="10.0.0.5"

# Unset ports must emit nothing, so the product's own defaults stand. A test that only checked
# the "set" case would pass just as well against code that hardcoded the defaults.
REMOTE_MONERO_RPC_PORT="" REMOTE_MONERO_ZMQ_PORT=""
resolve_overrides "monero.mode=remote"
assert_rc "remote resolves with a bare host" "$?" "0"
assert_contains "bare host is passed through" "$RESOLVED" "monero.remote.host=10.0.0.5"
assert_absent "no rpc_port override when unset" "$RESOLVED" "monero.remote.rpc_port"
assert_absent "no zmq_port override when unset" "$RESOLVED" "monero.remote.zmq_port"

REMOTE_MONERO_RPC_PORT="28081" REMOTE_MONERO_ZMQ_PORT="28083"
resolve_overrides "monero.mode=remote"
assert_rc "remote resolves with ports" "$?" "0"
assert_contains "rpc_port override is emitted" "$RESOLVED" "monero.remote.rpc_port=28081"
assert_contains "zmq_port override is emitted" "$RESOLVED" "monero.remote.zmq_port=28083"
assert_contains "host survives alongside the ports" "$RESOLVED" "monero.remote.host=10.0.0.5"

# The near-miss sibling: local mode must not pick the ports up just because they are set.
# Without this case the emission could be unconditional and every assertion above still passes.
resolve_overrides "monero.mode=local monero.prune=true"
assert_absent "local mode ignores rpc_port" "$RESOLVED" "monero.remote.rpc_port"
assert_absent "local mode ignores zmq_port" "$RESOLVED" "monero.remote.zmq_port"

# Ports are not a substitute for the host: the skip must still fire, naming the flag.
REMOTE_MONERO_HOST=""
resolve_overrides "monero.mode=remote"
assert_rc "ports alone do not satisfy remote mode" "$?" "1"
assert_contains "skip still names --remote-monero-host" "$SKIP_REASON" "--remote-monero-host"

echo "== external node RPC login: applied only in remote mode, only when supplied =="

REMOTE_MONERO_HOST="10.0.0.5"
unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD
resolve_overrides "monero.mode=remote"
UNSET_RESOLVED="$RESOLVED"
assert_absent "unset login adds no username override" "$UNSET_RESOLVED" "monero.node_username"
assert_absent "unset login adds no password override" "$UNSET_RESOLVED" "monero.node_password"

IT_REMOTE_MONERO_USERNAME="rpcuser" IT_REMOTE_MONERO_PASSWORD="rpc-pass_1"
resolve_overrides "monero.mode=remote"
assert_rc "remote resolves with a login" "$?" "0"
assert_contains "username override is emitted" "$RESOLVED" "monero.node_username=rpcuser"
assert_contains "password override is emitted" "$RESOLVED" "monero.node_password=rpc-pass_1"
RENDERED="$(render_scenario_config '{"monero":{"node_username":"local","node_password":"local"}}' $RESOLVED)"
assert_eq "both fields land in the rendered config" \
    "$(jq -c '[.monero.node_username, .monero.node_password]' <<<"$RENDERED")" '["rpcuser","rpc-pass_1"]'

resolve_overrides "monero.mode=local monero.prune=true"
assert_absent "local mode ignores the username" "$RESOLVED" "monero.node_username"
assert_absent "local mode ignores the password" "$RESOLVED" "monero.node_password"

unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD
resolve_overrides "monero.mode=remote"
assert_absent "a later call without the login drops the earlier one" "$RESOLVED" "monero.node_username"

IT_REMOTE_MONERO_USERNAME="rpcuser" IT_REMOTE_MONERO_PASSWORD=""
resolve_overrides "monero.mode=remote"
assert_rc "a username without a password skips" "$?" "1"
assert_contains "the skip names the password input" "$SKIP_REASON" "IT_REMOTE_MONERO_PASSWORD"
IT_REMOTE_MONERO_PASSWORD='pa ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with whitespace skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='pa"ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a quote skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='pa\ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a backslash skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='pa*ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a star skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='pa?ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a question mark skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='pa[ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a bracket skips" "$?" "1"
IT_REMOTE_MONERO_USERNAME='us*er'
IT_REMOTE_MONERO_PASSWORD='passw0rd'
resolve_overrides "monero.mode=remote"
assert_rc "a username with a glob character skips" "$?" "1"
IT_REMOTE_MONERO_USERNAME=rpcuser
IT_REMOTE_MONERO_PASSWORD=$'pa\x01ss'
resolve_overrides "monero.mode=remote"
assert_rc "a password with a control character skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD=true
resolve_overrides "monero.mode=remote"
assert_rc "a password jq would type as a boolean skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD=null
resolve_overrides "monero.mode=remote"
assert_rc "a null password skips" "$?" "1"
IT_REMOTE_MONERO_PASSWORD='123456'
resolve_overrides "monero.mode=remote"
assert_rc "an all-digit password skips" "$?" "1"
assert_absent "a refused login never reaches the skip text" "$SKIP_REASON" "123456"
IT_REMOTE_MONERO_USERNAME=false IT_REMOTE_MONERO_PASSWORD="rpc-pass_1"
resolve_overrides "monero.mode=remote"
assert_rc "a username jq would type as a boolean skips" "$?" "1"
IT_REMOTE_MONERO_USERNAME='rpc user'
resolve_overrides "monero.mode=remote"
assert_rc "a username with whitespace skips" "$?" "1"
IT_REMOTE_MONERO_USERNAME=""
resolve_overrides "monero.mode=remote"
assert_rc "a password without a username skips" "$?" "1"
unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD

echo "== external node RPC login is redacted wherever config or argv is printed =="
IT_REMOTE_MONERO_USERNAME=rpcuser IT_REMOTE_MONERO_PASSWORD=hunter2x
LEAK_ARGV="$(printf 'IT_REMOTE_MONERO_PASSWORD=hunter2x\nIT_REMOTE_MONERO_USERNAME=rpcuser\nMONERO_NODE_USERNAME=rpcuser\nmonero.node_username=rpcuser monero.node_password=hunter2x\n{"node_password": "hunter2x", "node_username": "rpcuser"}\n--rpc-login rpcuser:hunter2x\n' | redact)"
assert_absent "redact drops the password value" "$LEAK_ARGV" "hunter2x"
assert_absent "redact drops the username from its key, override, JSON and flag shapes" "$LEAK_ARGV" "rpcuser"
IT_REMOTE_MONERO_USERNAME=monero
assert_eq "a common-word username leaves harness text intact" \
    "$(printf '%s\n' '✓ monerod running (healthy) monero.mode=remote' | redact)" '✓ monerod running (healthy) monero.mode=remote'

echo "== the external node RPC login stays out of jq, sed and awk argv =="
ARGV_DIR="$(mktemp -d)"
for tool in jq sed awk; do
    printf '#!/usr/bin/env bash\nprintf "%s %%s\\n" "$*" >>%q\nexec %q "$@"\n' "$tool" "$ARGV_DIR/argv" "$(command -v "$tool")" >"$ARGV_DIR/$tool"
    chmod +x "$ARGV_DIR/$tool"
done
export IT_REMOTE_MONERO_USERNAME=probeuser IT_REMOTE_MONERO_PASSWORD=probepass
(
    PATH="$ARGV_DIR:$PATH"
    resolve_overrides "monero.mode=remote" && render_scenario_config '{}' $RESOLVED >/dev/null
    printf 'probeuser probepass\n' | redact >/dev/null
)
ARGV_SEEN="$(cat "$ARGV_DIR/argv")"
assert_contains "jq reads the override program from a file descriptor" "$ARGV_SEEN" "jq -f "
assert_contains "awk reads the literal scrub from a file descriptor" "$ARGV_SEEN" "} /dev/fd/"
assert_absent "the username stays out of jq, sed and awk argv" "$ARGV_SEEN" "probeuser"
assert_absent "the password stays out of jq, sed and awk argv" "$ARGV_SEEN" "probepass"
rm -f "$ARGV_DIR/argv" "$ARGV_DIR/jq" "$ARGV_DIR/sed" "$ARGV_DIR/awk"
rmdir "$ARGV_DIR"
unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD

echo "== run.sh refuses a host:port string for --remote-monero-host (#1491) =="

out=$(bash "$HERE/../run.sh" --remote-monero-host 10.0.0.5:18081 2>&1)
assert_rc "host:port is refused" "$?" "2"
assert_contains "refusal explains the bare-host rule" "$out" "BARE private IP address"

out=$(bash "$HERE/../run.sh" --remote-monero-host 'node;echo INJECTED' --local 2>&1)
assert_rc "Monero shell payload is refused before rendering" "$?" "2"
assert_contains "Monero refusal names the host grammar" "$out" "unsupported characters. Use the node's private IPv4 address"

out=$(bash "$HERE/../run.sh" --remote-tari-host 'node"|.network.subnet="INJECTED' --local 2>&1)
assert_rc "Tari jq payload is refused before rendering" "$?" "2"
assert_contains "Tari refusal names the host grammar" "$out" "unsupported characters"

out=$(bash "$HERE/../run.sh" --remote-tari-host tari.example:18142 --local 2>&1)
assert_rc "Tari host:port is refused before rendering" "$?" "2"
assert_contains "Tari host:port refusal names the separate port" "$out" "grpc_port separately"

out=$(bash "$HERE/../e2e.sh" --remote-tari-host tari.example:18142 --help 2>&1)
assert_rc "e2e refuses a Tari host:port before preflight" "$?" "1"
assert_contains "e2e Tari refusal names the bare-host grammar" "$out" "bare hostname or IPv4"

out=$(bash "$HERE/../e2e.sh" --remote-monero-host 'node;echo INJECTED' --help 2>&1)
assert_rc "e2e refuses a remote host before preflight" "$?" "1"
assert_contains "e2e refusal names the host grammar" "$out" "bare hostname or IPv4"

out=$(bash "$HERE/../e2e.sh" --remote-monero-rpc-port abc --help 2>&1)
assert_rc "e2e refuses a remote port before preflight" "$?" "1"
assert_contains "e2e port refusal names the range" "$out" "1-65535"

REMOTE_NODE_HOSTS=(node.example)
out=$(printf 'failed at node.example:28081\n' | redact_remote_output)
assert_absent "remote hostname is masked from console output" "$out" "node.example"
assert_contains "remote port remains useful evidence" "$out" "28081"
assert_contains "masked console output retains a useful marker" "$out" "<redacted-endpoint>"

# shellcheck disable=SC2034 # read by redact_remote_output in the sourced helper
REMOTE_NODE_HOSTS=()
out=$(printf 'ordinary output\n' | redact_remote_output)
assert_contains "empty remote-host array is safe" "$out" "ordinary output"

out=$(bash "$HERE/../run.sh" --remote-monero-rpc-port 0 --local 2>&1)
assert_rc "port 0 is refused" "$?" "2"
assert_contains "port refusal names the range" "$out" "1-65535"

out=$(bash "$HERE/../run.sh" --remote-monero-rpc-port 99999 --local 2>&1)
assert_rc "port 99999 is refused" "$?" "2"
assert_contains "out-of-range port names the range" "$out" "1-65535"

# A non-numeric port needs its own case: without the *[!0-9]* guard the range check below it
# runs "[ abc -lt 1 ]", which errors rather than returning false, so the value is ACCEPTED.
out=$(bash "$HERE/../run.sh" --remote-monero-rpc-port abc --local 2>&1)
assert_rc "non-numeric port is refused" "$?" "2"
assert_contains "non-numeric port names the range" "$out" "1-65535"

out=$(bash "$HERE/../run.sh" --remote-monero-zmq-port 1x --local 2>&1)
assert_rc "part-numeric zmq port is refused" "$?" "2"
assert_contains "part-numeric port names the range" "$out" "1-65535"

out=$(bash "$HERE/../run.sh" --remote-monero-rpc-port $'1\e[2J' --local 2>&1)
assert_rc "port terminal-control payload is refused" "$?" "2"
assert_absent "port refusal does not echo terminal controls" "$out" $'\e'

echo "== the literal password scrub runs after the labelled fields are masked =="
IT_REMOTE_MONERO_USERNAME=rpcuser
for pw in login o; do
    IT_REMOTE_MONERO_PASSWORD="$pw"
    out="$(printf '%s\n' 'monero.node_username=rpcuser MONERO_NODE_USERNAME=rpcuser {"node_username": "rpcuser"} --rpc-login rpcuser:x' | redact)"
    assert_absent "password '$pw' cannot unmask the username" "$out" "rpcuser"
done
IT_REMOTE_MONERO_PASSWORD=O
assert_absent "password 'O' cannot unmask a proxy token" "$(printf '%s\n' 'PROXY_TOKEN=tok3n-value-9' | redact)" "tok3n-value-9"
ONION="$(printf 'o%.0s' {1..56}).onion"
assert_absent "password 'o' cannot unmask an onion address" "$(printf 'peer %s\n' "$ONION" | redact)" "$ONION"
IT_REMOTE_MONERO_PASSWORD=$'two-line\npass-word'
out="$(printf '%s\n' 'a two-line b' 'c pass-word d' | redact)"
assert_rc "a password with an embedded newline keeps the filter working" "$?" "0"
assert_eq "each line of a multi-line password is scrubbed" "$out" $'a <redacted> b\nc <redacted> d'
RUN95="$(printf 'A%.0s' {1..95})"
for pw in 'Hunter8.8.8.8!x' 'k2001:db8:Zzqwerty' "$RUN95!z"; do
    IT_REMOTE_MONERO_PASSWORD="$pw"
    out="$(printf 'node said %s here\n' "$pw" | redact)"
    assert_eq "a shape rule cannot leave part of password '${pw:0:12}' visible" "$out" 'node said <redacted> here'
done
IT_REMOTE_MONERO_PASSWORD=nodepass IT_REMOTE_MONERO_USERNAME=rpcuser
out="$(printf '%s\n' 'monero.nodepass_username=rpcuser {"nodepass_username": "rpcuser"} --nodepass-login rpcuser' | redact)"
assert_absent "a password inside a label prefix still leaves the label rules working" "$out" "rpcuser"
for pw in PROXY_TOK MONERO_USERNAME node_user1 rpc-login; do
    IT_REMOTE_MONERO_PASSWORD="$pw"
    out="$(printf '%s\n' 'PROXY_TOKEN=s3cr3tvalue IT_REMOTE_MONERO_USERNAME=rpcuser' '{"node_username": "rpcuser"} --rpc-login rpcuser:x' | redact)"
    assert_absent "a password '$pw' made of label text leaves the token masked" "$out" "s3cr3tvalue"
    assert_absent "a password '$pw' made of label text leaves the username masked" "$out" "rpcuser"
done
IT_REMOTE_MONERO_PASSWORD=mnopqrst
ONION56="abcdefghijklmnopqrstuvwxyz234567abcdefghijklmnopqrstuvwx.onion"
assert_absent "a password inside an onion address leaves the address masked" "$(printf 'peer %s\n' "$ONION56" | redact)" "abcdefghijkl"
unset IT_REMOTE_MONERO_USERNAME
export IT_DASHBOARD_PASSWORD=word IT_REMOTE_MONERO_PASSWORD=longer-word
assert_eq "the longer password is scrubbed before a shorter one inside it" "$(printf 'x longer-word y\n' | redact)" 'x <redacted> y'
export IT_DASHBOARD_PASSWORD=zq9zq9zq9 IT_REMOTE_MONERO_PASSWORD=TOKENzq9zq9zq9
out="$(it_fail "fixture row" "saw TOKENzq9zq9zq9 here")"
assert_contains "a failed row scrubs the longer password before a shorter one inside it" "$out" "saw <redacted> here"
export IT_DASHBOARD_PASSWORD=k1234mnpq IT_REMOTE_MONERO_PASSWORD=USERxyzk1234
assert_contains "a failed row scrubs two passwords that overlap" "$(it_fail "fixture row" "saw USERxyzk1234mnpq x")" "saw <redacted> x"
unset IT_DASHBOARD_PASSWORD
IT_REMOTE_MONERO_PASSWORD='ted>ted>'
assert_eq "overlapping occurrences of one password are scrubbed" "$(printf 'saw ted>ted>ted> x\n' | redact_it_password)" 'saw <redacted> x'
assert_contains "a failed row scrubs overlapping occurrences of one password" "$(it_fail "fixture row" "saw ted>ted>ted> x")" "saw <redacted> x"
IT_REMOTE_MONERO_PASSWORD='a.b*c'
assert_eq "a password is matched literally, not as a pattern" "$(printf 'a.b*c aXbbc\n' | redact_it_password)" '<redacted> aXbbc'
unset IT_DASHBOARD_PASSWORD IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD

echo "== a username P2Pool's argv mask cannot hide is refused before rendering =="
IT_REMOTE_MONERO_PASSWORD=rpc-pass_1
for bad in -rpcuser --rpc-user rpc:user; do
    IT_REMOTE_MONERO_USERNAME="$bad"
    resolve_overrides "monero.mode=remote"
    assert_rc "username '$bad' skips the remote scenario" "$?" "1"
    assert_absent "username '$bad' never reaches the overrides" "$RESOLVED" "node_username"
done
IT_REMOTE_MONERO_USERNAME=rpc-user
resolve_overrides "monero.mode=remote"
assert_rc "an inner dash in the username is accepted" "$?" "0"
unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD

echo "== the sync probe sends the login the dotenv renderer wrote =="
export INTEGRATION_RUN_SUITE=1
# shellcheck source=lib/pithead/19-small-utilities.sh
source "$HERE/../../../lib/pithead/19-small-utilities.sh"
# shellcheck source=tests/integration/lib/zmq-probe.sh
source "$HERE/../lib/zmq-probe.sh"
PROBE_DIR="$(mktemp -d)"
mkdir "$PROBE_DIR/box" "$PROBE_DIR/bin"
cat >"$PROBE_DIR/bin/curl" <<'CURL'
#!/usr/bin/env bash
cfg="$(cat)"
[ "$cfg" = "user = $(printf '%s:%s' "$PROBE_USER" "$PROBE_PASS" | jq -Rs .)" ] || exit 22
printf '{"status":"OK","synchronized":true,"height":100,"tx_pool_size":3}'
CURL
chmod +x "$PROBE_DIR/bin/curl"
for pw in plainpass 'pa$ss' 'p$$a"s\s'; do
    printf 'MONERO_NODE_USERNAME=%s\nMONERO_NODE_PASSWORD=%s\nMONERO_RPC_URL=http://node.example:18081\n' \
        "$(dotenv_render_value 'rpc$user')" "$(dotenv_render_value "$pw")" >"$PROBE_DIR/box/.env"
    (
        export PROBE_USER='rpc$user' PROBE_PASS="$pw" PATH="$PROBE_DIR/bin:$PATH"
        IT_MODE=local IT_REMOTE_DIR="$PROBE_DIR/box" monero_caught_up
    )
    assert_rc "the probe authenticates with rendered password '$pw'" "$?" "0"
    out="$(
        export PROBE_USER='rpc$user' PROBE_PASS="$pw" PATH="$PROBE_DIR/bin:$PATH"
        IT_MODE=local IT_REMOTE_DIR="$PROBE_DIR/box" monero_chain_fingerprint
    )"
    assert_eq "the chain fingerprint authenticates with rendered password '$pw'" "$out" "100 3"
done
echo "== the harness compares the rendered login with the supplied pair, never printing either =="
LOGIN_DIR="$(mktemp -d)"
mkdir "$LOGIN_DIR/box"
for pw in plainpass 'pa$ss' 'p$$a"s\s'; do
    printf 'MONERO_NODE_USERNAME=%s\nMONERO_NODE_PASSWORD=%s\n' \
        "$(dotenv_render_value 'rpc$user')" "$(dotenv_render_value "$pw")" >"$LOGIN_DIR/box/.env"
    export IT_REMOTE_MONERO_USERNAME='rpc$user' IT_REMOTE_MONERO_PASSWORD="$pw"
    REMOTE_LOGIN_OVERRIDES=" monero.node_username=x monero.node_password=y" REMOTE_LOGIN_SCENARIO=remote-main-secure-tari
    out="$(IT_MODE=local IT_REMOTE_DIR="$LOGIN_DIR/box" assert_remote_login_rendered remote-main-secure-tari 2>&1)"
    assert_contains "the rendered password '$pw' is reported equal" "$out" "the rendered node login equals the supplied pair"
    case "$out" in
    *differs* | *✗*) it_fail "an equal pair reports no difference for '$pw'" "$out" ;;
    *) it_pass "an equal pair reports no difference for '$pw'" ;;
    esac
done
printf 'MONERO_NODE_USERNAME=rpc$user\nMONERO_NODE_PASSWORD=other-secret-value\n' >"$LOGIN_DIR/box/.env"
export IT_REMOTE_MONERO_USERNAME='rpc$user' IT_REMOTE_MONERO_PASSWORD='supplied-secret-value'
out="$(IT_MODE=local IT_REMOTE_DIR="$LOGIN_DIR/box" assert_remote_login_rendered remote-main-secure-tari 2>&1)"
assert_contains "a different password is reported" "$out" "password=differs"
assert_contains "the username still matches in that case" "$out" "username=matches"
case "$out" in
*other-secret-value* | *supplied-secret-value*) it_fail "the verdict never prints either password" "a value reached the output" ;;
*) it_pass "the verdict never prints either password" ;;
esac
export IT_REMOTE_MONERO_USERNAME=other-user IT_REMOTE_MONERO_PASSWORD=other-secret-value
out="$(IT_MODE=local IT_REMOTE_DIR="$LOGIN_DIR/box" assert_remote_login_rendered remote-main-secure-tari 2>&1)"
assert_contains "a different username is reported" "$out" "username=differs password=matches"
out="$(
    export IT_REMOTE_MONERO_USERNAME=rpcuser IT_REMOTE_MONERO_PASSWORD=long-random-secret
    IT_CURRENT_SCENARIO=remote-main-secure-tari REMOTE_LOGIN_SCENARIO=""
    remote_login_overrides && printf '%s' "$REMOTE_LOGIN_SCENARIO"
)"
assert_eq "the login overrides record the scenario that resolved them" "$out" "remote-main-secure-tari"
for later in subnet check; do
    out="$(IT_MODE=local IT_REMOTE_DIR="$LOGIN_DIR/box" assert_remote_login_rendered "$later" 2>&1)"
    assert_eq "a later $later run on a remote baseline does not compare the earlier scenario's pair" "$out" ""
done
REMOTE_LOGIN_OVERRIDES=""
out="$(IT_MODE=local IT_REMOTE_DIR="$LOGIN_DIR/box" assert_remote_login_rendered remote-main-secure-tari 2>&1)"
assert_eq "no pair set means no row" "$out" ""
unset IT_REMOTE_MONERO_USERNAME IT_REMOTE_MONERO_PASSWORD
rm -r "$LOGIN_DIR"
rm -r "$PROBE_DIR"

echo "== a failing redaction filter fails the run manifest =="
# shellcheck source=tests/integration/lib/run-matrix.sh
source "$HERE/../lib/run-matrix.sh"
OUT_DIR="$(mktemp -d)" IT_MODE=local IT_REMOTE_DIR=/nonexistent EXPECTED_WORKERS=1
rx() {
    case "$1" in
    *VERSION*) echo 9.9.9 ;;
    *docker*) echo 'monerod image' ;;
    *) echo abc1234 ;;
    esac
}
IT_REMOTE_MONERO_PASSWORD=$'line-one\nline-two'
record_manifest >/dev/null
assert_rc "a multi-line password still writes the manifest" "$?" "0"
assert_contains "the manifest keeps its content" "$(cat "$OUT_DIR/manifest.txt")" "stack_version: 9.9.9"
redact_it_password() { return 3; }
record_manifest >/dev/null 2>&1
assert_rc "a failed filter returns failure to the caller" "$?" "1"
assert_eq "a failed filter leaves no empty manifest" "$([ -e "$OUT_DIR/manifest.txt" ] && echo present || echo absent)" absent
rm -r "$OUT_DIR"
unset IT_REMOTE_MONERO_PASSWORD

echo ""
echo "selftest-remote-endpoint: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
