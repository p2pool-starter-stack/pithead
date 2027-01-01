# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${LGD:?}"

echo "== LAN guard: a node on PITHEAD_KEEP_RUNNING is refused, never stopped (#5005) =="
LG_KEPT="$LGD/kept-stops"
export LG_KEPT
lg_kept_docker='docker() { case "$1" in ps) [[ " $* " == *"service=tari"* ]] && ! grep -q . "$LG_KEPT" && echo tari; return 0 ;; port) echo 0.0.0.0:18142 ;; stop) echo "$2" >>"$LG_KEPT" ;; esac; };'
lg_kept_site() {
    printf 'TARI_GRPC_BIND=%s\n' "$2" >"$LGD/.env"
    : >"$LG_KEPT"
    lg_out="$(PITHEAD_KEEP_RUNNING=tari LG_LIVE=0 lg "$lg_kept_docker $3")"
    assert_rc "$1 refuses for a kept node" "$?" 1
    assert_contains "$1 names the kept node" "$lg_out" "Cannot keep tari running"
    assert_eq "$1 does not stop the kept node" "$(cat "$LG_KEPT")" ""
    PITHEAD_KEEP_RUNNING='' LG_LIVE=0 lg "$lg_kept_docker $3" >/dev/null 2>&1
    assert_eq "$1 still stops the node without the list" "$(cat "$LG_KEPT")" "tari"
}
lg_kept_site "the staged or failed install" 0.0.0.0 'LAN_GUARD_STOPPED_SERVICES=(); lan_guard_stop_published'
lg_kept_site "a bind withdrawn to loopback" 127.0.0.1 'lan_guard_stop_rebound_nodes'
lg_kept_site "the periodic check" 0.0.0.0 'apply_lan_guard() { :; }; lan_guard_check_now'
unset LG_KEPT
