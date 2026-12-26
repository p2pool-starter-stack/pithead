# shellcheck shell=bash
: "${STACK_SUITE:?Run through tests/stack/run.sh}"

echo "== unit: coordinator hostname follows saved config only at mutation boundaries =="
HN="$SANDBOX/hostname"
mkdir -p "$HN"

hn_run() {
    (
        cd "$HN" || exit 1
        printf '{}\n' >config.json
        # shellcheck source=/dev/null  # CLI is its own lint root (#2632)
        source "$STACK"
        set -e
        printf 'old-name' >kernel-name
        printf 'old-name' >static-name
        : >calls
        rm -f .env.apply-incomplete Caddyfile
        printf 'HOST_IP=old-name.local\n' >.env
        local kind="$1" mode="${4:-changed}" f
        DASHBOARD_HOST="$2" PITHEAD_DRY_RUN=0
        PITHEAD_AVAHI_CONF="$PWD/absent-avahi.conf"
        is_appliance() { [ "$kind" = appliance ]; }
        hostname() {
            case "${1:-}" in
            -I) printf '192.168.1.10\n' ;;
            '') cat kernel-name ;;
            *)
                printf '%s' "$1" >kernel-name
                printf 'hostname %s\n' "$1" >>calls
                ;;
            esac
        }
        # hostnamectl is the one call left to fix #2350: it must land BOTH names from the single
        # `hostnamectl hostname NAME` verb, so a reader of either — `hostname` (transient) or
        # `hostnamectl --static` — sees the same applied name. ensure_etc_overlay is the real
        # /etc-overlay mount; a no-op here, unit-proven on its own in the mDNS suite below.
        ensure_etc_overlay() { return 0; }
        hostnamectl() {
            case "$1" in
            --static) cat static-name 2>/dev/null || printf 'old-name' ;;
            hostname)
                printf '%s' "$2" >kernel-name
                printf '%s' "$2" >static-name
                printf 'hostname %s\n' "$2" >>calls
                ;;
            esac
        }
        sudo() {
            case "$1" in
            hostname)
                shift
                hostname "$@"
                ;;
            hostnamectl)
                shift
                hostnamectl "$@"
                ;;
            systemctl) printf '%s\n' "$*" >>calls ;;
            *)
                echo "UNEXPECTED sudo" >&2
                exit 91
                ;;
            esac
        }
        error() {
            echo "$*" >&2
            exit 1
        }
        log() { :; }
        warn() { :; }
        case "$3" in
        resolve)
            resolve_dashboard_host
            printf 'host=%s kernel=%s static=%s calls=%s\n' "$HOST_IP" "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        names)
            resolve_dashboard_host
            printf '%s\n' "$(appliance_cert_alt_string)"
            ;;
        cert)
            resolve_dashboard_host
            PITHEAD_TLS_DIR="$PWD/tls"
            appliance_mint_cert >/dev/null
            cert_san_string "$PITHEAD_TLS_DIR/wizard.crt"
            ;;
        reconcile)
            reconcile_appliance_hostname
            printf 'kernel=%s static=%s calls=%s\n' "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        apply | dry | render | setup)
            # Drive the real verb's ordering; replace only unrelated services and I/O.
            for f in require_env ensure_onion_password parse_and_validate_config load_preserved_state \
                ensure_directories mutation_lock_acquire mutation_lock_release provision_node_onions \
                inject_service_configs provision_control_runner provision_onion_client_auth \
                provision_ssh_access provision_console_login render_local_miner_config \
                migrate_compose_project apply_tor_egress_firewall migrate_dashboard_data \
                provision_local_miner announce_dashboard_url check_prerequisites ensure_config_exists \
                preflight_resources check_stratum_exposure prepare_directories; do
                eval "$f() { :; }"
            done
            onion_missing() { return 1; }
            is_deployed() { return 0; }
            render_env() { printf 'HOST_IP=%s\n' "$HOST_IP" >"${1:-.env}"; }
            env_changed_keys() { [ "$mode" = unchanged ] || echo HOST_IP; }
            env_get_file() { sed -n "s/^$2=//p" "$1"; }
            describe_change() { printf 'INFO\tname changes\n'; }
            generate_caddyfile() { echo "$HOST_IP" >Caddyfile; }
            docker() { :; }
            compose_up_checked() { [ "$mode" != failed ]; }
            # shellcheck disable=SC2034  # read by sourced apply/setup helpers
            DEPLOYMENT_COMPLETED=true P2POOL_ONION=fixture.onion DASHBOARD_ONION_ENABLED=false
            [ "$mode" != retry ] || : >.env.apply-incomplete
            case "$3" in
            apply) (apply --yes) >/dev/null 2>&1 || echo 'apply failed' ;;
            dry) apply --dry-run >/dev/null ;;
            render) render_derived ;;
            setup)
                # Stop just after setup's first render, before any Tor/disk work. The real
                # setup entry path (including validation and hostname hook) still executes.
                is_deployed() { return 1; }
                render_env() {
                    printf '%s' "$HOST_IP" >setup-host
                    exit 0
                }
                (setup) >/dev/null
                ;;
            esac
            printf 'kernel=%s static=%s calls=%s\n' "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        esac
    )
}

assert_eq "label resolves for mDNS without mutating either hostname" "$(hn_run appliance Garden-Box resolve)" 'host=garden-box.local kernel=old-name static=old-name calls=0'
assert_eq "Docker label is only a dashboard address" "$(hn_run docker garden-box reconcile)" 'kernel=old-name static=old-name calls=0'
for pin in example.test 192.168.1.10 auto '' 'bad name' '-bad' "$(printf 'a%.0s' {1..64})"; do
    assert_eq "legacy or invalid non-label does not rename host" "$(hn_run appliance "$pin" reconcile)" 'kernel=old-name static=old-name calls=0'
done
assert_eq "reconcile sets the kernel AND static name and refreshes Avahi (#2350)" "$(hn_run appliance Garden-Box reconcile)" 'kernel=garden-box static=garden-box calls=2'
assert_eq "existing name still retries mDNS announcement" "$(hn_run appliance old-name reconcile)" 'kernel=old-name static=old-name calls=1'
assert_eq "named cert includes mDNS and permitted IP" "$(hn_run appliance garden-box names)" 'DNS:garden-box.local,IP:192.168.1.10,DNS:localhost'
assert_contains "minted certificate follows resolved name" "$(hn_run appliance garden-box cert)" 'DNS:garden-box.local'
HN_LONG=$(printf 'a%.0s' {1..63})
assert_contains "longest valid machine label mints its full SAN" "$(hn_run appliance "$HN_LONG" cert)" "DNS:$HN_LONG.local"
unset HN_LONG
assert_not_contains "name change removes old cert name" "$(hn_run appliance next-box cert)" 'DNS:garden-box.local'
for op in setup render apply; do
    assert_eq "$op reconciles appliance name" "$(hn_run appliance garden-box "$op")" 'kernel=garden-box static=garden-box calls=2'
done
for mode in unchanged retry; do
    assert_eq "$mode apply reconciles identity" "$(hn_run appliance garden-box apply "$mode")" 'kernel=garden-box static=garden-box calls=2'
done
assert_contains "failed apply keeps old hostname" "$(hn_run appliance garden-box apply failed)" 'kernel=old-name static=old-name calls=0'
assert_eq "dry-run does not touch either hostname or Avahi" "$(hn_run appliance garden-box dry)" 'kernel=old-name static=old-name calls=0'
assert_eq "Docker apply with external DNS preserves host" "$(hn_run docker example.test apply)" 'kernel=old-name static=old-name calls=0'
unset HN

echo "== unit: mDNS is published on this machine's NICs, never on a container bridge (#2060) =="
MD="$SANDBOX/mdns"
mkdir -p "$MD"

# Real `ip` output from the guest the issue was measured on: one LAN NIC and the engine's two
# bridges, the second of which owns 172.28.0.1 — one of the two addresses <name>.local wrongly
# resolved to. `ip link ... type bridge` is what tells them apart, so the stub answers both forms.
md_run() { # <operation> [conf-body-mode]
    (
        cd "$MD" || exit 1
        # shellcheck source=/dev/null  # CLI is its own lint root (#2632)
        source "$STACK"
        set -e
        : >calls
        local op="$1" conf_mode="${2:-shipped}"
        is_appliance() { return 0; }
        log() { :; }
        warn() { printf 'warn\n' >>calls; }
        ip() {
            case "$*" in
            *'type bridge'*)
                printf '3: podman1: <BROADCAST,MULTICAST,UP> mtu 1500 state UP\n'
                printf '4: podman2: <BROADCAST,MULTICAST,UP> mtu 1500 state UP\n'
                ;;
            *'-4 -o addr'*)
                printf '2: enp1s0    inet 192.168.1.50/24 brd 192.168.1.255 scope global dynamic enp1s0\\       valid_lft 84559sec\n'
                printf '3: podman1    inet 10.89.0.1/24 brd 10.89.0.255 scope global podman1\\       valid_lft forever\n'
                printf '4: podman2    inet 172.28.0.1/24 brd 172.28.0.255 scope global podman2\\       valid_lft forever\n'
                ;;
            esac
        }
        case "$conf_mode" in
        shipped) printf '[server]\n#allow-interfaces=eth0\nuse-ipv6=no\n' >avahi.conf ;;
        noline) printf '[server]\nuse-ipv6=no\n' >avahi.conf ;;
        missing) rm -f avahi.conf ;;
        esac
        # shellcheck disable=SC2034  # read by the sourced Avahi helper
        PITHEAD_AVAHI_CONF="$PWD/avahi.conf"
        ensure_etc_overlay() { printf 'overlay\n' >>calls; }
        sudo_sed() { sed -i.bak "$1" "$2" && rm -f "$2.bak"; }
        case "$op" in
        list) appliance_mdns_interfaces ;;
        noip)
            ip() { :; }
            printf '[%s]\n' "$(appliance_mdns_interfaces)"
            ;;
        write)
            appliance_reconcile_mdns_interfaces && printf 'changed\n' || printf 'unchanged\n'
            grep '^allow-interfaces=' avahi.conf 2>/dev/null || echo 'no allow-interfaces line'
            ;;
        twice)
            appliance_reconcile_mdns_interfaces >/dev/null 2>&1 || true
            appliance_reconcile_mdns_interfaces && printf 'changed\n' || printf 'unchanged\n'
            ;;
        reconcile)
            # shellcheck disable=SC2034  # read by sourced hostname helpers
            DASHBOARD_HOST=auto PITHEAD_DRY_RUN=0
            hostname() { printf 'pithead'; }
            sudo() { printf '%s\n' "$*" >>calls; }
            reconcile_appliance_hostname
            printf 'calls=%s\n' "$(tr '\n' ' ' <calls)"
            ;;
        esac
    )
}

assert_eq "only the LAN NIC is published, both bridges dropped" "$(md_run list)" 'enp1s0'
assert_eq "no addressed NIC yet means no interface policy at all" "$(md_run noip)" '[]'
assert_eq "the shipped commented line is rewritten in place" "$(md_run write)" 'changed
allow-interfaces=enp1s0'
assert_eq "an unchanged policy does not refresh the daemon" "$(md_run twice)" 'unchanged'
# The read-back control: strip the line the sed matches and the rewrite becomes a no-op. Without
# it the function returned "changed" on a file it had not touched, and the caller restarted Avahi
# onto an unrestricted config believing the opposite.
assert_eq "a config with no allow-interfaces line reports no change" "$(md_run write noline)" 'unchanged
no allow-interfaces line'
assert_eq "no avahi config at all is left alone" "$(md_run write missing)" 'unchanged
no allow-interfaces line'
# The wiring the defect needed: an appliance on the default "auto" name has no label to reconcile
# and was returning before Avahi was ever touched, so it kept announcing itself on the bridges.
assert_eq "an auto-named appliance still refreshes Avahi" "$(md_run reconcile)" \
    'calls=overlay systemctl try-restart avahi-daemon.service '
unset MD
echo "== unit: tor_egress_firewall=false is refused on the appliance and accepted on DIY (#4709) =="
FWB="$SANDBOX/fwb"
mkdir -p "$FWB" && cp "$ROOT/VERSION" "$FWB/VERSION"
printf '{ "monero": {"wallet_address":"%s"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "network":{"tor_egress_firewall":false} }' "$CFG_VECTOR_XMR" >"$FWB/config.json"
fw_parse() {
    (
        cd "$FWB" || exit
        # shellcheck disable=SC1090
        PITHEAD_CONFIG_FILE="$FWB/config.json" source "$STACK"
        set +e
        # shellcheck disable=SC2329
        log() { :; }
        PITHEAD_CONFIG_SET=1 PITHEAD_APPLIANCE="$1" parse_and_validate_config 2>&1
        printf '|rc=%s' "$?"
    )
}
fwout=$(fw_parse 1)
assert_contains "appliance refuses the firewall opt-out" "$fwout" "tor_egress_firewall=false is not allowed on the appliance"
assert_not_contains "and does not fall through to success" "$fwout" "|rc=0"
fwout=$(fw_parse 0)
assert_contains "DIY still accepts the opt-out" "$fwout" "|rc=0"
assert_not_contains "DIY gets no appliance refusal" "$fwout" "not allowed on the appliance"
jq '.network.tor_egress_firewall = true' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
assert_contains "appliance accepts the firewall left on" "$(fw_parse 1)" "|rc=0"
fw_render() {
    (
        cd "$FWB" || exit
        # shellcheck disable=SC1090
        PITHEAD_CONFIG_FILE="$FWB/config.json" source "$STACK"
        set +e
        for f in require_env ensure_onion_password load_preserved_state ensure_directories \
            resolve_dashboard_host reconcile_appliance_hostname provision_node_onions \
            inject_service_configs generate_caddyfile provision_onion_client_auth \
            provision_control_runner provision_firewall_check_units control_prune_results \
            provision_ssh_access provision_console_login render_local_miner_config; do
            eval "$f() { :; }"
        done
        # shellcheck disable=SC2329
        log() { :; }
        # shellcheck disable=SC2329
        render_env() { printf 'TOR_EGRESS_FIREWALL=%s\n' "$TOR_EGRESS_FIREWALL" >"$FWB/rendered.env"; }
        PITHEAD_APPLIANCE="$1" render_derived 2>&1
        printf '|rc=%s|%s' "$?" "$(cat "$FWB/rendered.env" 2>/dev/null)"
    )
}
jq '.network.tor_egress_firewall = false' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
fwout=$(fw_render 1)
assert_contains "boot render on an appliance stored at false does not abort (no slot fallback)" "$fwout" "|rc=0|"
assert_contains "boot render enforces the firewall anyway" "$fwout" "TOR_EGRESS_FIREWALL=true"
assert_contains "boot render names the key loudly" "$fwout" "network.tor_egress_firewall=false is not allowed on the appliance"
fw_doctor() {
    (
        cd "$FWB" || exit
        # shellcheck disable=SC1090
        PITHEAD_CONFIG_FILE="$FWB/config.json" source "$STACK"
        set +e
        # shellcheck disable=SC2329
        dr_warn() { echo "WARN: $1"; }
        # shellcheck disable=SC2329
        dr_info() { :; }
        # shellcheck disable=SC2329
        env_get() { echo true; }
        # shellcheck disable=SC2329
        container_is_running() { return 1; }
        PITHEAD_APPLIANCE="$1" check_appliance_firewall_optout 2>&1
    )
}
assert_contains "doctor warns on an appliance stored at false" "$(fw_doctor 1)" "WARN: config.json sets network.tor_egress_firewall=false"
assert_not_contains "doctor stays quiet on DIY" "$(fw_doctor 0)" "WARN:"
jq '.network.tor_egress_firewall = false' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
fw_carried() {
    (
        cd "$FWB" || exit
        # shellcheck disable=SC1090
        PITHEAD_CONFIG_FILE="$FWB/config.json" source "$STACK"
        set +e
        # shellcheck disable=SC2329
        log() { :; }
        PITHEAD_CONFIG_SET=1 PITHEAD_CONFIG_CARRIED_TOR_EGRESS="$1" PITHEAD_DRY_RUN="$2" PITHEAD_APPLIANCE=1 parse_and_validate_config 2>&1
        printf '|rc=%s|key=%s' "$?" "$(jq -r 'if (.network | type) == "object" and (.network | has("tor_egress_firewall")) then .network.tor_egress_firewall else "absent" end' "$FWB/config.json")"
    )
}
assert_contains "a carried false on an appliance passes a real apply" "$(fw_carried 1 0)" "|rc=0|key=absent"
jq '.network.tor_egress_firewall = false' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
assert_contains "a carried false is warned about, not silently kept" "$(fw_carried 1 0)" "network.tor_egress_firewall=false is not allowed on the appliance"
assert_contains "after the carry the stored config no longer blocks a fresh set" "$(fw_parse 1)" "|rc=0"
jq '.network.tor_egress_firewall = false' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
assert_contains "a dry run with a carried false previews without rewriting the key" "$(fw_carried 1 1)" "|rc=0|key=false"
jq '.network.tor_egress_firewall = false' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
assert_contains "a restore-style carried false passes and drops the key" "$(fw_carried 1 0)" "|rc=0|key=absent"
FWL="$SANDBOX/fwlive"
mkdir -p "$FWL"
printf '{ "network": {"tor_egress_firewall": false} }' >"$FWL/live.json"
printf '{ "network": {"tor_egress_firewall": false}, "dashboard": {"host": "box.lan"} }' >"$FWL/staged.json"
printf '{ "network": {"tor_egress_firewall": true} }' >"$FWL/new.json"
(
    # shellcheck disable=SC1090
    PITHEAD_CONFIG_FILE="$FWL/live.json" source "$STACK"
    set +e
    control_carried_tor_egress "$FWL/staged.json" 2>&1
    printf 'carried_unchanged=%s\n' "$?"
    control_carried_tor_egress "$FWL/new.json" 2>&1
    printf 'carried_new=%s\n' "$?"
) >"$FWL/out" 2>&1
assert_contains "control helper treats an unchanged false as carried" "$(cat "$FWL/out")" "carried_unchanged=0"
assert_contains "control helper does not treat a fresh false as carried" "$(cat "$FWL/out")" "carried_new=1"
echo "== black-box: dashboard saves on an appliance with a stored or fresh firewall opt-out (#4928) =="
fw_c="${C:-}" fw_log="${CTRL_LOG:-}" fw_sb="$SANDBOX"
SANDBOX="$fw_sb/fwctl"
build_control_sandbox
SANDBOX="$fw_sb"
printf '#!/usr/bin/env bash\nexit 0\n' >"$C/bin/hostnamectl"
printf '#!/usr/bin/env bash\nexit 0\n' >"$C/bin/systemctl"
chmod +x "$C/bin/hostnamectl" "$C/bin/systemctl"
seed_control_env
control_config main
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
assert_rc "firewall control sandbox deploys" "$?" "0"
fw_save() {
    jq --arg id "$1" --arg action "$2" "{id:\$id, action:\$action, actor:\"admin\", config: (${3:-.})}" \
        "$C/config.json" >"$C/data/control/requests/$1.json"
    PITHEAD_APPLIANCE=1 run_pending >/dev/null
    jq -r '[.status, (.log // "")] | join(" ")' "$C/data/control/results/$1.json" 2>/dev/null
}
fwout=$(fw_save 49280001-0000-4000-8000-000000000001 preview '.network.tor_egress_firewall = false | .p2pool.pool = "mini"')
assert_contains "a fresh false from the dashboard is refused at preview" "$fwout" "rejected"
assert_contains "and the refusal names the appliance rule" "$fwout" "not allowed on the appliance"
jq '.network.tor_egress_firewall = false | .p2pool.pool = "mini"' "$C/config.json" >"$C/fresh.json"
fwout=$(cd "$C" && PATH="$C/bin:$PATH" PITHEAD_APPLIANCE=1 bash -c 'source "$1"; set +e; control_approval_gate "$2" "" id admin null "$3"' "$C/pithead" "$STACK" "$C/fresh.json" "$C/data/control" 2>&1)
assert_rc "a fresh false is refused by the commit gate" "$?" "1"
assert_contains "the gate refuses at its host-side re-validation" "$fwout" "could not re-validate the staged change"
jq '.network.tor_egress_firewall = false' "$C/config.json" >"$C/c.tmp" && mv "$C/c.tmp" "$C/config.json"
fwout=$(fw_save 49280002-0000-4000-8000-000000000002 preview '.p2pool.pool = "mini"')
assert_contains "a stored false does not block previewing an unrelated save" "$fwout" "previewed"
fwout=$(fw_save 49280002-0000-4000-8000-000000000002 commit)
assert_contains "and the unrelated save applies" "$fwout" "applied"
assert_eq "the save lands and drops the stored false" \
    "$(jq -r '[.p2pool.pool, ((.network // {}) | has("tor_egress_firewall"))] | join(" ")' "$C/config.json")" "mini false"
fwout=$(fw_save 49280003-0000-4000-8000-000000000003 preview '.p2pool.pool = "nano"')
assert_contains "a later save is not blocked" "$fwout" "previewed"
C="$fw_c" CTRL_LOG="$fw_log"
unset FWB FWL fwout fw_parse fw_render fw_doctor fw_carried fw_save fw_c fw_log fw_sb
