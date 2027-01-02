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
        rm -f .env.apply-incomplete .busctl-count
        mkdir -p served-tls
        : >served-tls/wizard.crt
        printf 'old-name.local\n' >Caddyfile
        printf 'HOST_IP=old-name.local\n' >.env
        printf 'old-name.local\n' >container-host
        local kind="$1" mode="${4:-changed}" f
        DASHBOARD_HOST="$2" PITHEAD_DRY_RUN=0
        PITHEAD_AVAHI_CONF="$PWD/absent-avahi.conf"
        is_appliance() { [ "$kind" = appliance ]; }
        hostname() {
            case "${1:-}" in
            -I) [ -e dropped ] || printf '192.168.1.10\n' ;;
            '') cat kernel-name ;;
            *)
                printf '%s' "$1" >kernel-name
                printf 'hostname %s\n' "$1" >>calls
                ;;
            esac
        }
        ensure_etc_overlay() { return 0; }
        appliance_mdns_interfaces() { [ -e dropped ] || printf 'enp1s0'; }
        sleep() { [ -z "${HN_LEASE_BACK:-}" ] || rm -f dropped; }
        appliance_mdns_taken() { [ -f "taken-$1" ]; }
        appliance_mdns_settle() { :; }
        busctl() {
            if [ -n "${HN_PUB_AFTER:-}" ]; then
                local n=0
                [ -f .busctl-count ] && n=$(cat .busctl-count)
                n=$((n + 1))
                printf '%s' "$n" >.busctl-count
                if [ "$n" -gt 2 ]; then
                    printf 's "%s"\n' "$HN_PUB_AFTER"
                    return
                fi
            fi
            printf 's "%s"\n' "${HN_PUB:-$(hostname).local}"
        }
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
            networkctl) [ -z "${HN_DROP:-}" ] || : >dropped ;;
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
        apply | dry | dryshow | render | setup)
            for f in require_env ensure_onion_password parse_and_validate_config load_preserved_state \
                ensure_directories mutation_lock_acquire mutation_lock_release provision_node_onions \
                inject_service_configs provision_control_runner provision_onion_client_auth \
                provision_ssh_access provision_console_login render_local_miner_config \
                migrate_compose_project apply_tor_egress_firewall migrate_dashboard_data \
                provision_local_miner announce_dashboard_url check_prerequisites ensure_config_exists \
                preflight_resources check_stratum_exposure prepare_directories provision_firewall_check_units \
                apply_lock_revision apply_publish_tari_secret lan_guard_arm_transition cleanup_env_staging; do
                eval "$f() { :; }"
            done
            onion_missing() { return 1; }
            is_deployed() { return 0; }
            PITHEAD_TLS_DIR="$PWD/served-tls"
            render_env() { printf 'HOST_IP=%s\n' "$HOST_IP" >"${1:-.env}"; }
            env_changed_keys() { [ "$mode" = unchanged ] || echo HOST_IP; }
            env_get_file() { sed -n "s/^$2=//p" "$1"; }
            describe_change() { printf 'INFO\tname changes\n'; }
            generate_caddyfile() { echo "$HOST_IP" >Caddyfile; }
            docker() { :; }
            compose_up_checked() {
                [ "$mode" != failed ] && { [ "$mode" != failed-recreate ] || [[ "$*" != *--no-deps* ]]; } || return 1
                sed -n 's/^HOST_IP=//p' .env >container-host
            }
            # shellcheck disable=SC2034
            DEPLOYMENT_COMPLETED=true P2POOL_ONION=fixture.onion DASHBOARD_ONION_ENABLED=false
            [ "$mode" != retry ] || : >.env.apply-incomplete
            case "$3" in
            apply)
                local rc=0
                set +e
                (set -Eeuo pipefail && apply --yes) >/dev/null 2>&1
                rc=$?
                set -e
                [ "$rc" -eq 0 ] || echo 'apply failed'
                [ -z "${HN_SHOW:-}" ] || {
                    printf 'env=%s caddy=%s container=%s published=%s\n' "$(sed -n 's/^HOST_IP=//p' .env)" "$(cat Caddyfile)" "$(cat container-host)" "$(appliance_published_name)"
                    [ ! -e .env.apply-incomplete ] || echo 'retry pending'
                    exit 0
                }
                ;;
            dry) apply --dry-run >/dev/null ;;
            dryshow)
                describe_change() { printf 'INFO\t%s\n' "$3"; }
                printf 'preview=%s\n' "$(apply --dry-run 2>/dev/null)"
                exit 0
                ;;
            render)
                render_derived
                [ -z "${HN_SHOW:-}" ] || {
                    sed -n 's/^HOST_IP=//p' .env
                    exit 0
                }
                ;;
            setup)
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
    assert_eq "a pin that is not a label leaves the coordinator on the default name" "$(hn_run appliance "$pin" reconcile)" 'kernel=pithead static=pithead calls=2'
done
assert_eq "reconcile sets the kernel AND static name and refreshes Avahi (#2350)" "$(hn_run appliance Garden-Box reconcile)" 'kernel=garden-box static=garden-box calls=2'
assert_eq "a name Avahi already announces is not announced again" "$(hn_run appliance old-name reconcile)" 'kernel=old-name static=old-name calls=0'
assert_eq "a name Avahi renumbered on a conflict is left announced" "$(HN_PUB=old-name-2.local hn_run appliance old-name reconcile)" 'kernel=old-name static=old-name calls=0'
assert_eq "a name whose announcement failed is announced again" "$(HN_PUB=stale.local hn_run appliance old-name reconcile)" 'kernel=old-name static=old-name calls=1'
assert_eq "named cert includes mDNS and permitted IP" "$(hn_run appliance garden-box names)" 'DNS:garden-box.local,IP:192.168.1.10,DNS:localhost'
assert_contains "minted certificate follows resolved name" "$(hn_run appliance garden-box cert)" 'DNS:garden-box.local'
HN_LONG=$(printf 'a%.0s' {1..63})
assert_contains "longest valid machine label mints its full SAN" "$(hn_run appliance "$HN_LONG" cert)" "DNS:$HN_LONG.local"
unset HN_LONG
assert_not_contains "name change removes old cert name" "$(hn_run appliance next-box cert)" 'DNS:garden-box.local'
assert_eq "a coordinator left on auto is rendered under its new name, not the image name" "$(HN_SHOW=1 hn_run appliance "" render)" 'pithead.local'
assert_eq "a labelled coordinator whose name was taken renders under the claimed number" "$(HN_PUB=garden-box-1.local hn_run appliance garden-box resolve)" 'host=garden-box-1.local kernel=old-name static=old-name calls=0'
assert_eq "a published name that is not this label's own is ignored" "$(HN_PUB=other-box-1.local hn_run appliance garden-box resolve)" 'host=garden-box.local kernel=old-name static=old-name calls=0'
for op in setup render apply; do
    assert_eq "$op reconciles appliance name" "$(hn_run appliance garden-box "$op")" 'kernel=garden-box static=garden-box calls=2'
done
for mode in unchanged retry; do
    assert_eq "$mode apply reconciles identity" "$(hn_run appliance garden-box apply "$mode")" 'kernel=garden-box static=garden-box calls=2'
done
rm -f "$HN/machine-name"
assert_eq "apply that removes the label renders the default name the machine then publishes" "$(HN_SHOW=1 hn_run appliance "" apply)" 'env=pithead.local caddy=pithead.local container=pithead.local published=pithead.local'
printf 'old-name old-name\n' >"$HN/machine-name"
: >"$HN/taken-garden-box"
assert_eq "dry-run of a taken label does not touch the hostname" "$(hn_run appliance garden-box dry)" 'kernel=old-name static=old-name calls=0'
assert_eq "dry-run remembers no claim" "$(cat "$HN/machine-name")" 'old-name old-name'
assert_eq "apply of a label taken on the LAN renders the number the machine then publishes" "$(HN_SHOW=1 hn_run appliance garden-box apply)" 'env=garden-box-1.local caddy=garden-box-1.local container=garden-box-1.local published=garden-box-1.local'
assert_eq "the applied claim is remembered" "$(cat "$HN/machine-name")" 'garden-box garden-box-1'
rm -f "$HN/taken-garden-box" "$HN/machine-name"
assert_eq "the render records its addresses after the lease the rename dropped has returned" "$(
    HN_DROP=1 HN_LEASE_BACK=1 PITHEAD_RENDER_ADDRESSES_FILE="$HN/rendered" hn_run appliance garden-box render >/dev/null
    cat "$HN/rendered"
)" '192.168.1.10 '
assert_eq "a lease slower than the wait is missing from the recorded addresses, so the watch renders when it returns" "$(
    HN_DROP=1 PITHEAD_BOOT_IPV4_WAIT=4 PITHEAD_RENDER_ADDRESSES_FILE="$HN/rendered" hn_run appliance garden-box render
    printf '[%s]' "$(cat "$HN/rendered")"
)" 'kernel=garden-box static=garden-box calls=2
[]'
rm -f "$HN/dropped"
assert_eq "apply re-renders when Avahi renumbers the name during the rename" "$(HN_SHOW=1 HN_PUB_AFTER=garden-box-2.local hn_run appliance garden-box apply)" 'env=garden-box-2.local caddy=garden-box-2.local container=garden-box-2.local published=garden-box-2.local'
assert_eq "an apply with nothing to change finishes after Avahi renumbered the machine, and moves every address to the new name" "$(HN_SHOW=1 HN_PUB_AFTER=old-name-2.local hn_run appliance old-name apply unchanged)" 'env=old-name-2.local caddy=old-name-2.local container=old-name-2.local published=old-name-2.local'
assert_eq "apply follows Avahi back to the plain name once it is free again" "$(HN_SHOW=1 HN_PUB=old-name-2.local HN_PUB_AFTER=old-name.local hn_run appliance old-name apply unchanged)" 'env=old-name.local caddy=old-name.local container=old-name.local published=old-name.local'
printf 'garden-box garden-box-1\n' >"$HN/machine-name"
assert_eq "apply follows Avahi when it raises the number of a name that already had one" "$(HN_SHOW=1 HN_PUB_AFTER=garden-box-2.local hn_run appliance garden-box apply)" 'env=garden-box-2.local caddy=garden-box-2.local container=garden-box-2.local published=garden-box-2.local'
printf 'old-name old-name\n' >"$HN/machine-name"
assert_eq "a dashboard that cannot restart under the new name fails the apply and leaves it to be retried" "$(HN_SHOW=1 HN_PUB_AFTER=old-name-2.local hn_run appliance old-name apply failed-recreate | grep -v '^env=')" 'apply failed
retry pending'
rm -f "$HN/machine-name"
assert_eq "apply renders this machine's own name when its last announcement failed" "$(HN_SHOW=1 HN_PUB=stale.local hn_run appliance old-name apply)" 'env=old-name.local caddy=old-name.local container=old-name.local published=stale.local'
assert_eq "apply keeps the number Avahi gave this machine on a conflict" "$(HN_SHOW=1 HN_PUB=old-name-2.local hn_run appliance old-name apply)" 'env=old-name-2.local caddy=old-name-2.local container=old-name-2.local published=old-name-2.local'
printf 'pithead old-name\n' >"$HN/machine-name"
assert_eq "auto apply ignores a stale published name for its remembered label" "$(HN_SHOW=1 HN_PUB=stale.local hn_run appliance "" apply)" 'env=old-name.local caddy=old-name.local container=old-name.local published=stale.local'
assert_eq "auto apply keeps a number Avahi gave its remembered label" "$(HN_SHOW=1 HN_PUB=old-name-2.local hn_run appliance "" apply)" 'env=old-name-2.local caddy=old-name-2.local container=old-name-2.local published=old-name-2.local'
rm -f "$HN/machine-name"
assert_contains "failed apply keeps old hostname" "$(hn_run appliance garden-box apply failed)" 'kernel=old-name static=old-name calls=0'
assert_eq "failed apply remembers no claim" "$([ ! -e "$HN/machine-name" ] && echo absent || echo present)" 'absent'
assert_eq "dry-run does not touch either hostname or Avahi" "$(hn_run appliance garden-box dry)" 'kernel=old-name static=old-name calls=0'
printf 'old-name old-name\n' >"$HN/machine-name"
: >"$HN/taken-garden-box"
assert_eq "preview of a taken label shows the number the machine will take" "$(hn_run appliance garden-box dryshow)" 'preview=  • garden-box-1.local'
rm -f "$HN/taken-garden-box"
assert_eq "preview of a removed label shows the default name the machine will take" "$(hn_run appliance "" dryshow)" 'preview=  • pithead.local'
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
        # shellcheck disable=SC2034
        PITHEAD_AVAHI_CONF="$PWD/avahi.conf"
        ensure_etc_overlay() { printf 'overlay\n' >>calls; }
        appliance_mdns_taken() { return 1; }
        appliance_mdns_settle() { :; }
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
            # shellcheck disable=SC2034
            DASHBOARD_HOST=auto PITHEAD_DRY_RUN=0
            hostname() { printf 'pithead'; }
            hostnamectl() { printf 'old-name'; }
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
assert_eq "an auto-named appliance still refreshes Avahi" "$(md_run reconcile)" \
    'calls=overlay overlay hostnamectl hostname pithead networkctl reconfigure enp1s0 systemctl try-restart avahi-daemon.service '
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
unset FWB fwout fw_parse fw_render fw_doctor
