#!/usr/bin/env bash
exec 2>&1
set -Eeuo pipefail
trap 'echo "FAIL: control-proxy proof stopped at line $LINENO: $BASH_COMMAND"' ERR
FIXED_ENV_LINE='Environment=POST=1 ALLOW_START=1 ALLOW_STOP=1'
PRE_FIX_ENV_LINE='Environment=CONTAINERS=1 POST=1 ALLOW_START=1 ALLOW_STOP=1'
probe_create() {
    local code
    code=$(curl -s --max-time 10 -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$1/containers/create") || code=000
    printf '%s' "$code"
}
probe_ping() {
    local code
    code=$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/_ping") || code=000
    printf '%s' "$code"
}
wait_ping() {
    local deadline=$(($(date +%s) + $2))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        [ "$(probe_ping "$1")" = 200 ] && return 0
        sleep 2
    done
    return 1
}
wait_denied() {
    local deadline=$(($(date +%s) + $2))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        [ "$(probe_create "$1")" = 403 ] && return 0
        sleep 2
    done
    return 1
}
wait_stopped() {
    local deadline=$(($(date +%s) + $2))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        [ "$(podman inspect "$1" --format '{{.State.Running}}' 2>/dev/null || true)" = false ] && return 0
        sleep 2
    done
    return 1
}
wait_restarted() {
    local deadline=$(($(date +%s) + $2))
    local before="$3" started
    while [ "$(date +%s)" -lt "$deadline" ]; do
        started=$(podman inspect "$1" --format '{{.State.StartedAt}}' 2>/dev/null || true)
        if [ -n "$started" ] && [ "$started" != "$before" ]; then
            return 0
        fi
        sleep 2
    done
    return 1
}
service_up() {
    if ! timeout 120 systemctl "$1" "$proof_name.service" >/dev/null 2>&1; then
        journalctl -u "$proof_name.service" -n 15 --no-pager -o cat || true
        return 1
    fi
}
plant_pre_fix_env() {
    local file="$1" tmp
    tmp=$(mktemp)
    sed "s|^$FIXED_ENV_LINE\$|$PRE_FIX_ENV_LINE|" "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
    grep -qxF "$PRE_FIX_ENV_LINE" "$file"
}
restore_fixed_env() {
    local file="$1" tmp
    tmp=$(mktemp)
    sed "s|^$PRE_FIX_ENV_LINE\$|$FIXED_ENV_LINE|" "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
    grep -qxF "$FIXED_ENV_LINE" "$file"
}
prove_libpod_refused() {
    local port request code
    for port in 12375 12376; do
        wait_ping "$port" 60
        for request in 'GET /libpod/containers/p2pool/healthcheck' 'GET /libpod/containers/json' \
            'POST /libpod/containers/pithead-no-such-container/start'; do
            code=$(curl -s --max-time 10 -o /dev/null -w '%{http_code}' -X "${request%% *}" "http://127.0.0.1:$port${request#* }") || code=000
            if [ "$code" != 403 ]; then
                echo "FAIL: the live $port proxy answered $code to $request instead of 403"
                return 1
            fi
        done
        code=$(curl -s --path-as-is --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/_ping/../libpod/containers/p2pool/healthcheck") || code=000
        case "$code" in
        2* | 000)
            echo "FAIL: the live $port proxy answered $code to a dot-segment Podman healthcheck path"
            return 1
            ;;
        esac
        echo "PASS: the live $port proxy refuses the Podman healthcheck, list and start paths"
    done
}
dashboard_control() {
    podman exec -i dashboard python3 - "$1" <<'PY'
import asyncio
import sys

from mining_dashboard.client.docker.docker_control import DockerControl

phase = sys.argv[1]


async def main():
    control = DockerControl()
    for name in ("p2pool", "xmrig-proxy"):
        if phase == "stop":
            result = await control.stop(name, stop_timeout=10, request_timeout=60)
        else:
            result = await control.start(name, request_timeout=60)
        print(f"DCRESULT {phase} {name} {result}")


asyncio.run(main())
PY
}
cd /data/pithead
for container in docker-control dashboard p2pool xmrig-proxy; do
    if ! podman container exists "$container"; then
        echo "FAIL: required container $container is absent" >&2
        exit 1
    fi
done
if [ "$(podman inspect docker-control --format '{{.State.Running}}')" != true ]; then
    echo 'FAIL: the docker-control container is not running' >&2
    exit 1
fi
proof_dir=$(mktemp -d "${TMPDIR:-/run}/pithead-control-proxy.XXXXXX")
proof_name="control-proxy-proof-${proof_dir##*.}"
proof_net="$proof_name-net"
proof_port=12396
unit="/run/containers/systemd/$proof_name.container"
if [ -e "$unit" ] || podman container exists "$proof_name" || podman network exists "$proof_net"; then
    rm -rf "$proof_dir"
    echo 'FAIL: control-proxy proof fixture name is already in use' >&2
    exit 1
fi
if [ "$(probe_ping "$proof_port")" != 000 ]; then
    rm -rf "$proof_dir"
    echo "FAIL: control-proxy proof port $proof_port is not free" >&2
    exit 1
fi
stop_pending=0
cleanup() {
    local cleanup_rc=0 service_state
    if [ "$stop_pending" = 1 ]; then
        podman start p2pool xmrig-proxy >/dev/null 2>&1 || cleanup_rc=1
    fi
    systemctl stop "$proof_name.service" >/dev/null 2>&1 || cleanup_rc=1
    rm -f "$unit" || cleanup_rc=1
    systemctl daemon-reload || cleanup_rc=1
    podman rm -f "$proof_name" >/dev/null 2>&1 || true
    if podman container exists "$proof_name"; then
        echo 'FAIL: control-proxy proof container could not be removed' >&2
        cleanup_rc=1
    fi
    podman network rm "$proof_net" >/dev/null 2>&1 || true
    if podman network exists "$proof_net"; then
        echo 'FAIL: control-proxy proof network could not be removed' >&2
        cleanup_rc=1
    fi
    service_state=$(systemctl is-active "$proof_name.service" 2>/dev/null || true)
    case "$service_state" in
    inactive | failed | unknown) ;;
    *)
        echo 'FAIL: control-proxy proof service did not stop' >&2
        cleanup_rc=1
        ;;
    esac
    rm -rf "$proof_dir" || cleanup_rc=1
    if [ "$cleanup_rc" -ne 0 ]; then exit "$cleanup_rc"; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
chmod 700 "$proof_dir"
wait_denied 12376 60
echo 'PASS: the live 12376 control proxy denies container create with 403'
prove_libpod_refused
started_before_p2pool=$(podman inspect p2pool --format '{{.State.StartedAt}}')
started_before_xmrig_proxy=$(podman inspect xmrig-proxy --format '{{.State.StartedAt}}')
stop_pending=1
stop_out=$(dashboard_control stop)
printf '%s\n' "$stop_out"
grep -qxF 'DCRESULT stop p2pool True' <<<"$stop_out"
grep -qxF 'DCRESULT stop xmrig-proxy True' <<<"$stop_out"
wait_stopped p2pool 30
wait_stopped xmrig-proxy 30
echo 'PASS: the dashboard stops p2pool and xmrig-proxy through the control proxy'
start_out=$(dashboard_control start)
printf '%s\n' "$start_out"
grep -qxF 'DCRESULT start p2pool True' <<<"$start_out"
grep -qxF 'DCRESULT start xmrig-proxy True' <<<"$start_out"
wait_restarted p2pool 30 "$started_before_p2pool"
wait_restarted xmrig-proxy 30 "$started_before_xmrig_proxy"
stop_pending=0
echo 'PASS: the dashboard starts p2pool and xmrig-proxy through the control proxy'
grep -vE '^(QUADLET_HOST_CONFIG_DIR|QUADLET_CADDYFILE|QUADLET_ENGINE_SOCK|MONERO_OUT_PEERS|MONERO_CLEARNET_SYNC)=' .env >"$proof_dir/env"
printf '\nQUADLET_HOST_CONFIG_DIR=/data/pithead\nQUADLET_CADDYFILE=/data/pithead/Caddyfile\nQUADLET_ENGINE_SOCK=/run/podman/podman.sock\nMONERO_OUT_PEERS=0\nMONERO_CLEARNET_SYNC=false\n' >>"$proof_dir/env"
./pithead render-quadlet --env "$proof_dir/env" --out "$proof_dir/units" >/dev/null
grep -qxF "$FIXED_ENV_LINE" "$proof_dir/units/docker-control.container"
echo 'PASS: the rendered docker-control unit carries the fixed Environment line'
mkdir -p /run/containers/systemd
printf %s "$CONTROL_PROXY_UNIT_AWK_B64" | base64 -d >"$proof_dir/unit.awk"
live_image=$(podman inspect docker-control --format '{{.ImageName}}')
awk -v name="$proof_name" -v image="$live_image" -v network="$proof_net" -v port="$proof_port" \
    -f "$proof_dir/unit.awk" "$proof_dir/units/docker-control.container" >"$unit"
chmod 600 "$unit"
podman network create --disable-dns --opt no_default_route=1 "$proof_net" >/dev/null
systemctl daemon-reload
service_up start
fragment=$(systemctl show "$proof_name.service" -p FragmentPath --value || true)
case "$fragment" in
*/generator*) ;;
*)
    echo 'FAIL: the fixture service was not generated by the quadlet unit' >&2
    exit 1
    ;;
esac
wait_ping "$proof_port" 90
wait_denied "$proof_port" 60
echo 'PASS: the rendered docker-control unit denies container create with 403'
plant_pre_fix_env "$unit"
systemctl daemon-reload
service_up restart
wait_ping "$proof_port" 90
code=$(probe_create "$proof_port")
if [ "$code" = 403 ] || [ "$code" = 000 ]; then
    echo "FAIL: the create probe under CONTAINERS=1 answered $code" >&2
    exit 1
fi
printf 'PASS: with CONTAINERS=1 planted back the create probe answered HTTP %s instead of a denial\n' "$code"
restore_fixed_env "$unit"
systemctl daemon-reload
service_up restart
wait_ping "$proof_port" 90
wait_denied "$proof_port" 60
echo 'PASS: restoring the fixed Environment line denies create with 403 again'
echo 'PASS: control-proxy allow-set proof complete'
