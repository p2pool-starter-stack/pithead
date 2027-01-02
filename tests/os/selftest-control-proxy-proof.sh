#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROOF="$SCRIPT_DIR/appliance-control-proxy-proof.sh"
WRAPPER="$SCRIPT_DIR/appliance-control-proxy-leg.sh"
AWK="$SCRIPT_DIR/control-proxy-unit.awk"
RENDERER="$SCRIPT_DIR/../../lib/pithead/36-quadlet-units.sh"
FIXTURE_UNIT="$SCRIPT_DIR/../../os/quadlet/docker-control.container"
bash -n "$PROOF"
bash -n "$WRAPPER"
echo 'selftest-control-proxy-proof: both shell files parse'
# shellcheck source=tests/os/appliance-control-proxy-leg.sh
source "$WRAPPER"
ok() { :; }
bad() { failed=$((failed + 1)); }
_ssh() {
    printf '%s\n' "$reply"
    return "$ssh_rc"
}
for mode in complete empty partial ssh-failure; do
    failed=0 ssh_rc=0 reply='PASS: control-proxy allow-set proof complete'
    case "$mode" in
    empty) reply='' ;;
    partial) reply='PASS: the live 12376 control proxy denies container create with 403' ;;
    ssh-failure) ssh_rc=1 ;;
    esac
    phase_provision_control_proxy_proof >/dev/null
    if [ "$mode" = complete ]; then
        [ "$failed" -eq 0 ]
    else
        [ "$failed" -eq 1 ]
    fi
done
echo 'selftest-control-proxy-proof: 4 fail-closed tally cases passed'
fixed_line=$(sed -n "s/^FIXED_ENV_LINE='\(.*\)'$/\1/p" "$PROOF")
pre_fix_line=$(sed -n "s/^PRE_FIX_ENV_LINE='\(.*\)'$/\1/p" "$PROOF")
[ "$fixed_line" = 'Environment=POST=1 ALLOW_START=1 ALLOW_STOP=1' ]
[ "$pre_fix_line" = 'Environment=CONTAINERS=1 POST=1 ALLOW_START=1 ALLOW_STOP=1' ]
[ "Environment=$(sed -n 's/^ *\*) proxy_desc=control proxy_env="\([^"]*\)" .*/\1/p' "$RENDERER")" = "$fixed_line" ]
grep -qx 'Environment=\$proxy_env' "$RENDERER"
[ "$(awk '/^Environment=/{print;exit}' "$FIXTURE_UNIT")" = "$fixed_line" ]
echo 'selftest-control-proxy-proof: the fixed Environment line matches the renderer and the shipped fixture'
# shellcheck disable=SC2034
FIXED_ENV_LINE="$fixed_line" PRE_FIX_ENV_LINE="$pre_fix_line"
plant_source=$(awk '/^plant_pre_fix_env\(\) \{/ { copy=1 } copy { print } copy && /^\}/ { exit }' "$PROOF")
restore_source=$(awk '/^restore_fixed_env\(\) \{/ { copy=1 } copy { print } copy && /^\}/ { exit }' "$PROOF")
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
printf '%s\n' "$fixed_line" >"$fixture/unit"
(
    eval "$plant_source"
    eval "$restore_source"
    plant_pre_fix_env "$fixture/unit"
    grep -qxF "$pre_fix_line" "$fixture/unit"
    if grep -q "$fixed_line" "$fixture/unit"; then
        echo 'FAIL: the planted unit still carries the fixed Environment line' >&2
        exit 1
    fi
    restore_fixed_env "$fixture/unit"
    grep -qxF "$fixed_line" "$fixture/unit"
    if grep -q "$pre_fix_line" "$fixture/unit"; then
        echo 'FAIL: the restored unit still carries the pre-fix Environment line' >&2
        exit 1
    fi
)
printf 'Environment=other=1\n' >"$fixture/other"
if (
    eval "$plant_source"
    plant_pre_fix_env "$fixture/other"
) >/dev/null 2>&1; then
    echo 'FAIL: the negative-control surgery accepted a unit without the fixed line' >&2
    exit 1
fi
echo 'selftest-control-proxy-proof: negative-control surgery round-trips and refuses a missing line'
cat >"$fixture/dc-unit" <<'UNIT'
[Unit]
Description=pithead control socket proxy
[Container]
ContainerName=docker-control
Image=tecnativa/docker-socket-proxy:fixture
Network=proxy.network
Environment=POST=1 ALLOW_START=1 ALLOW_STOP=1
Volume=/run/podman/podman.sock:/var/run/docker.sock:ro
Tmpfs=/run
Tmpfs=/tmp
PublishPort=127.0.0.1:12376:2375
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 128m --memory-swap 128m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
UNIT
rewrite() {
    awk -v name=proof-name -v image=fixture-live-image -v network=fixture-net -v port=12396 \
        -f "$AWK" "$1"
}
rewrite "$fixture/dc-unit" >"$fixture/output"
grep -qxF 'ContainerName=proof-name' "$fixture/output"
grep -qxF 'Image=fixture-live-image' "$fixture/output"
grep -qxF 'Network=fixture-net' "$fixture/output"
grep -qxF 'PublishPort=127.0.0.1:12396:2375' "$fixture/output"
grep -qxF 'Environment=POST=1 ALLOW_START=1 ALLOW_STOP=1' "$fixture/output"
grep -qxF 'Volume=/run/podman/podman.sock:/var/run/docker.sock:ro' "$fixture/output"
if grep -q '12376' "$fixture/output"; then
    echo 'FAIL: the fixture rewrite left the live port 12376' >&2
    exit 1
fi
for drift in missing-name duplicate-name missing-image missing-network missing-env duplicate-env missing-publish extra-publish; do
    case "$drift" in
    missing-name) awk '!/^ContainerName=/' "$fixture/dc-unit" >"$fixture/drift" ;;
    duplicate-name) awk '{print} END {print "ContainerName=other"}' "$fixture/dc-unit" >"$fixture/drift" ;;
    missing-image) awk '!/^Image=/' "$fixture/dc-unit" >"$fixture/drift" ;;
    missing-network) awk '!/^Network=/' "$fixture/dc-unit" >"$fixture/drift" ;;
    missing-env) awk '!/^Environment=/' "$fixture/dc-unit" >"$fixture/drift" ;;
    duplicate-env) awk '{print} END {print "Environment=other=1"}' "$fixture/dc-unit" >"$fixture/drift" ;;
    missing-publish) awk '!/^PublishPort=/' "$fixture/dc-unit" >"$fixture/drift" ;;
    extra-publish) awk '{print} END {print "PublishPort=18085:18085"}' "$fixture/dc-unit" >"$fixture/drift" ;;
    esac
    if rewrite "$fixture/drift" >/dev/null 2>&1; then
        echo "FAIL: fixture rewrite accepted $drift drift" >&2
        exit 1
    fi
done
echo 'selftest-control-proxy-proof: fixture rewrite and 8 renderer drift cases passed'
libpod_source=$(awk '/^prove_libpod_refused\(\) \{/ { copy=1 } copy { print } copy && /^\}/ { exit }' "$PROOF")
[ -n "$libpod_source" ]
for case in '403 301 0' '200 301 1' '404 301 1' '000 301 1' '403 200 1' '403 000 1'; do
    read -r answer dot want <<<"$case"
    rc=0
    (
        eval "$libpod_source"
        wait_ping() { :; }
        curl() {
            case "$*" in *--path-as-is*) printf -- '--path-as-is ' >>"$fixture/asked" ;; esac
            printf '%s\n' "$*" | grep -oE '(-X [A-Z]+ )?http://.*' >>"$fixture/asked"
            case "$*" in */../*) printf '%s' "$dot" ;; *) printf '%s' "$answer" ;; esac
        }
        prove_libpod_refused
    ) >/dev/null || rc=$?
    [ "$rc" -eq "$want" ]
    [ "$want" -ne 0 ] || mv "$fixture/asked" "$fixture/asked-all"
done
for port in 12375 12376; do
    base="http://127.0.0.1:$port"
    printf '%s\n' "-X GET $base/libpod/containers/p2pool/healthcheck" "-X GET $base/libpod/containers/json" \
        "-X POST $base/libpod/containers/pithead-no-such-container/start" \
        "--path-as-is $base/_ping/../libpod/containers/p2pool/healthcheck"
done | diff - "$fixture/asked-all"
grep -qx 'prove_libpod_refused' "$PROOF"
echo 'selftest-control-proxy-proof: the /libpod rows fail closed'
python_body=$(awk "/<<'PY'/{f=1;next} f&&/^PY\$/{exit} f{print}" "$PROOF")
printf '%s\n' "$python_body" >"$fixture/control.py"
grep -q 'DCRESULT' "$fixture/control.py"
grep -q 'request_timeout=60' "$fixture/control.py"
python3 -m py_compile "$fixture/control.py"
echo 'selftest-control-proxy-proof: the dashboard control heredoc compiles'
trap_source=$(grep -m1 "^trap 'echo \"FAIL: control-proxy proof stopped" "$PROOF")
[ -n "$trap_source" ]
grep -qx 'set -Eeuo pipefail' "$PROOF"
grep -qx 'exec 2>&1' "$PROOF"
stopped=$(bash -c "set -Eeuo pipefail
$trap_source
inner() { false; }
before=\$(inner)
echo not-reached" 2>/dev/null || true)
case "$stopped" in
*'FAIL: control-proxy proof stopped at line 4: before='*) ;;
*)
    echo 'FAIL: a silent set -e exit in the control-proxy proof names no line' >&2
    exit 1
    ;;
esac
case "$stopped" in *not-reached*) exit 1 ;; esac
echo 'selftest-control-proxy-proof: a failing proof step names its line and command'
grep -qF 'source "$SCRIPT_DIR/appliance-control-proxy-leg.sh"' "$SCRIPT_DIR/phases/provision-initial.sh"
grep -qF 'phase_provision_control_proxy_proof' "$SCRIPT_DIR/phases/provision-initial.sh"
grep -qF 'CONTROL_PROXY_UNIT_AWK_B64' "$WRAPPER"
grep -qF 'CONTROL_PROXY_UNIT_AWK_B64' "$PROOF"
grep -qxF "echo 'PASS: control-proxy allow-set proof complete'" "$PROOF"
grep -qF "grep -qxF 'PASS: control-proxy allow-set proof complete'" "$WRAPPER"
echo 'selftest-control-proxy-proof: the provision phase wires the proof and its completion gate agrees'
