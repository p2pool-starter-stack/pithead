# shellcheck shell=bash
: "${STACK_SUITE:?source via tests/stack/run.sh}"
echo "== the LAN guard starts again the nodes it stopped itself, and only those (#4086) =="
cp "$LGD/.env" "$LGD/.env.prerestart"
printf 'MONERO_RPC_BIND=0.0.0.0\nTARI_GRPC_BIND=0.0.0.0\n' >"$LGD/.env"
export LG_NODES="$LGD/nodes" LG_START="$LGD/started"
cat >"$LGD/nodes.sh" <<'NODES'
node_set() { printf '%s %s %s %s\n' "$2" "$3" "$4" "$5" >"$LG_NODES/$1"; }
node() {
    local status code id finished
    read -r status code id finished <"$LG_NODES/$1" || return 1
    case "$2" in status) echo "$status" ;; code) echo "$code" ;; id) echo "$id" ;; finished) echo "$finished" ;; esac
}
docker() {
    local n c want=running name
    case "$1" in
    compose) [ "$2" != down ] || rm -f "$LG_NODES"/* ;;
    ps)
        case " $* " in *" -a "*) want= ;; esac
        case " $* " in *status=exited*) want=exited ;; esac
        for n in monerod tari; do
            case " $* " in *"service="*) case " $* " in *"service=$n "*) ;; *) continue ;; esac ;; esac
            [ -f "$LG_NODES/$n" ] || continue
            [ -z "$want" ] || [ "$(node "$n" status)" = "$want" ] || continue
            echo "$n"
        done
        ;;
    port)
        [ "$(node "$2" status)" = running ] && echo "0.0.0.0:${3%/tcp}"
        ;;
    inspect)
        name=$4
        [ -f "$LG_NODES/$name" ] || return 1
        case "$3" in
        *PortBindings*) echo 0.0.0.0:1 ;;
        *FinishedAt*)
            [ "${LG_NO_IDENTITY:-0}" = 0 ] || return 1
            echo "$(node "$name" id) $(node "$name" finished)"
            ;;
        *'.Id'*) node "$name" id ;;
        *'.Name'*) echo "/$name" ;;
        *Running*) [ "$(node "$name" status)" = running ] && echo true || echo false ;;
        *ExitCode*) node "$name" code ;;
        esac
        ;;
    stop)
        c=0
        [ "$2" != tari ] || c=143
        node_set "$2" exited "$c" "$(node "$2" id)" "$(($(node "$2" finished) + 1))"
        ;;
    start)
        [ "${LG_START_FAILS:-0}" = 0 ] || return 1
        echo "$2" >>"$LG_START"
        node_set "$2" running 0 "$(node "$2" id)" "$(node "$2" finished)"
        ;;
    esac
}
NODES
lgn() { LG_LIVE="${LG_LIVE:-1}" lg ". '$LGD/nodes.sh'; $1"; }
lg_nodes_reset() {
    rm -rf "$LG_NODES"
    mkdir -p "$LG_NODES"
    rm -f "$LGD"/data/lan-guard/stopped-* "$LGD"/data/lan-guard/crashed-*
    echo "running 0 m1 10" >"$LG_NODES/monerod"
    echo "running 0 t1 10" >"$LG_NODES/tari"
    : >"$LG_START"
}
lg_guard_stops() {
    rm -f "$LGD/data/lan-guard/enforced"
    lgn lan_guard_check_now >/dev/null 2>&1 || true
}
lg_tick() {
    lgn lan_guard_mark >/dev/null
    lgn lan_guard_check
}
lg_started() { tr '\n' ' ' <"$LG_START"; }
lg_node_states() { echo "$(cut -d' ' -f1,2 "$LG_NODES/monerod") / $(cut -d' ' -f1,2 "$LG_NODES/tari")"; }

lg_nodes_reset
lg_guard_stops
assert_eq "a lost marker stops both nodes with the exit codes the crash path skips" "$(lg_node_states)" "exited 0 / exited 143"
lg_out="$(lg_tick)"
assert_eq "the first check with the rule current again starts both" "$(lg_node_states)" "running 0 / running 0"
assert_contains "the restart names monerod and why it was down" "$lg_out" "lan-guard:node-restarted — monerod was stopped by the LAN guard"
assert_contains "the restart names tari and why it was down" "$lg_out" "lan-guard:node-restarted — tari was stopped by the LAN guard"

lg_nodes_reset
rm -f "$LGD/data/lan-guard/enforced"
lg_out="$(LG_LIVE=0 lgn lan_guard_check || true)"
assert_contains "the scheduled check's own stop reaches its log" "$lg_out" "lan-guard:rule-or-marker-lost"
assert_eq "nothing starts while the rule is still missing" "$(lg_started)" ""
LG_START_FAILS=1 lg_tick >/dev/null 2>&1
lg_tick >/dev/null 2>&1
assert_eq "a start that failed is tried again on the next check" "$(lg_started)" "monerod tari "

lg_nodes_reset
lg_guard_stops
lgn stack_down >/dev/null 2>&1
lg_tick >/dev/null 2>&1
assert_eq "pithead down after a guard stop stays down" "$(lg_started)$(ls "$LG_NODES")" ""

lg_nodes_reset
echo "exited 0 m1 11" >"$LG_NODES/monerod"
echo "exited 143 t1 11" >"$LG_NODES/tari"
lg_tick >/dev/null 2>&1
assert_eq "a node the owner stopped, with no guard stop behind it, stays down" "$(lg_started)" ""

lg_nodes_reset
lg_guard_stops
echo "exited 0 m1 99" >"$LG_NODES/monerod"
echo "exited 143 t2 11" >"$LG_NODES/tari"
lg_tick >/dev/null 2>&1
assert_eq "a later stop or a recreated container is not the guard's stop" "$(lg_started)" ""

lg_nodes_reset
lg_out=""
for _ in 1 2 3 4 5; do
    echo "exited 139 t1 11" >"$LG_NODES/tari"
    lg_out="$(lg_tick 2>&1)"
done
assert_eq "a crash-looping node is restarted three times, then left down" "$(lg_started)" "tari tari tari "
assert_contains "the give-up names the node and the way back" "$lg_out" "lan-guard:node-crash-loop — tari exited with code 139 after 3 restarts in a row, so it is left down. Fix the cause and run './pithead up'."
echo "exited 139 t2 13" >"$LG_NODES/tari"
lg_tick >/dev/null 2>&1
assert_eq "a recreated container starts a new crash count" "$(lg_started)" "tari tari tari tari "
: >"$LG_START"
for _ in 1 2 3; do
    echo "exited 139 t2 13" >"$LG_NODES/tari"
    lg_tick >/dev/null 2>&1
done
lgn 'validate_config_document() { :; }; compose_up_checked() { :; }; announce_dashboard_url() { :; }; print_first_run_epilogue() { :; }; stack_up' >/dev/null 2>&1
assert_rc "pithead up runs after a crash-loop give-up" "$?" "0"
assert_eq "pithead up clears the crash count" "$(find "$LGD/data/lan-guard" -name 'crashed-*' | wc -l | tr -d ' ')" "0"
: >"$LG_START"
echo "t1 3 0" >"$LGD/data/lan-guard/crashed-tari"
echo "running 0 t1 11" >"$LG_NODES/tari"
lg_tick >/dev/null 2>&1
echo "exited 139 t1 12" >"$LG_NODES/tari"
lg_tick >/dev/null 2>&1
assert_eq "a node that stayed up past the crash window is restarted again" "$(lg_started)" "tari "

lg_nodes_reset
for _ in 1 2 3 4 5; do
    echo "exited 139 t1 11" >"$LG_NODES/tari"
    lg_tick >/dev/null 2>&1
    echo "running 0 t1 11" >"$LG_NODES/tari"
    lg_tick >/dev/null 2>&1
done
assert_eq "a node that dies between checks is left down after three restarts too" "$(lg_started)" "tari tari tari "

lg_nodes_reset
rm -f "$LGD/data/lan-guard/enforced"
lgn lan_guard_stop_published >/dev/null 2>&1
assert_eq "a failed rule install stops both nodes" "$(lg_node_states)" "exited 0 / exited 143"
lg_tick >/dev/null 2>&1
assert_eq "a node stopped while the rule could not be installed is started again" "$(lg_node_states)" "running 0 / running 0"

for lg_stopper in lan_guard_check_now lan_guard_stop_published; do
    lg_nodes_reset
    rm -f "$LGD/data/lan-guard/enforced"
    lg_out="$(LG_NO_IDENTITY=1 lgn "$lg_stopper" 2>&1 || true)"
    for lg_node in monerod tari; do
        assert_contains "$lg_stopper says the $lg_node stop could not be recorded" "$lg_out" "lan-guard:stop-unrecorded — $lg_node was stopped but the stop could not be recorded, so run './pithead up'"
    done
done

rm -rf "$LG_NODES"
rm -f "$LGD"/data/lan-guard/stopped-* "$LGD"/data/lan-guard/crashed-* "$LGD/nodes.sh"
mv "$LGD/.env.prerestart" "$LGD/.env"
unset LG_NODES LG_START
