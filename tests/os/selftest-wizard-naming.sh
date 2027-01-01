#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/wizard-naming-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat >"$work/bin/avahi-publish" <<'PUBLISH'
#!/usr/bin/env bash
[ "$1 $2" = '-a -R' ] || exit 64
case "$CASE" in *no-avahi*)
    printf 'Failed to create client object: Daemon not running\n' >&2
    exit 1
    ;;
esac
case "$CASE/$3" in *refused*/pithead.local | *contested*)
    printf 'Failed to add address: Local name collision\n' >&2
    exit 1
    ;;
esac
sleep 0.3
if ! mkdir "$LAN/$3" 2>/dev/null; then
    printf "Name collision, picking new name '(null)'.\n" >&2
    exec sleep 20
fi
printf '%s' "$CASE" >"$LAN/$3/owner"
trap 'rm -rf "${LAN:?}/$3"; exit 0' TERM
printf "Established under name '%s'\n" "$3" >&2
while :; do sleep 0.1; done
PUBLISH
chmod +x "$work/bin/avahi-publish"
export PATH="$work/bin:$PATH"

run_case() (
    export CASE="$1" LAN="$work/lan-${2:-$1}"
    mkdir -p "$work/$CASE/preseed" "$LAN"
    cd "$work/$CASE"
    # shellcheck source=/dev/null
    source "$ROOT/pithead"
    # shellcheck disable=SC2034
    PRESEED_DIR="$PWD/preseed" PITHEAD_AVAHI_CONF="$PWD/absent" PITHEAD_BOOT_IPV4_WAIT=0
    printf 'pithead-wizard' >kernel-name
    case "$CASE" in
    rig-landed*)
        printf '{"worker":"shed","pool":"192.0.2.1:3333","access_token":"0123456789abcdef0123456789abcdef"}' >preseed/pithead-rig.json
        mkdir "$LAN/shed.local"
        ;;
    *-sibling) printf 'shed-9' | tee kernel-name >announced ;;
    *taken*) mkdir "$LAN/pithead.local" "$LAN/shed.local" ;;
    esac
    trace() { printf '%s\n' "$*" >>trace; }
    hostname() {
        case "${1:-}" in
        -I) printf '192.0.2.10 \n' ;;
        *) cat kernel-name ;;
        esac
    }
    hostnamectl() {
        case "$1" in
        --static) cat kernel-name ;;
        hostname) case "$CASE" in *rename-fails*) return 1 ;; *) printf '%s' "$2" >kernel-name ;; esac ;;
        esac
    }
    sudo() {
        case "$1" in
        hostnamectl | systemctl) "$@" ;;
        *) : ;;
        esac
    }
    systemctl() {
        case "$CASE" in *restart-fails*) return 1 ;; esac
        [ ! -d "$LAN/$(hostname).local" ] || trace "renamed while the name was held"
        hostname >announced
    }
    busctl() {
        local name
        name=$(cat announced 2>/dev/null || hostname)
        case "$CASE/$name" in
        coordinator-renumbered/pithead) name=pithead-2 ;;
        rig-renumbered/shed) name=shed-2 ;;
        esac
        printf 's "%s.local"\n' "$name"
    }
    appliance_mdns_taken() {
        local n=0
        [[ "$CASE" != *contested* ]] || return 0
        if [[ "$CASE" == overlap-* ]] && [ ! -e probed ]; then
            : >probed
            : >"$LAN/probed-$CASE"
            while [ "$(find "$LAN" -name 'probed-*' | wc -l)" -lt 2 ] && [ "$n" -lt 100 ]; do
                command sleep 0.1
                n=$((n + 1))
            done
        fi
        [ -d "$LAN/$1.local" ] && [ "$(cat "$LAN/$1.local/owner" 2>/dev/null)" != "$CASE" ]
    }
    appliance_mdns_settle() { :; }
    appliance_mdns_interfaces() { :; }
    ensure_etc_overlay() { :; }
    is_appliance() { return 0; }
    boot_is_removable() { [ "$from_stick" = 1 ]; }
    installer_mode_available() { [ "$from_stick" = 1 ]; }
    local from_stick=0
    [[ "$CASE" != installer-* ]] || from_stick=1
    restore_submission_dir() { printf '%s/restore' "$PWD"; }
    container_engine() { printf fixture_engine; }
    fixture_engine() { [ "$1" != inspect ] || printf true; }
    # shellcheck disable=SC2034
    export_build_provenance() { PITHEAD_REGISTRY=fixture STACK_VERSION=dev; }
    stage_wizard_spool() { mkdir -p "$1"; }
    prepare_wizard_spool() { mkdir -p "$1"; }
    preseed_token() { printf token; }
    resolve_default() { printf '%s' "$1"; }
    remote_node_addresses_allowed() { :; }
    preflight_remote_nodes() { :; }
    bash() { :; }
    wizard_prepare_miner_connection() { printf '{}'; }
    for stub in clear_legacy_wizard_snapshots clear_restore_stages wizard_clear_restore_state clear_setup_candidate \
        clear_restore_submission clear_restore_carry wizard_clear_submission_transaction load_baked_images \
        wizard_host_addresses wizard_announce_setup wizard_clear_announcement ensure_appliance_dashboard_password \
        apply_appliance_defaults wizard_publish_retry_config wizard_install_begin mount wizard_cleanup_installer_credentials \
        control_audit_provisioned warn log reset_slot_restore_good prefill_from_previous_install; do
        eval "$stub() { :; }"
    done
    install_file() {
        case "$2" in "$PWD"/*) cat "$1" >"$2" ;; esac
    }
    consume_install_request() { trace "install kernel=$(hostname)"; }
    wizard_install_finish() { :; }
    _console() { printf '%s\n' "$@" >>console; }
    wizard_spool_publish() {
        local spool="$1" name="$2"
        shift 2
        "$@" >"$spool/$name"
    }
    wizard_spool_read() { cat "$1/$2"; }
    wizard_spool_has() { [ -e "$1/$2" ]; }
    write_handoff_card() {
        cat >card.json
        trace "card kernel=$(hostname) held=$(cat "$LAN/$(jq -r '.dashboard // ("x//" + .worker + ".local") | split("//")[1]' card.json)/owner" 2>/dev/null)"
        [[ "$CASE" == *no-ack* ]] || : >data/firstboot/handoff-ack
    }
    firstboot_consume_restore() { return 2; }
    firstboot_consume_rig() {
        [[ "$CASE" == *rig-* ]] || return 2
        [ ! -e data/firstboot/error.txt ] || returned_to_form
        printf '{"worker":"%s","pool":"192.0.2.1:3333","access_token":"0123456789abcdef0123456789abcdef"}' "${RIG_WORKER:-shed}" >rig.json
        [ "$from_stick" = 0 ] || : >data/firstboot/install-request
    }
    firstboot_consume_spool() {
        [ ! -e submitted ] || returned_to_form
        : >submitted
        printf '{}' >"$2"
    }
    returned_to_form() {
        trace "form held=$(cat "$LAN"/*/owner 2>/dev/null)"
        exit 73
    }
    rig_coordinator_ip() { :; }
    provision_rig_miner() { (reconcile_appliance_hostname rig); }
    setup_confirmed() {
        trace "setup kernel=$(hostname)"
        reconcile_appliance_hostname
        resolve_dashboard_host
        trace "rendered $HOST_IP"
    }
    sleep() {
        case "$1" in
        0.*) command sleep "$1" ;;
        esac
    }
    firstboot_wizard </dev/null
)
failures=0
check() {
    if [ "$2" = "$3" ]; then
        printf 'PASS: %s\n' "$1"
    else
        printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
seen() { paste -sd' ' "$work/$1/trace" 2>/dev/null || true; }
card() { jq -r "$2" "$work/$1/card.json" 2>/dev/null || true; }
held() { find "$work/lan-$1" -name owner | wc -l | tr -d ' '; }
for name in coordinator-free coordinator-taken coordinator-renumbered coordinator-no-ack installer-taken installer-no-ack \
    rig-taken rig-rename-fails rig-renumbered rig-plain installer-rig-taken coordinator-no-avahi \
    coordinator-refused installer-rig-no-ack rig-landed coordinator-contested; do
    run_case "$name" >"$work/$name.log" 2>&1 &
done
RIG_WORKER=Shed_3 run_case rig-saved-name >"$work/rig-saved-name.log" 2>&1 &
RIG_WORKER=collision-shed run_case rig-odd-name >"$work/rig-odd-name.log" 2>&1 &
RIG_WORKER=shed-7 run_case rig-restart-fails-sibling >"$work/rig-restart-fails-sibling.log" 2>&1 &
RIG_WORKER=shed-7 run_case rig-rename-fails-sibling >"$work/rig-rename-fails-sibling.log" 2>&1 &
run_case overlap-a overlap >"$work/overlap-a.log" 2>&1 &
run_case overlap-b overlap >"$work/overlap-b.log" 2>&1 &
wait

check "the card's name is held on the network before it is shown, and the page keeps its own name until setup" \
    "$(seen coordinator-free)" 'card kernel=pithead-wizard held=coordinator-free setup kernel=pithead-wizard rendered pithead.local'
check "the machine takes the name its card showed" "$(card coordinator-free .dashboard) $(cat "$work/coordinator-free/kernel-name")" 'https://pithead.local pithead'
check "a machine that cannot hold a name still shows its card and finishes setup" \
    "$(card coordinator-no-avahi .dashboard) $(seen coordinator-no-avahi)" 'https://pithead.local card kernel=pithead-wizard held= setup kernel=pithead-wizard rendered pithead.local'
check "a taken name is never on the card" "$(card coordinator-taken '.dashboard + " " + .stratum')" 'https://pithead-1.local stratum+tcp://pithead-1.local:3333'
check "a taken name is never rendered" "$(seen coordinator-taken)" 'card kernel=pithead-wizard held=coordinator-taken setup kernel=pithead-wizard rendered pithead-1.local'
check "two machines set up at the same moment show two different addresses" \
    "$(printf '%s\n' "$(card overlap-a .dashboard)" "$(card overlap-b .dashboard)" | sort | paste -sd' ')" 'https://pithead-1.local https://pithead.local'
for name in overlap-a overlap-b; do
    check "$name renders the address its card showed" "$(tail -n 1 "$work/$name/trace" 2>/dev/null)" "rendered $(card "$name" '.dashboard | sub("https://"; "")')"
done
check "a renumber after the card asks for no second confirmation" \
    "$(seen coordinator-renumbered)" 'card kernel=pithead-wizard held=coordinator-renumbered setup kernel=pithead-wizard rendered pithead-2.local'
check "a renumber after the card is announced with the new addresses" \
    "$(grep -A2 'Another device took pithead.local' "$work/coordinator-renumbered/console" | tail -n 2 | tr -d ' ' | paste -sd' ')" 'https://pithead-2.local stratum+tcp://pithead-2.local:3333'
check "a name that held is not announced as lost" "$(grep -c 'Another device took' "$work/coordinator-free/console" || true)" '0'
check "an unconfirmed card does not rename the machine; setup does" \
    "$(seen coordinator-no-ack)" 'card kernel=pithead-wizard held=coordinator-no-ack setup kernel=pithead-wizard rendered pithead.local'
check "the installer shows a free name and never renames the stick" "$(card installer-taken .dashboard) $(seen installer-taken)" \
    'https://pithead-1.local card kernel=pithead-wizard held=installer-taken install kernel=pithead-wizard'
check "an unconfirmed install neither renames nor erases, and gives the name back with the form" "$(seen installer-no-ack) $(cat "$work/installer-no-ack/kernel-name")" \
    'card kernel=pithead-wizard held=installer-no-ack form held= pithead-wizard'
check "an unconfirmed rig install gives the name back with the form" "$(seen installer-rig-no-ack)" \
    'card kernel=pithead-wizard held=installer-rig-no-ack form held='
check "when another device holds every name, the card gives this machine's address and no name" \
    "$(card coordinator-contested '.dashboard + " " + .stratum') $(grep -c 'Another device took' "$work/coordinator-contested/console" || true)" 'https://192.0.2.10 stratum+tcp://192.0.2.10:3333 0'
check "a name only Avahi knows is taken is passed over" "$(card coordinator-refused .dashboard) $(seen coordinator-refused)" \
    'https://pithead-1.local card kernel=pithead-wizard held=coordinator-refused setup kernel=pithead-wizard rendered pithead-1.local'
check "an installed rig whose name was taken before its first boot takes the free one everywhere" \
    "$(jq -r .worker "$work/rig-landed/rig.json") $(cat "$work/rig-landed/kernel-name") $(grep -c 'rig (shed-1 ->' "$work/rig-landed/console")" 'shed-1 shed-1 1'
check "a rig whose announcement cannot restart keeps the worker the user chose" "$(jq -r .worker "$work/rig-restart-fails-sibling/rig.json")" 'shed-7'
check "an unconfirmed install says so" "$(cat "$work/installer-no-ack/data/firstboot/error.txt")" 'Credentials were never confirmed — nothing was installed. Submit again when you are ready.'
check "a taken rig name is replaced in the settings, the card and the hostname" \
    "$(jq -r .worker "$work/rig-taken/rig.json") $(card rig-taken '.worker + " " + .taken') $(cat "$work/rig-taken/kernel-name")" 'shed-1 shed-1 shed shed-1'
check "a taken rig name keeps the rig's control token" "$(jq -r .access_token "$work/rig-taken/rig.json")" '0123456789abcdef0123456789abcdef'
check "the installer stages the name the rig's card showed" "$(card installer-rig-taken .worker) $(seen installer-rig-taken)" \
    'shed-1 card kernel=pithead-wizard held=installer-rig-taken install kernel=pithead-wizard'
check "a free rig name is kept and not reported as taken" \
    "$(jq -r .worker "$work/rig-plain/rig.json") $(card rig-plain '.worker + " " + (.taken // "free")') $(cat "$work/rig-plain/kernel-name")" 'shed shed free shed'
check "a rig that cannot be renamed keeps the worker the user chose" \
    "$(jq -r .worker "$work/rig-rename-fails/rig.json") $(cat "$work/rig-rename-fails/kernel-name")" 'shed pithead-wizard'
check "a rig Avahi renumbers takes that name everywhere" \
    "$(jq -r .worker "$work/rig-renumbered/rig.json") $(cat "$work/rig-renumbered/kernel-name") $(grep -c 'saved: shed-2 (shed-2.local)' "$work/rig-renumbered/console")" 'shed-2 shed-2 1'
check "a saved worker name that is not a label stays the worker name" \
    "$(jq -r .worker "$work/rig-saved-name/rig.json") $(card rig-saved-name .worker) $(cat "$work/rig-saved-name/kernel-name")" 'Shed_3 Shed_3 shed-3'
for _ in $(seq 30); do
    [ -n "$(find "$work"/lan-* -name owner)" ] || break
    sleep 0.1
done
check "a worker name that contains the word collision is not read as a conflict" \
    "$(card rig-odd-name '.worker + " " + (.taken // "free")') $(seen rig-odd-name)" 'collision-shed free card kernel=pithead-wizard held=rig-odd-name'
check "a rig that cannot be renamed does not take its old name for a renumber" \
    "$(jq -r .worker "$work/rig-rename-fails-sibling/rig.json")" 'shed-7'
left=0
for name in coordinator-free coordinator-taken coordinator-renumbered coordinator-no-ack installer-taken installer-no-ack \
    rig-taken rig-rename-fails rig-renumbered rig-plain installer-rig-taken rig-saved-name overlap; do
    left=$((left + $(held "$name")))
done
check "no name stays held when the wizard ends" "$left" '0'
first_card_row() (
    guest="$work/guest-$1" resolves="$2"
    # shellcheck disable=SC2034
    ip=192.0.2.10 SERIAL="$guest.serial" HARNESS_WALLET=wallet PROVISION_DASHBOARD_HOST=fixture-box
    printf 'pithead-wizard' >"$guest"
    printf 'pit-NEWTKN\n' >"$guest.serial"
    # shellcheck source=tests/os/appliance-hostname-leg.sh
    source "$ROOT/tests/os/appliance-hostname-leg.sh"
    # shellcheck source=tests/os/setup-failure-recovery-leg.sh
    source "$ROOT/tests/os/setup-failure-recovery-leg.sh"
    ok() { printf 'ok %s\n' "$*"; }
    bad() { printf 'bad %s\n' "$*"; }
    sleep() { :; }
    _wait_setup_page() { :; }
    provision_browser_submit() { printf 200; }
    _ssh() {
        case "$1" in
        hostname) cat "$guest" ;;
        "getent ahostsv4 'fixture-box.local'"*) printf '%s' "$resolves" ;;
        *'seq 1500'*) printf 'seen=1 at_failure=DEPLOYMENT_COMPLETED=false\n' ;;
        esac
    }
    curl() {
        case "$*" in
        */api/handoff*) printf '{"password":"planted"}' ;;
        */handoff-ack*) printf 'fixture-box' >"$guest" ;;
        */auth*) printf 'wizard_session\n' >"$guest.jar" ;;
        */api/wizard-state*) printf '{"stage":"failed","error":"planted","config":{"monero":{"wallet_address":"wallet"},"tari":{"mode":"local"}}}' ;;
        esac
    }
    provision_setup_failure_recovery "$ip" "$guest.jar" pit-OLDTKN >"$guest.rows"
    printf '%s %s ' "$(cat "$guest")" "$(grep -c 'host setup failure reopens' "$guest.rows")"
    grep '#4648' "$guest.rows"
)
check "the KVM row reads the first card, before setup renames the guest" "$(first_card_row held 192.0.2.10)" \
    'fixture-box 1 ok fixture-box.local is held for this machine while the card is unconfirmed, and the page keeps pithead-wizard.local (#4648)'
check "the KVM row is red when nothing answers for the name" "$(first_card_row unheld '')" \
    "fixture-box 1 bad before the first card is confirmed the kernel name is 'pithead-wizard' and fixture-box.local resolves to nothing; expected pithead-wizard and this guest (#4648)"
check "the KVM row is red when another address answers for the name" "$(first_card_row elsewhere 192.0.2.77)" \
    "fixture-box 1 bad before the first card is confirmed the kernel name is 'pithead-wizard' and fixture-box.local resolves to another address (192.0.2.77); expected pithead-wizard and this guest (#4648)"
[ "$failures" -eq 0 ] || {
    tail -n 5 "$work"/*.log
    exit 1
}
printf 'wizard naming self-test: PASS\n'
