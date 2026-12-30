# shellcheck shell=bash
: "${STACK_SUITE:?Run through tests/stack/run.sh}"

echo "== unit: the appliance claims a free .local name and never pithead.local as a rig (#4648) =="
CL="$SANDBOX/claim"
mkdir -p "$CL"

cl_run() {
    (
        cd "$CL" || exit 1
        # shellcheck source=/dev/null
        source "$STACK"
        set -e
        local op="$1"
        shift
        is_appliance() { return 0; }
        log() { :; }
        warn() { :; }
        error() {
            echo "$*" >&2
            exit 1
        }
        appliance_mdns_taken() {
            [ -z "${CL_PROBE_ERR:-}" ] || return 2
            [ -f "taken-$1" ]
        }
        if [ -n "${CL_OD_SEQ:-}" ]; then
            od() {
                local n=0
                [ -f .od-count ] && n=$(cat .od-count)
                n=$((n + 1))
                printf '%s' "$n" > .od-count
                [ "$n" -eq 1 ] && printf ' ab cd ef\n' || printf ' 11 22 33\n'
            }
        fi
        appliance_mdns_settle() { :; }
        boot_is_removable() { [ -n "${CL_STICK:-}" ]; }
        appliance_mdns_interfaces() { :; }
        appliance_reconcile_mdns_interfaces() { return 1; }
        ensure_etc_overlay() { return 0; }
        hostname() { cat kernel-name 2>/dev/null || printf 'pithead-wizard'; }
        hostnamectl() {
            case "$1" in
            --static) hostname ;;
            hostname)
                [ -z "${CL_HOSTNAME_FAIL:-}" ] || return 1
                printf '%s' "$2" >kernel-name
                ;;
            esac
        }
        sudo() {
            case "$1" in
            hostnamectl)
                shift
                hostnamectl "$@"
                ;;
            systemctl | networkctl) ;;
            *) exit 91 ;;
            esac
        }
        # shellcheck disable=SC2034
        PITHEAD_DRY_RUN=0 DASHBOARD_HOST=auto
        # shellcheck disable=SC2034
        PITHEAD_MACHINE_ROLE_FILE="$PWD/machine-role"
        case "$op" in
        claim)
            appliance_claim_mdns_label "$1"
            ;;
        settled)
            appliance_settled_mdns_label "$@"
            ;;
        reconcile)
            reconcile_appliance_hostname "$@"
            hostname
            ;;
        fleet)
            local name
            for _ in $(seq 1 "$1"); do
                name=$(appliance_claim_mdns_label pithead-wizard)
                : >"taken-$name"
                printf '%s\n' "$name"
            done | sort -u | wc -l | tr -d ' '
            ;;
        published)
            busctl() { printf 's "%s"\n' "$BUSCTL_NAME"; }
            appliance_published_name
            ;;
        call) "$@" ;;
        published-down)
            busctl() { return 1; }
            hostname() { printf 'box'; }
            appliance_published_name
            ;;
        esac
    )
}

cl_reset() {
    rm -f "$CL"/taken-* "$CL"/kernel-name "$CL"/machine-role "$CL"/rig.json "$CL"/machine-name "$CL"/config.json "$CL"/.env
}

cl_reset
assert_eq "a free name is kept" "$(cl_run claim pithead-wizard)" 'pithead-wizard'
: >"$CL/taken-pithead-wizard"
assert_eq "a taken name gets the first free number" "$(cl_run claim pithead-wizard)" 'pithead-wizard-1'
: >"$CL/taken-pithead-wizard-1"
: >"$CL/taken-pithead-wizard-2"
assert_eq "the number keeps climbing to the first free value" "$(cl_run claim pithead-wizard)" 'pithead-wizard-3'
cl_reset
assert_eq "thirty appliances booted one after another each end up with a distinct name" "$(cl_run fleet 30)" '30'
assert_eq "a hundred appliances booted one after another each end up with a distinct name" "$(cl_run fleet 100)" '100'
cl_reset
printf 'a%.0s' {1..63} > /dev/null
LONG63=$(printf 'a%.0s' {1..63})
: >"$CL/taken-$LONG63"
LONG_CLAIM=$(cl_run claim "$LONG63")
assert_eq "a 63-character label takes a suffix that still fits in 63 characters" "${#LONG_CLAIM}" '63'
assert_eq "the suffixed long label keeps its stem" "$(printf '%s' "$LONG_CLAIM" | cut -c1-61)" "$(printf 'a%.0s' {1..61})"
unset LONG63 LONG_CLAIM
cl_reset
assert_eq "the setup page uses pithead-wizard when nothing conflicts" "$(cl_run reconcile wizard)" 'pithead-wizard'
: >"$CL/taken-pithead-wizard"
assert_eq "the setup page takes the next free name on a conflict" "$(cl_run reconcile wizard)" 'pithead-wizard-1'
cl_reset
assert_eq "a coordinator keeps pithead.local when it is free" "$(cl_run reconcile coordinator)" 'pithead'
rm -f "$CL/machine-name"
: >"$CL/taken-pithead"
assert_eq "a coordinator whose name is taken picks a free one" "$(cl_run reconcile coordinator)" 'pithead-1'
rm -f "$CL/kernel-name"
cl_reset
printf 'pithead pithead\n' >"$CL/machine-name"
: >"$CL/taken-pithead"
assert_eq "an established name is kept at boot, whatever answers for it on the LAN" "$(cl_run reconcile coordinator)" 'pithead'
cl_reset
printf 'DEPLOYMENT_COMPLETED=true\n' >"$CL/.env"
printf 'pithead' >"$CL/kernel-name"
: >"$CL/config.json"
: >"$CL/taken-pithead"
assert_eq "a coordinator installed before this change keeps pithead.local, whatever answers for it" "$(cl_run reconcile coordinator)" 'pithead'
rm -f "$CL/kernel-name"
assert_eq "an upgraded coordinator's name is remembered as established" "$(cat "$CL/machine-name")" 'pithead pithead'
cl_reset
: >"$CL/config.json"
: >"$CL/taken-pithead"
printf 'old-name' >"$CL/kernel-name"
: >"$CL/taken-rack"
assert_eq "a deployed coordinator renaming to a taken label probes instead of keeping the upgrade exception" "$(cl_run settled rack coordinator)" 'rack-1'
rm -f "$CL/kernel-name" "$CL/taken-rack"
assert_eq "a coordinator being set up for the first time probes even though its config is in place" "$(cl_run reconcile coordinator)" 'pithead-1'
cl_reset
printf 'DEPLOYMENT_COMPLETED=true\n' >"$CL/.env"
: >"$CL/taken-rack"
printf 'pithead pithead\n' >"$CL/machine-name"
assert_eq "renaming a deployed coordinator probes the new name" "$(cl_run settled rack coordinator)" 'rack-1'
cl_reset
assert_eq "a probe that cannot run claims the name and asks again at the next boot" "$(
    CL_PROBE_ERR=1 cl_run reconcile coordinator
    : >"$CL/taken-pithead"
    printf 'DEPLOYMENT_COMPLETED=true\n' >"$CL/.env"
    cl_run reconcile coordinator
)" 'pitheadpithead-1'
cl_reset
assert_eq "a coordinator whose hostname cannot be set fails the apply" "$(CL_HOSTNAME_FAIL=1 cl_run reconcile coordinator >/dev/null 2>&1 && echo ok || echo failed)" 'failed'
assert_eq "the setup page carries on when its hostname cannot be set" "$(CL_HOSTNAME_FAIL=1 cl_run reconcile wizard >/dev/null 2>&1 && echo ok || echo failed)" 'ok'
printf 'rack-2 rack-2\n' >"$CL/machine-name"
assert_eq "renaming the machine drops the remembered claim of the old name" "$(cl_run settled rack coordinator)" 'rack'
cl_reset
assert_eq "a machine running from the shared install stick claims a name but remembers none" "$(
    CL_STICK=1 cl_run settled pithead coordinator
    [ -e "$CL/machine-name" ] && echo remembered || echo forgotten
)" 'pitheadforgotten'
assert_eq "a first claim is remembered for the next boot" "$(
    cl_reset
    : >"$CL/taken-pithead"
    cl_run reconcile coordinator >/dev/null
    cat "$CL/machine-name"
)" 'pithead pithead-1'
cl_reset
printf '{"worker":"Rig One!","pool":"x:3333"}\n' >"$CL/rig.json"
printf 'rig\n' >"$CL/machine-role"
assert_eq "a rig adopts its worker name as its hostname" "$(cl_run reconcile rig)" 'rig-one'
assert_eq "a rig is recognised from its role marker too" "$(cl_run reconcile)" 'rig-one'
rm -f "$CL/machine-name"
: >"$CL/taken-rig-one"
assert_eq "a rig whose name is taken on the LAN takes the next free one" "$(cl_run reconcile rig)" 'rig-one-1'
cl_reset
printf 'rig\n' >"$CL/machine-role"
: >"$CL/taken-pithead"
assert_eq "a rig never falls back to pithead" "$(cl_run reconcile rig)" 'rig'
cl_reset
printf '{"worker":"rig-7"}\n' >"$CL/rig.json"
printf 'both\n' >"$CL/machine-role"
assert_eq "a coordinator with its own miner is not renamed after the worker" "$(cl_run reconcile)" 'pithead'
cl_reset
printf '{"worker":"Pithead"}\n' >"$CL/rig.json"
assert_eq "a rig whose worker is called pithead still never announces pithead.local" "$(cl_run reconcile rig)" 'rig-pithead'
cl_reset
assert_eq "the console shows the name avahi publishes, including a conflict rename" "$(BUSCTL_NAME=pithead-wizard-2.local cl_run published)" 'pithead-wizard-2.local'
assert_eq "without avahi the kernel hostname is the fallback" "$(cl_run published-down)" 'box.local'
assert_eq "a worker name becomes a DNS label" "$(cl_run call appliance_mdns_label 'Rig_One.Two!')" 'rig-one-two'
assert_eq "an empty worker name gives no label" "$(cl_run call appliance_mdns_label '!!')" ''
assert_eq "a long worker name stays a valid label with room for a suffix" "$(cl_run call appliance_mdns_label "$(printf 'a%.0s' {1..80})" | wc -c | tr -d ' ')" '55'
assert_eq "a fresh rig's default worker is random, never the shared image hostname" "$(cl_run call rig_default_worker | grep -cE '^rig-[0-9a-f]{6}$')" '1'
[ "$(cl_run call rig_default_worker)" != "$(cl_run call rig_default_worker)" ] && ok "two fresh rigs do not suggest the same worker" || bad "two fresh rigs do not suggest the same worker" "identical"
cl_reset
printf '{"worker":"shed-3","pool":"x:3333","access_token":"tok"}\n' >"$CL/rig.json"
assert_eq "setting up an installed rig again suggests its own worker name" "$(cl_run call rig_default_worker)" 'shed-3'
printf '{"worker":"shed-3","pool":"x:3333"}\n' >"$CL/rig.json"
assert_eq "the shared install stick never suggests the last rig's worker name" "$(CL_STICK=1 cl_run call rig_default_worker | grep -cE '^rig-[0-9a-f]{6}$')" '1'
cl_reset
: >"$CL/taken-rig-abcdef"
assert_eq "a generated worker whose name is already taken is drawn again" "$(CL_OD_SEQ=1 cl_run call rig_default_worker)" 'rig-112233'
cl_reset
printf '{"worker":"shed-3","pool":"x:3333","access_token":"tok"}\n' >"$CL/rig.json"
assert_eq "a saved rig on removable media keeps its worker name" "$(CL_STICK=1 cl_run call rig_default_worker)" 'shed-3'
blank_worker() { (
    mkdir -p "$CL/spool"
    printf '{"pool":"10.0.0.5:3333"}' >"$CL/spool/rig-request.json"
    timeout() { return 0; }
    export -f timeout
    cl_run call firstboot_consume_rig "$CL/spool" >/dev/null 2>&1
    jq -r '[.worker, .access_token // "none"] | join(" ")' "$CL/rig.json"
); }
assert_eq "a blank worker on set up again keeps the name and its control token" "$(blank_worker)" 'shed-3 tok'
normalize_worker() { (
    mkdir -p "$CL/spool"
    printf '{"pool":"10.0.0.5:3333","worker":"%s"}' "$1" >"$CL/spool/rig-request.json"
    timeout() { return 0; }
    stat() { if [ "$1" = "-c" ]; then case "$2" in %u) id -u ;; %h) hostname ;; %g) id -g ;; *) command stat "$@" ;; esac; else command stat "$@"; fi; }
    mv() { if [ "$1" = "-fT" ]; then shift; command mv -f "$@"; else command mv "$@"; fi; }
    export -f timeout stat mv
    cl_run call firstboot_consume_rig "$CL/spool" >/dev/null 2>&1
    jq -r '.worker' "$CL/rig.json"
); }
rm -f "$CL/rig.json"
assert_eq "an accepted worker is stored as the label the rig publishes" "$(normalize_worker 'Rig One!')" 'rig-one'
rm -f "$CL/rig.json"
assert_eq "a worker with consecutive hyphens is stored collapsed, matching its hostname" "$(normalize_worker 'shed--3')" 'shed-3'
rm -f "$CL/rig.json"
printf '{"worker":"shed-3","pool":"x:3333","access_token":"tok"}\n' >"$CL/rig.json"
assert_eq "a blank worker on a USB rig with a saved token keeps the name and token" "$(CL_STICK=1 blank_worker)" 'shed-3 tok'
rm -f "$CL/rig.json"
assert_eq "a blank worker on a fresh rig lands a generated name and no token" "$(blank_worker | grep -cE '^rig-[0-9a-f]{6} none$')" '1'
rm -rf "$CL/spool"
unset -f blank_worker

echo "== unit: the mDNS probe sees a real responder and ignores this machine's own answers (#4648) =="
PR="$SANDBOX/probe"
mkdir -p "$PR"
cat >"$PR/responder.py" <<'PYEOF'
import socket, struct, sys

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("127.0.0.1", 0))
open(sys.argv[1], "w").write(str(sock.getsockname()[1]))
sock.settimeout(8)
try:
    while True:
        data, src = sock.recvfrom(9000)
        if b"\x0ataken-name\x05local" in data.lower():
            reply = struct.pack(">6H", 0, 0x8400, 1, 1, 0, 0) + data[12:] + data[12:-4] + struct.pack(">2HIH4s", 1, 1, 120, 4, bytes([192, 0, 2, 9]))
            sock.sendto(reply, src)
except socket.timeout:
    pass
PYEOF
python3 "$PR/responder.py" "$PR/port" &
PR_PID=$!
for _ in $(seq 50); do
    [ -s "$PR/port" ] && break
    sleep 0.1
done
probe() { (
    # shellcheck source=/dev/null
    source "$STACK"
    hostname() { printf '%s' "$PROBE_OWN"; }
    PITHEAD_MDNS_ADDR=127.0.0.1 PITHEAD_MDNS_PORT=$(cat "$PR/port") appliance_mdns_taken "$1" && echo taken || echo free
); }
assert_eq "a name another host answers for is taken" "$(PROBE_OWN='' probe taken-name)" 'taken'
assert_eq "a name nobody answers for is free" "$(PROBE_OWN='' probe nobody-here)" 'free'
assert_eq "this machine's own answer never makes its name look taken" "$(PROBE_OWN=127.0.0.1 probe taken-name)" 'free'
kill "$PR_PID" 2>/dev/null || true
wait "$PR_PID" 2>/dev/null || true
unset CL PR PR_PID
