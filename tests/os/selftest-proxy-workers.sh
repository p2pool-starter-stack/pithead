#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
# shellcheck source=tests/os/proxy-workers-verdict.sh
source "$HERE/proxy-workers-verdict.sh"

cap=1048576
expect_verdict() {
    local got=0
    proxy_workers_verdict "$2" "$3" "$4" "${5:-}" || got=1
    [ "$got" -eq "$1" ] || {
        echo "verdict mismatch: load=$2 rc=$3 output='$4' expected=$1 got=$got" >&2
        exit 1
    }
}
expect_verdict 0 real 0 "234 1 $cap"
expect_verdict 0 real 0 "$cap 1 $cap"
expect_verdict 1 real 0 "$((cap + 1)) 1 $cap"
expect_verdict 1 real 0 "234 0 $cap"
expect_verdict 1 real 0 "234 1 0"
expect_verdict 1 real 0 "234 1 $cap trailing"
expect_verdict 1 real 0 "not-a-sample"
expect_verdict 1 real 0 ""
expect_verdict 1 real 0 "workers-not-a-list"
expect_verdict 1 real 4 "workers-not-a-list"
expect_verdict 1 real 1 "234 1 $cap"
expect_verdict 0 fleet 0 "150000 1000 $cap"
expect_verdict 0 fleet 0 "262144 1001 $cap"
expect_verdict 1 fleet 0 "262145 1000 $cap"
expect_verdict 1 fleet 0 "150000 999 $cap"
expect_verdict 1 fleet 0 "$((cap + 1)) 1000 $cap"
expect_verdict 0 fleet 0 "150000 1005 $cap" 1005
expect_verdict 1 fleet 0 "150000 1004 $cap" 1005
expect_verdict 1 fleet 3 "over-cap $cap"
expect_verdict 0 over 3 "over-cap $cap"
expect_verdict 1 over 0 "$cap 5000 $cap"
expect_verdict 1 over 3 "$cap 5000 $cap"
expect_verdict 1 over 1 "over-cap $cap"
expect_verdict 1 over 3 "over-cap"
expect_verdict 1 over 3 ""
expect_verdict 1 bogus 0 "234 1 $cap"
[ "$(proxy_workers_row fleet 0 "150000 1000 $cap")" = \
    'proxy workers row: load=fleet body_bytes=150000 workers=1000 bytes_per_worker=150 cap=1048576' ]
[[ "$(proxy_workers_row real 1 "")" == *unreadable ]]

cat >"$td/harness.py" <<'PY'
import json
import os
import runpy
import sys
import types

probe, mode, session_mode = sys.argv[1], sys.argv[2], sys.argv[3]
cap = 1048576
marker = "é"


def module(name, **attrs):
    mod = types.ModuleType(name)
    mod.__dict__.update(attrs)
    sys.modules[name] = mod
    return mod


class TooLarge(Exception):
    pass


class Session:
    pass


session = Session()
filler = {"workers": [["rig", "10.0.0.1"]], "pad": ""}
base = len(json.dumps(filler, ensure_ascii=False).encode())
if mode == "exact":
    filler["pad"] = "x" * (cap - base)
elif mode == "plus1":
    filler["pad"] = "x" * (cap + 1 - base)
elif mode == "multibyte":
    filler["pad"] = marker * 1000
elif mode == "notlist":
    filler = {"workers": {"rig": 1}}
raw = json.dumps(filler, ensure_ascii=False).encode()


class Response:
    content = raw
    text = raw.decode()

    def raise_for_status(self):
        pass

    def json(self):
        return json.loads(raw)


class Client:
    def __init__(self, host, port, token):
        assert (host, port, token) == ("proxy", 3344, "token")
        self.base_url = "http://proxy:3344"
        self.session = session


def bounded_request(method, url, **kwargs):
    assert (method, url) == ("GET", "http://proxy:3344/1/workers")
    assert kwargs.get("session") is session and kwargs.get("timeout") == 5
    if mode == "toolarge":
        raise TooLarge()
    if mode == "failed":
        raise RuntimeError("probe failed")
    return Response()


module("mining_dashboard")
module("mining_dashboard.client")
module("mining_dashboard.config")
module("mining_dashboard.helper")
module("mining_dashboard.client.xmrig_proxy_client", XMRigProxyClient=Client)
module(
    "mining_dashboard.config.config",
    PROXY_HOST="proxy",
    PROXY_API_PORT=3344,
    PROXY_AUTH_TOKEN="token",
)
sys.modules["mining_dashboard.helper"].http = module(
    "mining_dashboard.helper.http",
    MAX_RESPONSE_BYTES=cap,
    ResponseTooLarge=TooLarge,
    bounded_request=bounded_request,
)
try:
    runpy.run_path(probe, run_name="__main__")
except SystemExit as exit_:
    sys.stdout.flush()
    sys.exit(exit_.code)
PY

run_probe() {
    python3 -I "$td/harness.py" "$1" "$2" x
}
probe="$HERE/proxy-workers-probe.py"

out=$(run_probe "$probe" exact) && [ "$out" = "$cap 1 $cap" ] || {
    echo "probe at the cap: '$out'" >&2
    exit 1
}
out=$(run_probe "$probe" plus1) && [ "$out" = "$((cap + 1)) 1 $cap" ] || {
    echo "probe one byte over: '$out'" >&2
    exit 1
}
expect_verdict 0 real 0 "$(run_probe "$probe" exact)"
expect_verdict 1 real 0 "$(run_probe "$probe" plus1)"
out=$(run_probe "$probe" multibyte)
body_bytes=$(python3 -I -c 'import json;print(len(json.dumps({"workers":[["rig","10.0.0.1"]],"pad":"é"*1000},ensure_ascii=False).encode()))')
[ "$out" = "$body_bytes 1 $cap" ] || {
    echo "probe measured decoded text, not raw bytes: '$out'" >&2
    exit 1
}
rc=0
out=$(run_probe "$probe" toolarge) || rc=$?
[ "$rc" -eq 3 ] && [ "$out" = "over-cap $cap" ] || {
    echo "probe over cap: rc=$rc '$out'" >&2
    exit 1
}
rc=0
out=$(run_probe "$probe" notlist) || rc=$?
expect_verdict 1 real "$rc" "$out"
[ "$rc" -eq 4 ] || {
    echo "probe workers not a list: rc=$rc '$out'" >&2
    exit 1
}
rc=0
out=$(run_probe "$probe" failed 2>/dev/null) || rc=$?
expect_verdict 1 real "$rc" "$out"
[ "$rc" -ne 0 ] || {
    echo "probe failure passed: rc=$rc '$out'" >&2
    exit 1
}

probe_passes() {
    local out
    out=$(run_probe "$1" multibyte 2>/dev/null) && [ "$out" = "$body_bytes 1 $cap" ]
}
probe_passes "$probe"
mutate() {
    sed -e "$2" "$probe" >"$td/$1.py"
    ! cmp -s "$probe" "$td/$1.py" || {
        echo "mutation $1 changed nothing" >&2
        exit 1
    }
    ! probe_passes "$td/$1.py" || {
        echo "mutation $1 still passes the self-test" >&2
        exit 1
    }
}
mutate bypass 's/http.bounded_request("GET", url, timeout=5, session=client.session)/client.session.get(url, timeout=5)/'
mutate decoded 's/len(response.content)/len(response.text)/'
mutate fabricated 's/^print(len(response.content), len(workers), http.MAX_RESPONSE_BYTES)$/print(1000, 1000, http.MAX_RESPONSE_BYTES)/'
mutate no-session 's/, session=client.session//'

cat >"$td/server.py" <<'PY'
import json
import socketserver
import sys
import threading

lines = []
lock = threading.Lock()


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline(1 << 20)
        with lock:
            lines.append(line)
        self.wfile.write(b'{"id":1,"result":{"status":"OK"}}\n')


socketserver.ThreadingTCPServer.request_queue_size = 256
server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
print(server.server_address[1], flush=True)
threading.Thread(target=server.serve_forever, daemon=True).start()
sys.stdin.readline()
with lock:
    json.dump([line.decode() for line in lines], open(sys.argv[1], "w"))
PY
mkfifo "$td/stop"
python3 -I "$td/server.py" "$td/lines.json" <"$td/stop" >"$td/port" &
server_pid=$!
exec 7>"$td/stop"
for _ in $(seq 50); do
    [ -s "$td/port" ] && break
    sleep 0.1
done
port=$(<"$td/port")
load_out=$(PROXY_HOST=127.0.0.1 STRATUM_PORT="$port" PROXY_STRATUM_PORT=1 PROXY_STRATUM_PASSWORD=fixture-secret \
    python3 -I "$HERE/proxy-workers-load.py" 120 64 fleet)
printf '\n' >&7
exec 7>&-
wait "$server_pid"
[ "$load_out" = "logins=120 replied=120 silent=0 failed=0 forbidden=0" ] || {
    echo "load summary: $load_out" >&2
    exit 1
}
python3 -I - "$td/lines.json" <<'PY'
import json
import sys

requests = [json.loads(line) for line in json.load(open(sys.argv[1]))]
assert len(requests) == 120
ids = [r["params"]["rigid"] for r in requests]
assert len(set(ids)) == 120 and all(len(i) == 64 for i in ids)
assert all(r["method"] == "login" for r in requests)
assert all(r["params"]["pass"] == "fixture-secret" for r in requests)
PY
[[ "$load_out" != *fixture-secret* ]]

# shellcheck source=tests/os/proxy-workers-leg.sh
source "$HERE/proxy-workers-leg.sh"
PASS=0 FAIL=0 ip=guest dash_user=u dash_pass=p
ok() { PASS=$((PASS + 1)); }
bad() {
    FAIL=$((FAIL + 1))
    printf '%s\n' "$1" >>"$td/bad"
}
info() { :; }
sleep() { command sleep 0.2; }
PW_REAL_WAIT=1 PW_FLEET_WAIT=1 PW_RESTORE_WAIT=1 PW_UPDATE_WAIT=2
_pw_exec() {
    local state="$td/sim" over=0
    [ ! -f "$state/over" ] || over=$(<"$state/over")
    case "$1" in
    proxy-workers-load.py)
        if [ "$2" = 1000 ]; then
            : >"$state/fleet"
        else
            echo $((over + $2)) >"$state/over"
        fi
        echo "logins=$2 replied=$2 silent=0 failed=0 forbidden=0"
        ;;
    proxy-workers-probe.py)
        if [ -f "$state/noreal" ]; then
            echo "0 0 $cap"
        elif [ "$over" -ge "${SIM_OVER_AT:-150}" ]; then
            echo "over-cap $cap"
            return 3
        elif [ -f "$state/fleet" ]; then
            echo "150000 $((${SIM_BASELINE:-1} + 1000 - ${SIM_FLEET_SHORT:-0})) $cap"
        else
            echo "234 ${SIM_BASELINE:-1} $cap"
        fi
        ;;
    esac
}
_ssh() {
    case "$1" in
    *"podman inspect"*)
        echo x >>"$td/inspects"
        printf 'id%s 2026-01-01 0 running\n' "$([ -z "${SIM_DASH_CHANGE:-}" ] && echo 1 || wc -l <"$td/inspects")"
        ;;
    *"podman restart"*)
        [ -z "${SIM_RESTART_FAIL:-}" ] || return 1
        rm -rf "$td/sim"
        mkdir -p "$td/sim"
        ;;
    esac
}
_pw_state() {
    [ -z "${SIM_STATE_DOWN:-}" ] || return 0
    local n=7
    if [ -z "${SIM_STATE_FROZEN:-}" ]; then
        echo x >>"$td/polls"
        n=$(wc -l <"$td/polls")
    fi
    printf '{"workers":%s,"last_update":"00:00:%02d"}' "${SIM_STATE_WORKERS:-[1]}" "$n"
}
leg_result() {
    rm -rf "$td/sim" "$td/bad" "$td/inspects" "$td/polls"
    mkdir -p "$td/sim"
    PASS=0 FAIL=0
    env_cmd=("$@")
    local k
    for k in "${env_cmd[@]}"; do export "${k?}"; done
    _stack_proxy_workers_leg >/dev/null || true
    for k in "${env_cmd[@]}"; do unset "${k%%=*}"; done
}
leg_result
[ "$FAIL" -eq 0 ] && [ "$PASS" -eq 6 ] || {
    echo "healthy leg: pass=$PASS fail=$FAIL" >&2
    cat "$td/bad" >&2
    exit 1
}
leg_result SIM_OVER_AT=100000
[ "$FAIL" -gt 0 ] && grep -q 'never passed the cap' "$td/bad" || {
    echo "never-over leg did not fail" >&2
    exit 1
}
leg_result SIM_DASH_CHANGE=1
[ "$FAIL" -gt 0 ] && grep -q 'dashboard container changed' "$td/bad" || {
    echo "restarted dashboard did not fail" >&2
    exit 1
}
leg_result SIM_STATE_FROZEN=1
[ "$FAIL" -gt 0 ] && grep -q 'stopped advancing' "$td/bad" || {
    echo "frozen dashboard did not fail" >&2
    exit 1
}
leg_result SIM_RESTART_FAIL=1
[ "$FAIL" -gt 0 ] && grep -q 'could not be restarted' "$td/bad" || {
    echo "failed restart did not fail" >&2
    exit 1
}
leg_result SIM_STATE_DOWN=1
[ "$FAIL" -gt 0 ] && grep -q 'stopped advancing' "$td/bad" || {
    echo "unreachable dashboard did not fail" >&2
    exit 1
}
leg_result SIM_BASELINE=5 SIM_FLEET_SHORT=1
[ "$FAIL" -gt 0 ] && grep -q 'must hold the real miner and 1,000 more' "$td/bad" || {
    echo "a short synthetic fleet did not fail" >&2
    exit 1
}
leg_result SIM_BASELINE=5
[ "$FAIL" -eq 0 ] && [ "$PASS" -eq 6 ] || {
    echo "baseline leg: pass=$PASS fail=$FAIL" >&2
    exit 1
}
leg_result SIM_STATE_WORKERS='[]'
[ "$FAIL" -gt 0 ] && grep -q 'worker list did not return' "$td/bad" || {
    echo "empty worker list after restore did not fail" >&2
    exit 1
}
leg_result SIM_STATE_WORKERS='[1,1,1]'
[ "$FAIL" -gt 0 ] && grep -q 'worker list did not return' "$td/bad" || {
    echo "a stale over-baseline worker list after restore did not fail" >&2
    exit 1
}
leg_result SIM_BASELINE=2 SIM_STATE_WORKERS='[1,1]'
[ "$FAIL" -eq 0 ] && [ "$PASS" -eq 6 ] || {
    echo "baseline-sized worker list leg: pass=$PASS fail=$FAIL" >&2
    exit 1
}

echo "PASS: proxy workers probe, verdict and load generator"
