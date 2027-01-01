# shellcheck shell=bash

scenario_matrix() {
    cat <<'EOF'
local-pruned-main-secure-tari	monero.mode=local monero.prune=true monero.rpc_lan_access=false p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-full-main-secure-tari	monero.mode=local monero.prune=false p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-mini-secure-tari	monero.mode=local monero.prune=true p2pool.pool=mini xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-nano-insecure	monero.mode=local monero.prune=true p2pool.pool=nano xvb.enabled=true dashboard.secure=false dashboard.tari_required=true
local-pruned-main-rpclan	monero.mode=local monero.prune=true monero.rpc_lan_access=true monero.zmq_lan_access=true tari.grpc_lan_access=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-main-xvb-off	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=false dashboard.secure=true dashboard.tari_required=true
local-pruned-main-tari-optional	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=false
local-pruned-main-clearnet-sync	monero.mode=local monero.prune=true monero.clearnet_initial_sync=true tari.clearnet_initial_sync=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-main-p2pool-clearnet	monero.mode=local monero.prune=true p2pool.pool=main p2pool.clearnet=true xvb.enabled=true xvb.tor=true dashboard.secure=true dashboard.tari_required=true
remote-main-secure-tari	monero.mode=remote monero.view_key= p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-main-subnet	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true network.subnet=10.84.0.0/24
remote-tari-main-secure	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true tari.mode=remote
tari-off-main-secure	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true tari.mode=off
local-pruned-main-stratum-tls	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true p2pool.stratum_tls=true p2pool.stratum_password=auto
local-pruned-main-firewall-off	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true network.tor_egress_firewall=false
local-pruned-main-payout-pairs	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true
local-pruned-main-payout-confirm	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=true dashboard.tari_required=true payout_confirm=env
local-pruned-main-insecure	monero.mode=local monero.prune=true p2pool.pool=main xvb.enabled=true dashboard.secure=false dashboard.tari_required=true
EOF
}

# The axis -> values map the matrix must cover. selftest.sh asserts every value below appears
# in at least one scenario's overrides (or is justified as prerequisite-gated).
axis_coverage() {
    cat <<'EOF'
monero.mode=local
monero.mode=remote
monero.prune=true
monero.prune=false
monero.rpc_lan_access=true
monero.rpc_lan_access=false
p2pool.pool=main
p2pool.pool=mini
p2pool.pool=nano
xvb.enabled=true
xvb.enabled=false
dashboard.secure=true
dashboard.secure=false
dashboard.tari_required=true
dashboard.tari_required=false
monero.clearnet_initial_sync=true
tari.clearnet_initial_sync=true
network.subnet=10.84.0.0/24
tari.mode=remote
p2pool.stratum_tls=true
network.tor_egress_firewall=false
payout_confirm=env
EOF
}

# Print the override string for a named scenario (empty if not found).
scenario_overrides() {
    local want="$1" name rest
    while IFS=$'\t' read -r name rest; do
        [ "$name" = "$want" ] && {
            printf '%s' "$rest"
            return 0
        }
    done < <(scenario_matrix)
    return 1
}

# Print just the scenario names, one per line.
scenario_names() {
    local name rest
    while IFS=$'\t' read -r name rest; do
        [ -n "$name" ] && printf '%s\n' "$name"
    done < <(scenario_matrix)
}

# Pure membership test on a comma-separated Compose profiles list (#1301) — the runtime
# counterpart of this file's monero.mode/tari.mode axes: render_env (pithead's env writer) turns
# the local/remote choice above into COMPOSE_PROFILES by APPENDING tokens (local_node, then
# local_tari/payout_confirm/tari_payout_confirm as those features turn on), so a standard local
# box's COMPOSE_PROFILES reads "local_node,local_tari,payout_confirm", never the bare token
# alone. A strict string-equality comparison against one literal token therefore only ever
# matches when that token is the ONLY active profile — not a configuration run.sh's six
# local-mode gates were ever meant to require, so they silently read every standard local box as
# remote mode. Mirrors pithead's own membership idiom (remove_deactivated_profile_containers in
# the `pithead` CLI). Sourced (via this file) by run.sh; selftest-compose-profiles.sh proves the
# mutation this guards against: reverting to a literal `[ "$1" = "$2" ]` comparison must go red.
has_compose_profile() { # <profiles-csv> <token>
    case ",$1," in
    *",$2,"*) return 0 ;;
    *) return 1 ;;
    esac
}
