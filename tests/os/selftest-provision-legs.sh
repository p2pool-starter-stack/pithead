#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/provision-legs-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os"
ok() { printf '%s\n' "$*" >>"$work/pass"; }
bad() { printf '%s\n' "$*" >>"$work/fail"; }
info() { printf '%s\n' "$*" >>"$work/info"; }
# shellcheck source=tests/os/appliance-node-runtime-leg.sh
source "$ROOT/tests/os/appliance-node-runtime-leg.sh"
# shellcheck source=tests/os/phases/provision-initial.sh
source "$ROOT/tests/os/phases/provision-initial.sh"
phase_provision_xvb_routing() { bad "XvB routing leg ran while the consumer proof never applied"; }

unset PITHEAD_OS_MONERO_NODE_HOST PITHEAD_OS_MONERO_RPC_PORT PITHEAD_OS_MONERO_ZMQ_PORT
unset PITHEAD_OS_TARI_NODE_HOST PITHEAD_OS_TARI_GRPC_PORT

pv_user=user pv_pass=pass OS_RESERVED_NODE_CONSUMER=1 phase_provision_reserved_node_legs
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 2 ]
grep -q 'reserved-node inputs are missing' "$work/fail"
grep -q 'XvB routing leg NOT exercised' "$work/fail"
[ ! -e "$work/info" ]
: >"$work/fail"

pv_user=user pv_pass=pass phase_provision_reserved_node_legs
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 2 ]
: >"$work/fail"

pv_user=user pv_pass=pass OS_RESERVED_NODE_CONSUMER=0 phase_provision_reserved_node_legs
[ ! -s "$work/fail" ]
grep -q '#4123' "$work/info"

# shellcheck source=tests/os/phases/tor-heal.sh
source "$ROOT/tests/os/phases/tor-heal.sh"
# shellcheck source=tests/os/phases/pool-heal.sh
source "$ROOT/tests/os/phases/pool-heal.sh"
# shellcheck source=tests/os/phases/monerod-redial.sh
source "$ROOT/tests/os/phases/monerod-redial.sh"
# shellcheck source=tests/os/phases/monerod-powercut.sh
source "$ROOT/tests/os/phases/monerod-powercut.sh"
_phase_provision_initial() {
    printf '%s' "${OS_RESERVED_NODE_CONSUMER:-consumer}" >"$work/flag"
    return 1
}
phase_tor_heal >>"$work/out" 2>&1 || true
grep -qx 0 "$work/flag"
rm "$work/flag"
phase_p2pool_heal >>"$work/out" 2>&1 || true
grep -qx 0 "$work/flag"
rm "$work/flag"
phase_monerod_redial >>"$work/out" 2>&1 || true
grep -qx 0 "$work/flag"
rm "$work/flag"
phase_monerod_powercut >>"$work/out" 2>&1 || true
grep -qx 0 "$work/flag"
rm "$work/flag"

# shellcheck source=tests/os/phases/provision-local-miner-api.sh
source "$ROOT/tests/os/phases/provision-local-miner-api.sh"
mkdir -p "$work/bin"
cat >"$work/bin/podman" <<'STUB'
#!/usr/bin/env bash
printf 'podman %s\n' "$1" >>"$LM_CALLS"
case "$1" in
inspect) case "$*" in *Config.Env*) echo "A=b" ;; *) echo "sha256:img" ;; esac ;;
run)
    while [ $# -gt 0 ]; do
        case "$1" in -v) cp "${2%%:/probe.py*}" "$LM_PROBE_COPY" ;; esac
        shift
    done
    [ "$(grep -c '^podman run' "$LM_CALLS")" -gt 1 ] || LM_ROW_OUT="${LM_ROW_FIRST:-$LM_ROW_OUT}"
    printf '%s\n' "$LM_ROW_OUT"
    ;;
esac
STUB
cat >"$work/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$LM_CALLS"
STUB
chmod +x "$work/bin/podman" "$work/bin/systemctl"
_ssh() {
    case "$*" in
    *api_port*) printf '8081' ;;
    *"ss -H"*) printf '%s' "$LM_BOUND" ;;
    *"podman exec"*) cat >/dev/null && printf '%s' "$LM_PROBE_OUT" ;;
    *"bash -s"*) env PATH="$work/bin:$PATH" LM_CALLS="$work/calls" LM_PROBE_COPY="$work/probe-row.py" bash -c "$*" ;;
    *unpause*) printf 'podman unpause\n' >>"$work/calls" ;;
    *) printf '{"hashrate":{"total":[1.0,1.0,1.0]}}' ;;
    esac
}
lm_run() {
    : >"$work/pass"
    : >"$work/fail"
    : >"$work/calls"
    LM_PROBE_TRIES=2 LM_PROBE_PAUSE=0 _phase_provision_local_miner_api
}
GOOD_ROW='{"expected":["rig"],"proxy":[{"name":"rig","status":"online"}],"row": {"name":"rig","ip":"this machine","api_ok":true,"state":"mining_here","pool":"p","hashrate_10s":1.5}}'
LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_OUT="$GOOD_ROW" lm_run
[ ! -s "$work/fail" ]
[ "$(wc -l <"$work/pass" | tr -d ' ')" = 8 ]
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$work/probe-row.py"
grep -Fq '_merge_direct_stats' "$work/probe-row.py"
grep -Fq 'WorkerProber' "$work/probe-row.py"
seq=$(grep -v -E 'inspect|ps' "$work/calls" | tr '\n' ,)
[ "$seq" = 'podman pause,podman start,podman run,podman unpause,podman unpause,' ]
OFFLINE_ROW='{"expected":["rig"],"proxy":[{"name":"rig","status":"offline"}],"row": {"name":"rig","ip":"this machine","api_ok": null,"state":"unknown","pool":null,"hashrate_10s":null}}'
for first in "$OFFLINE_ROW" "${OFFLINE_ROW/null/false}"; do
    LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_FIRST="$first" LM_ROW_OUT="$GOOD_ROW" lm_run
    [ ! -s "$work/fail" ]
    [ "$(grep -c '^podman run' "$work/calls")" = 2 ]
done
LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_OUT="$OFFLINE_ROW" lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 1 ]
grep -Fq 'no telemetry' "$work/fail"
LM_BOUND='127.0.0.1:8081 0.0.0.0:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_OUT="$GOOD_ROW" lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 1 ]
grep -Fq 'not bound to 127.0.0.1 only' "$work/fail"
LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":false,"api_ok":false}' LM_ROW_OUT='{"expected":["rig"],"proxy":[],"row":null}' lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 5 ]
grep -Fq 'no proxy row matched' "$work/fail"
grep -Fq 'lm-stage' "$work/fail"
grep -q '^podman unpause' "$work/calls"
LM_BOUND='' LM_PROBE_OUT='' LM_ROW_OUT='' lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" -ge 6 ]
BAD_ROW='{"expected":["rig"],"proxy":[],"row": {"name":"rig","ip":"172.28.0.1","api_ok":false,"state":"unknown","pool":null,"hashrate_10s":null}}'
LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_OUT="$BAD_ROW" lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 2 ]
grep -Fq 'address other than this machine' "$work/fail"
grep -Fq 'no telemetry' "$work/fail"
NULL_STATE_ROW='{"expected":["rig"],"proxy":[],"row": {"name":"rig","ip":"this machine","api_ok":true,"state":null,"pool":null,"hashrate_10s":1.5}}'
LM_BOUND='127.0.0.1:8081 ' LM_PROBE_OUT='{"entry":true,"offered":true,"api_ok":true}' LM_ROW_OUT="$NULL_STATE_ROW" lm_run
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 1 ]
grep -Fq 'no telemetry' "$work/fail"
unset -f _ssh

for module in "$ROOT"/tests/os/phases/*.sh; do
    leaked=$(OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os" bash -c 'source "$1" >/dev/null 2>&1; printf "%s" "${OS_RESERVED_NODE_CONSUMER:-}"' _ "$module")
    if [ -n "$leaked" ]; then
        echo "selftest-provision-legs: $(basename "$module") sets OS_RESERVED_NODE_CONSUMER at file scope" >&2
        exit 1
    fi
done
if grep -q 'OS_RESERVED_NODE_CONSUMER' "$ROOT/tests/os/phases/provision.sh"; then exit 1; fi
grep -Fq '    phase_provision_reserved_node_legs' "$ROOT/tests/os/phases/provision-initial.sh"
bash -n "$ROOT/tests/os/phases/provision-initial.sh"
echo 'selftest-provision-legs: PASS'
