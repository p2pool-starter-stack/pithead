import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
ROW = re.compile(r"^\s*(✓|✗) (.*)$")
REACH = "dashboard onion reachable from an independent external Tor client (#343/#360)"
RECOVER = "dashboard onion reachable from outside AFTER the tor restart (#424 recovery)"
KEYLESS = "dashboard onion refuses an independent client without a key (#2603)"
KEY_ERROR = "dashboard onion authorized probe obtains CLI credentials (#2603)"
RESTORED = "dashboard onion identity and environment restored exactly (#2603)"
UNITS = "control systemd units removed after the hardening phase (#477)"
RUNNING = "running dashboard and Caddy back on the phase-entry configuration (#2603)"
RUN_RESTORED = "original config and secrets restored exactly"
SKIP_LEG = "dashboard onion external reachability"
BENCH_ROWS = (REACH, RECOVER, UNITS, KEYLESS, RESTORED, RUNNING)
BASELINE = {
    "dashboard": {"secure": False, "onion": {"enabled": False, "client_auth": True}},
    "monero": {"mode": "local", "wallet_address": "4" + "A" * 94},
}
BASE_ENV = (
    "COMPOSE_PROFILES=local_node\nDASHBOARD_CONTROL_ENABLED=false\nDASHBOARD_ONION_ENABLED=false\n"
    "DASHBOARD_ONION_CLIENT_AUTH=true\n"
    "DASHBOARD_ONION_ADDRESS=placeholder\nDASHBOARD_ONION_CLIENT_PRIVKEY=placeholder\n"
)

PITHEAD = r"""#!/usr/bin/env bash
umask 077
envset() {
    local f="${3:-.env}"
    if grep -q "^$1=" "$f"; then sed "s|^$1=.*|$1=$2|" "$f" >"$f.t" && mv "$f.t" "$f"; else echo "$1=$2" >>"$f"; fi
}
envget() { sed -n "s/^$1=//p" .env | head -n1; }
env_get_file() { sed -n "s/^$2=//p" "$1" | head -n1; }
(return 0 2>/dev/null) && return 0
case "$1" in
apply)
    on=$(jq -r '.dashboard.onion.enabled // false' config.json)
    ca=$(jq -r 'if .dashboard.onion.client_auth == false then "false" else "true" end' config.json)
    ctl=$(jq -r '.dashboard.control.enabled // false' config.json)
    echo "apply onion=$on client_auth=$ca control=$ctl" >>"$STUB/events.log"
    if [ "$on" = true ] && [ "$ca" = false ] && [ "$ctl" = true ]; then exit 1; fi
    cp -p .env .env.next
    envset DASHBOARD_ONION_ENABLED "$on" .env.next
    envset DASHBOARD_ONION_CLIENT_AUTH "$ca" .env.next
    envset DASHBOARD_CONTROL_ENABLED "$ctl" .env.next
    if [ "$on" = true ] && [ "$(envget DASHBOARD_ONION_ADDRESS)" = placeholder ]; then
        envset DASHBOARD_ONION_ADDRESS "$(printf 'b%.0s' $(seq 56)).onion" .env.next
        envset DASHBOARD_ONION_CLIENT_PRIVKEY "SYNTHETICCLIENTKEY" .env.next
    fi
    changed=0
    cmp -s .env .env.next || changed=1
    if [ "$changed" = 0 ] && [ ! -e .env.apply-incomplete ]; then
        rm -f .env.next
        if [ -e .env.caddy-restart-pending ]; then
            cp Caddyfile "$STUB/caddy.loaded"
            rm -f .env.caddy-restart-pending
        fi
        echo "apply-result unchanged" >>"$STUB/events.log"
        exit 0
    fi
    restart=0
    [ ! -e .env.caddy-restart-pending ] || restart=1
    if [ "$changed" = 1 ]; then
        [ -e .env.apply-incomplete ] || : >.env.apply-incomplete
        : >.env.caddy-restart-pending
        mv .env.next .env
    else
        rm -f .env.next
    fi
    cmp -s .env Caddyfile || restart=1
    cp .env Caddyfile
    if [ "$on" = false ] && [ "${RESTORE_APPLY_DIE:-0}" = 1 ] && [ ! -e "$STUB/apply-died" ]; then
        touch "$STUB/apply-died"
        echo "apply-result died" >>"$STUB/events.log"
        exit 1
    fi
    if [ "$on" = true ]; then
        mkdir -p "$STUB/box/tor/dashboard"
        printf 'synthetic identity\n' >"$STUB/box/tor/dashboard/hs_ed25519_secret_key"
        chmod 700 "$STUB/box/tor/dashboard"
        chmod 600 "$STUB/box/tor/dashboard/hs_ed25519_secret_key"
    fi
    if [ "$on" = true ] && [ "${APPLY_FAIL:-0}" = 1 ]; then
        echo "apply-result failed" >>"$STUB/events.log"
        exit 1
    fi
    cp .env "$STUB/running.env"
    [ "$restart" = 0 ] || cp Caddyfile "$STUB/caddy.loaded"
    rm -f .env.apply-incomplete .env.caddy-restart-pending "$STUB/tor-stopped"
    echo "apply-result ok" >>"$STUB/events.log" ;;
onion-client-key)
    if [ "$(envget DASHBOARD_ONION_ENABLED)" = true ] && [ "$(envget DASHBOARD_ONION_CLIENT_AUTH)" = true ] &&
        [ "$(envget DASHBOARD_ONION_ADDRESS)" != placeholder ]; then
        echo x >>"$STUB/keys"
        n=$(wc -l <"$STUB/keys" | tr -d ' ')
        envset DASHBOARD_ONION_CLIENT_PRIVKEY "SYNTHETICCLIENTKEY$(printf '%s' "$n" | tr '1234567890' 'ABCDEFGHIJ')"
        if [ "$n" = "${CLIENT_EMPTY_ON:-}" ]; then
            echo "client-key empty" >>"$STUB/events.log"
            exit 0
        fi
        if [ "$n" = "${CLIENT_FAIL_ON:-}" ]; then
            echo "client-key refused" >>"$STUB/events.log"
            echo "CLIENT-CREDENTIAL-SECRET-SENTINEL" >&2
        else
            echo "client-key ok" >>"$STUB/events.log"
        fi
        a=$(envget DASHBOARD_ONION_ADDRESS)
        printf 'Dashboard onion address:  http://%s\n\n    %s:descriptor:x25519:%s\n' "$a" "${a%.onion}" "$(envget DASHBOARD_ONION_CLIENT_PRIVKEY)"
        [ "$n" != "${CLIENT_FAIL_ON:-}" ] || exit 1
    else
        echo "client-key refused" >>"$STUB/events.log"
        echo "no client key" >&2
        exit 1
    fi ;;
restart) echo "restart $2" >>"$STUB/events.log" ;;
esac
exit 0
"""
DOCKER = r"""#!/usr/bin/env bash
case "$1" in
compose)
    if [ "${2:-}" = stop ] && [ "${3:-}" = tor ]; then
        touch "$STUB/tor-stopped"
    elif [ "${2:-}" = up ] && [ "${3:-}" = -d ] && [ "${4:-}" = tor ]; then
        [ "${TOR_START_FAIL:-0}" = 0 ] || exit 1
        rm -f "$STUB/tor-stopped"
    fi ;;
ps) echo synthetic ;;
inspect)
    if [ "${2:-}" = dashboard ]; then cat "$STUB/running.env"; else echo '[{"Mounts":[]}]'; fi ;;
exec)
    if [ "${2:-}" = caddy ]; then
        [ "${*:3}$CADDY_SILENT" != "cat /config/caddy/autosave.json0" ] || jq -Rs '{loaded: .}' "$STUB/caddy.loaded"
        exit 0
    fi
    echo "touch: cannot touch '/.rootfs-write-probe': Read-only file system"; exit 1 ;;
run)
    addr="" stdin_key=0
    for a in "$@"; do case "$a" in ONION_ADDR=*) addr=${a#ONION_ADDR=} ;; AUTH_STDIN=1) stdin_key=1 ;; esac; done
    line=""
    [ "$stdin_key" = 1 ] && read -r line
    box="$STUB/box"
    want=$(sed -n 's/^DASHBOARD_ONION_ADDRESS=//p' "$box/.env")
    key=$(sed -n 's/^DASHBOARD_ONION_CLIENT_PRIVKEY=//p' "$box/.env")
    ca=$(sed -n 's/^DASHBOARD_ONION_CLIENT_AUTH=//p' "$box/.env")
    on=$(sed -n 's/^DASHBOARD_ONION_ENABLED=//p' "$box/.env")
    echo x >>"$STUB/probes"
    n=$(wc -l <"$STUB/probes" | tr -d ' ')
    keyed=no
    [ "$line" = "${want%.onion}:descriptor:x25519:$key" ] && keyed=yes
    ok=0
    if [ "$on" = true ] && [ "$addr" = "$want" ] && { [ "$ca" != true ] || [ "$keyed" = yes ]; }; then
        case ",${PROBE_FAIL_ON:-}," in *",$n,"*) ;; *) ok=1 ;; esac
    fi
    clean=yes
    if [ "$stdin_key" = 0 ]; then
        [ -z "$line" ] || clean=no
        case "${KEYLESS_RESULT:-}" in
        reachable) ok=1 ;;
        bootstrap) echo "probe $n keyed=no clean=$clean" >>"$STUB/events.log"; echo "PROBE-FAIL: tor did not bootstrap"; exit 2 ;;
        error) echo "probe $n keyed=no clean=$clean" >>"$STUB/events.log"; echo "unexpected failure"; exit 3 ;;
        esac
    fi
    case ",${PROBE_BOOTSTRAP_ON:-}," in
    *",$n,"*) echo "probe $n clean=$clean onion=provisioned keyed=$keyed ok=0" >>"$STUB/events.log"; echo "PROBE-FAIL: tor did not bootstrap PROBE-SECRET-SENTINEL"; exit 2 ;;
    esac
    case ",${PROBE_ERROR_ON:-}," in
    *",$n,"*) echo "probe $n clean=$clean onion=provisioned keyed=$keyed ok=0" >>"$STUB/events.log"; echo "PROBE-SECRET-SENTINEL"; exit 3 ;;
    esac
    echo "probe $n clean=$clean onion=$([ "$addr" = "$want" ] && echo provisioned || echo other) keyed=$keyed ok=$ok" >>"$STUB/events.log"
    if [ "$ok" = 1 ]; then echo "PROBE-OK: reachable"; exit 0; else echo "PROBE-FAIL: HTTP 000 PROBE-SECRET-SENTINEL"; exit 1; fi ;;
esac
exit 0
"""
DRIVER = r"""
set -uo pipefail
HERE="$PWD/tests/integration"
INTEGRATION_RUN_SUITE=1
while IFS= read -r lib; do
    # shellcheck disable=SC1090
    source "$HERE/$lib" >/dev/null 2>&1 || { echo "DRIVER-ERROR: cannot source $lib"; exit 90; }
done < <(sed -n 's|^source "\$HERE/\([^"]*\)".*|\1|p' "$HERE/run.sh")
declare -F run_hardening >/dev/null || { echo "DRIVER-ERROR: run_hardening is not defined"; exit 91; }
IT_MODE=local IT_REMOTE_DIR="$STUB/box" IT_PITHEAD=./pithead IT_CURRENT_SCENARIO=hardening OUT_DIR="$STUB/out"
BASELINE_CONFIG="${RUN_BASELINE_CONFIG:-$(cat "$STUB/box/config.json")}"
_SAFETY_RESTORE_ARMED=0 _SAFETY_FOREIGN_TRAP="" SAFETY_ARCHIVE="" SAFETY_RESTORE_FAILED=0
SAFETY_BACKUP=0 KEEP_STATE=0 _UPGRADE_RESTORE_ARMED=0
export PATH="$STUB:$PATH"
BASELINE_SECRET_FP="$(secret_fingerprint)"
wait_status_ok() { [ ! -e "$STUB/tor-stopped" ]; }
wait_for() { return 0; }
sleep() { :; }
capture_artifacts() { :; }
if [ "${INTERRUPT_PROBE:-0}" = 1 ]; then
    _onion_reachable_external() { kill -TERM $$; }
fi
run_hardening
[ "${RUN_LEVEL_RESTORE:-0}" != 1 ] || restore_run_baseline
"""

SUDO = r"""#!/usr/bin/env bash
[ "$1" != -n ] || shift
if [ "${3:-}" = restore ] && [ "${RESTORE_FAIL_ONCE:-0}" = 1 ]; then
    if [ ! -e "$STUB/restore-attempted" ]; then
        touch "$STUB/restore-attempted"
        "$@" || exit $?
        exit 1
    fi
fi
exec "$@"
"""


def parse_rows(text):
    rows = []
    for ln in text.splitlines():
        m = ROW.match(ANSI.sub("", ln).rstrip())
        if m:
            rows.append(("pass" if m[1] == "✓" else "fail", m[2].strip()))
    return rows


def drive(
    fail_on="",
    client_fail="",
    client_empty="",
    bootstrap_on="",
    error_on="",
    keyless="",
    apply_fail="0",
    interrupt="0",
    restore_fail="0",
    entry_auth=True,
    tor_start_fail="0",
    run_level="0",
    restore_apply_die="0",
    caddy_silent="0",
):
    with tempfile.TemporaryDirectory() as stub:
        s = Path(stub).resolve()
        box = s / "box"
        box.mkdir()
        entry = json.loads(json.dumps(BASELINE))
        entry["dashboard"]["onion"]["client_auth"] = entry_auth
        (box / "config.json").write_text(json.dumps(entry) + "\n")
        entry_env = BASE_ENV.replace(
            "DASHBOARD_ONION_CLIENT_AUTH=true",
            f"DASHBOARD_ONION_CLIENT_AUTH={str(entry_auth).lower()}",
        )
        (box / ".env").write_text(entry_env + f"TOR_DATA_DIR={box / 'tor'}\n")
        (box / ".env").chmod(0o600)
        (s / "running.env").write_bytes((box / ".env").read_bytes())
        (s / "caddy.loaded").write_bytes((box / ".env").read_bytes())
        (box / "Caddyfile").write_bytes((box / ".env").read_bytes())
        (box / "tor").mkdir()
        helper = box / "tests/integration/lib/hardening_onion_state.py"
        helper.parent.mkdir(parents=True)
        helper.write_text(Path("tests/integration/lib/hardening_onion_state.py").read_text())
        for name in ("10-installer-preseed.sh", "50-control-runner-provisioning.sh"):
            source = Path("lib/pithead") / name
            target = box / source
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(source.read_bytes())
        before_env = (box / ".env").read_bytes()
        for path, body in (
            (box / "pithead", PITHEAD),
            (s / "docker", DOCKER),
            (s / "systemctl", "#!/usr/bin/env bash\nexit 0\n"),
            (s / "sudo", SUDO),
        ):
            path.write_text(body)
            path.chmod(0o755)
        env = {
            **os.environ,
            "STUB": stub,
            "PROBE_FAIL_ON": fail_on,
            "CLIENT_FAIL_ON": client_fail,
            "CLIENT_EMPTY_ON": client_empty,
            "PROBE_BOOTSTRAP_ON": bootstrap_on,
            "PROBE_ERROR_ON": error_on,
            "KEYLESS_RESULT": keyless,
            "APPLY_FAIL": apply_fail,
            "INTERRUPT_PROBE": interrupt,
            "RESTORE_FAIL_ONCE": restore_fail,
            "RUN_BASELINE_CONFIG": json.dumps(BASELINE),
            "TOR_START_FAIL": tor_start_fail,
            "RUN_LEVEL_RESTORE": run_level,
            "RESTORE_APPLY_DIE": restore_apply_die,
            "CADDY_SILENT": caddy_silent,
        }
        r = subprocess.run(  # noqa: S603
            ["bash", "-c", DRIVER],  # noqa: S607
            capture_output=True,
            text=True,
            env=env,
            timeout=60,
        )
        out = ANSI.sub("", r.stdout + r.stderr)
        events = (s / "events.log").read_text().splitlines() if (s / "events.log").exists() else []
        final = json.loads((box / "config.json").read_text() or "null")
        recovery = bool(
            list(box.glob(".hardening-onion-*")) or list(box.glob("backups/.hardening-onion-*"))
        )
        running_current = (s / "running.env").read_bytes() == (box / ".env").read_bytes()
        caddy_current = (s / "caddy.loaded").read_bytes() == (box / "Caddyfile").read_bytes()
        restored_state = (
            (box / ".env").read_bytes() == before_env
            and not (box / "tor/dashboard").exists()
            and not recovery
        )
    err = re.search(r"DRIVER-ERROR: .*", out)
    return {
        "rows": parse_rows(out),
        "out": out,
        "events": events,
        "final": final,
        "restored_state": restored_state,
        "recovery": recovery,
        "running_current": running_current,
        "caddy_current": caddy_current,
        "returncode": r.returncode,
        "error": err[0] if err else "",
    }


def verdicts(run, name):
    return [v for v, t in run["rows"] if t == name]


def probes(events):
    return [
        (i, dict(kv.split("=", 1) for kv in e.split()[2:]))
        for i, e in enumerate(events)
        if e.startswith("probe ")
    ]


def bench_rows(text):
    text = ANSI.sub("", text)
    run = {"rows": parse_rows(text)}
    skipped = re.search(rf"^\s*- \[[a-z-]+\] leg\s+{re.escape(SKIP_LEG)}", text, re.M) is not None
    found = [verdicts(run, name) for name in BENCH_ROWS]
    ok = not skipped and all("pass" in v and "fail" not in v for v in found)
    return ok, skipped, found
