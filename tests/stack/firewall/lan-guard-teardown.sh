# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# LAN-only sources, the teardown and restart half (#2749): down, the backup stop, uninstall and
# config-reset keep the rule when the nodes' marker cannot be deleted or a node may still run, and
# `pithead restart` checks the live rule under the lock. Runs in firewall/lan-guard.sh's sandbox
# (LGD, lg, the stubs), sourced right after it by test-host-firewall.sh.

echo "== teardown keeps the rule when the marker cannot go, or the nodes may still run (#2749) =="
export LG_IPT_LOG="$LGD/ipt.log"
lg_undeletable() { rm -f "$LGD/data/lan-guard/enforced" && mkdir -p "$LGD/data/lan-guard/enforced/x"; } # rm -f fails, even as root
lg_rule_removed() { grep -c -- '-F PITHEAD-LAN' "$LG_IPT_LOG" 2>/dev/null || true; }
lg_undeletable
: >"$LG_IPT_LOG"
lg_rc=0
lg remove_lan_guard >/dev/null || lg_rc=$?
assert_eq "remove_lan_guard fails when the marker cannot be deleted" "$([ "$lg_rc" != 0 ] && echo failed)" "failed"
assert_eq "...and leaves the rule in place" "$(lg_rule_removed)" "0"
lg_out="$(lg 'mutation_lock_acquire() { :; }; docker() { :; }; stack_down' 2>&1)"
assert_contains "down stops and says why when the marker cannot be deleted" "$lg_out" "down stopped:"
assert_eq "...with the rule still in place" "$(lg_rule_removed)" "0"
lg_out="$(lg 'mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; docker() { [ "$2" = config ] && echo monerod; :; }; stack_down_except_caddy' 2>&1)"
assert_contains "the backup stop goes on (nodes stopped) and keeps the rule with the marker" "$lg_out" "lan-guard:rule-kept"
assert_eq "...rule in place" "$(lg_rule_removed)" "0"
rm -rf "$LGD/data/lan-guard/enforced"
LG_LIVE=1 lg apply_lan_guard >/dev/null
: >"$LG_IPT_LOG"
# The reported interleaving: backup stopped the nodes (stopped, not removed) and the engine's list
# shows none running, then a direct `docker start` runs at once. It gets through the entrypoint gate
# only if the marker still matches at that moment; one it gets through must keep the rule.
rm -f "$LGD/race"
lg_out="$(lg 'mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; docker() { case "$1 $2" in "compose config") echo monerod; echo tari ;; "ps --format") [ -e data/lan-guard/enforced ] && echo admitted >"'"$LGD"'/race"; : ;; esac; }; stack_down_except_caddy' 2>&1)"
assert_eq "a direct start racing the backup's teardown is refused by the gate (marker gone first)" "$(test -e "$LGD/race" && echo admitted)" ""
assert_eq "...so the teardown may drop the rule" "$(lg_rule_removed)" "1"
LG_LIVE=1 lg apply_lan_guard >/dev/null
: >"$LG_IPT_LOG"
# The backup stops the services its profiles list now; a tari started under an older profile set is
# not among them and still runs. The engine's own list decides, not the stop's success.
lg_out="$(LG_LIVE=1 lg 'mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; docker() { case "$1 $2" in "compose config") echo monerod ;; "ps --format") echo tari ;; esac; }; stack_down_except_caddy' 2>&1)"
assert_contains "a backup stop that left tari running keeps the rule" "$lg_out" "lan-guard:rule-kept"
assert_eq "...not flushed" "$(lg_rule_removed)" "0"
assert_eq "...and, over the live rule, keeps the marker" "$(test -e "$LGD/data/lan-guard/enforced" && echo present)" "present"
lg_out="$(lg 'mutation_lock_acquire() { :; }; docker() { case "$1 $2" in "ps --format") echo tari ;; esac; }; stack_down' 2>&1)"
assert_contains "a down that left tari running stops, rule kept" "$lg_out" "down stopped: monerod or tari may still be running"
assert_eq "...not flushed" "$(lg_rule_removed)" "0"
LG_LIVE=1 lg apply_lan_guard >/dev/null
cp "$LGD/.env" "$LGD/.env.keep"
: >"$LG_IPT_LOG"
lg_out="$(LG_LIVE=1 lg 'detect_os() { :; }; provision_control_runner() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") echo monerod ;; esac; }; stack_uninstall -y' 2>&1)"
assert_contains "uninstall stops when compose down fails and a LAN node may still run" "$lg_out" "uninstall stopped:"
assert_eq "...before removing the rule" "$(lg_rule_removed)" "0"
assert_eq "...the marker (over the live rule)" "$(test -e "$LGD/data/lan-guard/enforced" && echo present)" "present"
assert_eq "...or the boot units" "$(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "present"
lg_out="$(lg 'detect_os() { :; }; provision_control_runner() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") return 1 ;; esac; }; stack_uninstall -y' 2>&1)"
assert_contains "an engine that cannot say what runs is not a confirmed stop" "$lg_out" "uninstall stopped:"
# The binds were switched back to loopback since monerod started on 0.0.0.0: the .env no longer
# lists a LAN port, but the container still publishes one.
printf 'TARI_GRPC_BIND=127.0.0.1\nMONERO_RPC_BIND=127.0.0.1\nMONERO_ZMQ_BIND=127.0.0.1\n' >"$LGD/.env"
: >"$LG_IPT_LOG"
lg_out="$(lg 'detect_os() { :; }; provision_control_runner() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") echo monerod ;; esac; }; stack_uninstall -y' 2>&1)"
assert_contains "loopback binds in .env do not let a failed uninstall drop the rule under a running monerod" "$lg_out" "uninstall stopped:"
assert_eq "...not flushed" "$(lg_rule_removed)" "0"
assert_eq "...units kept" "$(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "present"
cp "$LGD/.env.keep" "$LGD/.env"
lg_rc=0
LG_SUDO_FAIL=1 lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "unit cleanup whose sudo steps fail reports it" "$([ "$lg_rc" != 0 ] && echo failed)" "failed"
assert_eq "...units still there" "$(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "present"
lg_out="$(LG_SUDO_FAIL=1 lg 'detect_os() { :; }; provision_control_runner() { :; }; docker() { :; }; stack_uninstall -y' 2>&1)"
assert_contains "uninstall stops on a unit it could not remove" "$lg_out" "could not be removed"
LG_LIVE=1 lg apply_lan_guard >/dev/null
cp "$LGD/.env.keep" "$LGD/.env"
lg_rc=0
LG_WANTS="pithead-lan-guard.service containerd.service" lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "unit cleanup that leaves a want on the guard reports it" "$([ "$lg_rc" != 0 ] && echo failed)" "failed"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_rc=0
LG_SHOW_RC=1 lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "unit cleanup that cannot read the wants reports it, not absence" "$([ "$lg_rc" != 0 ] && echo failed)" "failed"
lg_rc=0
lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "clean cleanup: both units and their wants gone" "$lg_rc $(test -e "$LG_UNIT" || test -e "$LG_HOLD" || echo absent)" "0 absent"
mkdir -p "$LGD/sibling"
LG_LIVE=1 lg apply_lan_guard >/dev/null
assert_contains "apply records this checkout as the boot unit's owner" "$(cat "$LG_UNIT")" "# pithead-owner=$(cd "$LGD" && pwd -P)"
for lg_f in "$LG_UNIT" "$LG_HOLD"; do
    awk -v o="$LGD/sibling" '{ sub(/^# pithead-owner=.*/, "# pithead-owner=" o) } 1' "$lg_f" >"$lg_f.new" && mv "$lg_f.new" "$lg_f"
done
lg_rc=0
lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "a sibling checkout's boot units survive removal" "$lg_rc $(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "0 present"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_rc=0
lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "this checkout's own boot units are still removed" "$lg_rc $(test -e "$LG_UNIT" || test -e "$LG_HOLD" || echo absent)" "0 absent"
lg_own() { awk -v o="$2" '{ sub(/^# pithead-owner=.*/, "# pithead-owner=" o) } 1' "$1" >"$1.new" && mv "$1.new" "$1"; }
lg_uninstall_cmd='set +e; detect_os() { :; }; provision_control_runner() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") echo caddy ;; esac; }; stack_uninstall -y'
cp "$LGD/.env" "$LGD/.env.on"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_own "$LG_UNIT" "$LGD/sibling"
lg_own "$LG_HOLD" "$LGD/sibling"
lg_out="$(LG_WANTS="pithead-lan-guard.service pithead-lan-hold.service" lg "$lg_uninstall_cmd" 2>&1)"
assert_contains "uninstall with a sibling's enabled LAN units still completes" "$lg_out" "Uninstalled."
assert_not_contains "...without 'could not be removed'" "$lg_out" "could not be removed"
assert_contains "...and says it kept them" "$lg_out" "Keeping pithead-lan-guard.service: it belongs to another checkout"
assert_eq "...leaving both units" "$(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "present"
cp "$LGD/.env.on" "$LGD/.env"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_own "$LG_HOLD" "$LGD/sibling"
lg_out="$(LG_WANTS="pithead-lan-hold.service" lg "$lg_uninstall_cmd" 2>&1)"
assert_contains "uninstall with one sibling-owned and one own unit completes" "$lg_out" "Uninstalled."
assert_eq "...removing the own unit and keeping the sibling's" "$(test -e "$LG_UNIT" && echo guard-present)$(test -e "$LG_HOLD" && echo hold-present)" "hold-present"
cp "$LGD/.env.on" "$LGD/.env"
for lg_f in "$LG_UNIT" "$LG_HOLD"; do
    LG_LIVE=1 lg apply_lan_guard >/dev/null
    lg_own "$lg_f" "$LGD/sibling"
    lg_rc=0
    LG_WANTS=$'pithead-lan-guard.service\npithead-lan-hold.service' lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
    assert_eq "keeping a sibling's ${lg_f##*/} does not hide a stale want on the unit removed beside it" \
        "$lg_rc $(cd "$LGD/units" && ls pithead-lan-guard.service pithead-lan-hold.service 2>/dev/null)" "1 ${lg_f##*/}"
    LG_LIVE=1 lg apply_lan_guard >/dev/null
    lg_own "$lg_f" "$LGD/sibling"
    lg_rc=0
    lg "systemctl() { [ \"\$1\" != list-units ] || { shift 4; printf '%s\n' \"\$@\" | grep -xF '${lg_f##*/}' | sed 's/\$/ loaded active exited/' || :; }; }; remove_lan_guard_boot_unit" >/dev/null || lg_rc=$?
    assert_eq "...and its live ${lg_f##*/} record is not a leftover of the removal" \
        "$lg_rc $(cd "$LGD/units" && ls pithead-lan-guard.service pithead-lan-hold.service 2>/dev/null)" "0 ${lg_f##*/}"
done
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_own "$LG_UNIT" "$LGD/sibling"
lg_own "$LG_HOLD" "$LGD/sibling"
LG_LIVE=1 lg 'provision_lan_guard_check_units steal' >/dev/null
lg_f="$LGD/units/pithead-lan-check.service"
awk -v a="=$(cd "$LGD" && pwd -P)" -v b="=$LGD/sibling" '{ sub(a "/pithead", b "/pithead") } 1' "$lg_f" >"$lg_f.new" && mv "$lg_f.new" "$lg_f"
assert_contains "the sibling owns the LAN check unit too" "$(cat "$lg_f")" "ExecStart=$LGD/sibling/pithead lan-guard-check"
lg_up='for lg_fn in validate_config_document warn_missing_data_dirs migrate_compose_project verify_release_images provision_local_miner print_clearnet_banner announce_dashboard_url print_first_run_epilogue provision_egress_check_units; do eval "$lg_fn() { :; }"; done; compose_up_checked() { compose_up "$@"; }; stack_up'
lg_rc=0
lg_out="$(PITHEAD_STEAL_CONTROL_UNITS=1 LG_LIVE=1 lg "$lg_up" 2>&1)" || lg_rc=$?
assert_eq "the advised up succeeds beside a sibling's LAN check unit" "$lg_rc" "0"
assert_eq "...and takes both LAN boot units over" \
    "$(grep -hxF "# pithead-owner=$(cd "$LGD" && pwd -P)" "$LG_UNIT" "$LG_HOLD" | wc -l | tr -d ' ')" "2"
mv "$LG_UNIT" "$LG_UNIT.own" && mv "$LG_HOLD" "$LG_HOLD.own"
lg_rc=0
lg 'control_unit_dir() { echo look >>sibling/looked; [ "$(grep -c look sibling/looked)" != 2 ] || : >"'"$LG_HOLD"'"; printf %s "$PITHEAD_UNIT_DIR"; }; systemctl() { echo pithead-lan-hold.service; }; remove_lan_guard_boot_unit' >/dev/null || lg_rc=$?
rm -f "$LGD/sibling/looked"
assert_eq "a sibling's install that starts while nothing is here to remove is left alone" \
    "$lg_rc $(test -e "$LG_HOLD" && echo present)" "0 present"
rm -f "$LG_HOLD"
lg_rc=0
LG_WANTS="pithead-lan-hold.service" lg remove_lan_guard_boot_unit >/dev/null || lg_rc=$?
assert_eq "a stale want with no unit file left fails the cleanup" "$lg_rc" "1"
mv "$LG_UNIT.own" "$LG_UNIT" && mv "$LG_HOLD.own" "$LG_HOLD"
lg_own "$LG_HOLD" "$LGD/sibling/x/.."
lg_rc=0
lg_out="$(lg 'boot_unit_owner_state() { return 1; }; remove_lan_guard_boot_unit' 2>&1)" || lg_rc=$?
assert_eq "a LAN unit whose owner cannot be checked is kept and the cleanup fails" \
    "$lg_rc $(test -e "$LG_HOLD" && echo present)" "1 present"
LG_LIVE=1 lg apply_lan_guard >/dev/null
printf '#!/usr/bin/env bash\nexit 1\n' >"$LGD/bin/flock"
chmod +x "$LGD/bin/flock"
lg_rc=0
lg_out="$(lg remove_lan_guard_boot_unit 2>&1)" || lg_rc=$?
assert_eq "without the shared lock neither LAN unit is removed and the cleanup fails" \
    "$lg_rc $(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "1 present"
printf '# pithead-owner=%s\n' "$LGD/sibling" >"$LG_HOLD"
lg_out="$(LG_LIVE=1 lg 'provision_lan_guard_boot_unit 18142' 2>&1)"
assert_eq "...and an install without it writes nothing" "$(cat "$LG_HOLD")" "# pithead-owner=$LGD/sibling"
rm -f "$LGD/bin/flock"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_own "$LG_UNIT" "$LGD/sibling"
lg_own "$LG_HOLD" "$LGD/sibling"
cp "$LGD/.env" "$LGD/.env.on"
printf 'TARI_GRPC_BIND=127.0.0.1\n' >"$LGD/.env"
lg_out="$(LG_RUNNING=0 LG_WANTS="pithead-lan-guard.service pithead-lan-hold.service" lg apply_lan_guard 2>&1)"
mv "$LGD/.env.on" "$LGD/.env"
assert_eq "switching every LAN source off leaves a sibling's units in place" "$(test -e "$LG_UNIT" && test -e "$LG_HOLD" && echo present)" "present"
assert_not_contains "...without a boot-unit-left warning" "$lg_out" "boot-unit-left"
rmdir "$LGD/sibling"
LG_LIVE=1 lg apply_lan_guard >/dev/null
cp "$LGD/.env.keep" "$LGD/.env"
lg_out="$(lg 'set +e; detect_os() { :; }; provision_control_runner() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") echo caddy ;; esac; }; stack_uninstall -y' 2>&1)"
assert_contains "a failed down with both nodes confirmed stopped goes on" "$lg_out" "Uninstalled."
assert_eq "...removing the boot units" "$(test -e "$LG_UNIT" && echo present)" ""
mv "$LGD/.env.keep" "$LGD/.env"
LG_LIVE=1 lg apply_lan_guard >/dev/null
: >"$LG_IPT_LOG"
lg_out="$(lg 'touch config.json; mutation_lock_acquire() { :; }; docker() { case "$1 $2" in "compose down") return 1 ;; "ps --format") echo tari ;; esac; }; config_reset -y' 2>&1)"
assert_contains "config-reset stops the same way" "$lg_out" "config-reset stopped:"
assert_eq "...before removing the rule or the config" "$(lg_rule_removed) $(test -e "$LGD/.env" && echo env-kept)" "0 env-kept"
unset LG_IPT_LOG

echo "== reset and uninstall remove the Tor-only egress rules only after a stop that worked =="
cp "$LGD/.env" "$LGD/.env.egress"
lg_egress() {
    cp "$LGD/.env.egress" "$LGD/.env"
    : >"$LGD/egress-ev"
    lg "set +e; touch config.json; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; detect_os() { :; }; provision_control_runner() { :; }; remove_tor_egress_firewall() { echo ev:egress-off >>egress-ev; }; docker() { case \"\$1 \$2\" in 'compose down') echo ev:down >>egress-ev; echo compose-error-rc$1 >&2; return $1 ;; 'compose rm') echo ev:rm >>egress-ev ;; 'ps --format') echo caddy ;; 'ps --all') [ -z \"\${LG_CENSUS_FAIL:-}\" ] || return 1; [[ \"\$*\" != *\"\${LG_CENSUS_LABEL:-project=pithead}\"* ]] || echo \"\${LG_CENSUS:-}\" ;; esac; }; $2"
}
lg_ev() { tr '\n' ' ' <"$LGD/egress-ev"; }
lg_out="$(lg_egress 1 'config_reset -y')"
assert_eq "config-reset whose stop fails, with no stack container active, removes the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:egress-off "
assert_contains "...and still warns that the shutdown failed" "$lg_out" "Stack shutdown failed"
assert_contains "...and still clears the config" "$lg_out" "Configuration cleared"
assert_eq "...(.env gone)" "$(test -e "$LGD/.env" || echo absent)" "absent"
lg_out="$(lg_egress 0 'config_reset -y')"
assert_eq "config-reset removes switched-off containers, then the rules, after the stop" "$(lg_ev "$lg_out")" "ev:down ev:rm ev:egress-off "
lg_out="$(lg_egress 1 'stack_uninstall -y')"
assert_eq "uninstall whose stop fails, with no stack container active, removes the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:egress-off "
assert_contains "...and still warns that the stop failed" "$lg_out" "compose down failed"
assert_contains "...and still finishes its cleanup" "$lg_out" "Uninstalled."
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_out="$(lg_egress 0 'stack_uninstall -y')"
assert_eq "uninstall removes switched-off containers, then the rules, after the stop" "$(lg_ev "$lg_out")" "ev:down ev:rm ev:egress-off "
mv "$LGD/.env.egress" "$LGD/.env"
touch "$LGD/config.json"
LG_LIVE=1 lg apply_lan_guard >/dev/null

echo "== a teardown that cannot finish puts the marker back only over a live rule (#2749) =="
# The boot guard failed (no live rule), a marker from earlier in this boot is still there, and the
# engine cannot be read: the teardown keeps what rule there is, and a direct start stays refused.
lg_gate_now() { # -> started | rc=78: a monerod start with a LAN bind, against the sandbox marker
    (PITHEAD_TEST_SOURCE=1 LAN_GUARD_MARKER="$LGD/data/lan-guard/enforced" BOOT_ID_FILE="$LGD/boot_id" bash -c \
        'source "$1"; lan_guard_gate 0.0.0.0; echo started' _ "$ROOT/build/monero/entrypoint.sh" 2>&1 || echo "rc=$?") | tail -n 1
}
lg lan_guard_mark >/dev/null
lg_rc=0
LG_LIVE=0 lg 'docker() { return 1; }; remove_lan_guard' >/dev/null || lg_rc=$?
assert_eq "failed guard, stale marker, unreadable engine: teardown refuses" "$lg_rc" "2"
assert_eq "...and leaves no marker behind" "$(test -e "$LGD/data/lan-guard/enforced" && echo present)" ""
assert_eq "...so a direct node start is refused" "$(lg_gate_now)" "rc=78"
lg lan_guard_mark >/dev/null
LG_LIVE=0 lg 'docker() { case "$1 $2" in "ps --format") echo monerod ;; esac; }; remove_lan_guard' >/dev/null || true
assert_eq "failed guard and a node running: no marker either" "$(lg_gate_now)" "rc=78"
lg lan_guard_mark >/dev/null
LG_LIVE=1 lg 'docker() { case "$1 $2" in "ps --format") echo monerod ;; esac; }; remove_lan_guard' >/dev/null || true
assert_eq "live rule and a node running: the marker comes back, the node may restart" "$(lg_gate_now)" "started"
LG_LIVE=1 lg apply_lan_guard >/dev/null

echo "== a restart, which bypasses compose_up, needs the live rule first (#2749) =="
lg_rc=0
LG_LIVE=0 lg lan_guard_ready >/dev/null || lg_rc=$?
assert_eq "a published port without its live rule is not ready" "$([ "$lg_rc" != 0 ] && echo refused)" "refused"
lg_rc=0
LG_LIVE=1 lg lan_guard_ready >/dev/null || lg_rc=$?
assert_eq "...with it, ready" "$lg_rc" "0"
# The reported interleaving: a `down` or backup holds the lock and removes the rule while restart
# waits for it. The check has to see the state after the lock, not before.
lg_out="$(LG_LIVE=1 lg 'mutation_lock_acquire() { export LG_LIVE=0; }; docker() { echo "ran: docker $*"; }; stack_restart monerod')"
assert_contains "restart refuses when the rule went away while it waited for the lock" "$lg_out" "not in place"
assert_not_contains "...and restarts nothing" "$lg_out" "ran: docker compose restart"
lg_out="$(LG_LIVE=1 lg 'mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; docker() { echo "ran: docker $*"; }; stack_restart monerod')"
assert_contains "with the rule still live after the lock, it restarts" "$lg_out" "ran: docker compose restart monerod"

echo "== the Tor egress rules stay until the stop succeeded =="
lg_egress='mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; remove_tor_egress_firewall() { echo egress-rules-removed; };'
lg_out="$(lg "$lg_egress"' docker() { case "$1 $2" in "compose down") return 1 ;; esac; }; stack_down' 2>&1)"
assert_contains "a failed down exits with its error" "$lg_out" "Stack failed to stop"
assert_not_contains "...and leaves the egress rules in place" "$lg_out" "egress-rules-removed"
lg_out="$(lg "$lg_egress"' docker() { case "$1 $2" in "compose config") echo monerod ;; "compose stop") return 1 ;; esac; }; stack_down_except_caddy' 2>&1)"
assert_contains "a failed backup stop exits with its error" "$lg_out" "Stack failed to stop"
assert_not_contains "...and leaves the egress rules in place" "$lg_out" "egress-rules-removed"
lg_out="$(lg "$lg_egress"' docker() { case "$1 $2" in "compose down") echo compose-stopped ;; esac; }; stack_down' 2>&1)"
assert_eq "a down that stopped removes the egress rules afterwards" "$(grep -oE 'compose-stopped|egress-rules-removed' <<<"$lg_out" | tr '\n' ' ')" "compose-stopped egress-rules-removed "
lg_out="$(lg "$lg_egress"' docker() { case "$1 $2" in "compose config") echo monerod ;; "compose stop") echo compose-stopped ;; esac; }; stack_down_except_caddy' 2>&1)"
assert_eq "a backup stop that stopped removes them afterwards" "$(grep -oE 'compose-stopped|egress-rules-removed' <<<"$lg_out" | tr '\n' ' ')" "compose-stopped egress-rules-removed "
lg_census() {
    lg "$lg_egress"' docker() { case "$1 $2" in "compose config") echo monerod; echo caddy ;; "compose down"|"compose stop") echo compose-stopped ;; "ps --all") [ -z "${LG_FAIL:-}" ] || return 1; [[ "$*" == *project=pithead* ]] || return 0; if [[ "$*" == *service=caddy* ]]; then [ -z "${LG_FAIL_CADDY:-}" ] || return 1; printf "%b" "${LG_CADDY:-}"; else printf "%b" "${LG_ROWS:-}"; fi ;; esac; }; '"$1"
}
lg_seen() { grep -oE 'compose-stopped|egress-rules-removed|Tor-only egress rules stay|Stack stopped' <<<"$1" | tr '\n' ','; }
lg_out="$(LG_ROWS='exited c0\nrunning c1' lg_census stack_down)"
assert_eq "a down whose stop worked but a container still runs keeps the egress rules" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
assert_contains "...and tells the operator how to look and what to do" "$lg_out" "'docker ps', stop it, then run"
lg_out="$(LG_ROWS='restarting c1' lg_census stack_down)"
assert_eq "a restarting container keeps the rules after down" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
lg_out="$(LG_ROWS='paused c1' lg_census stack_down)"
assert_eq "a paused container keeps the rules after down" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
lg_out="$(LG_FAIL=1 lg_census stack_down)"
assert_eq "a down whose container census fails keeps the rules" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
lg_out="$(LG_ROWS='exited c1' lg_census stack_down)"
assert_eq "a down with only stopped containers left removes the rules without a warning" "$(lg_seen "$lg_out")" "compose-stopped,egress-rules-removed,Stack stopped,"
mv "$LGD/.env" "$LGD/.env.census"
lg_out="$(lg_census stack_down)"
assert_eq "a down without .env and an empty census removes the rules" "$(lg_seen "$lg_out")" "egress-rules-removed,Stack stopped,"
mv "$LGD/.env.census" "$LGD/.env"
lg_out="$(LG_ROWS='running c1' LG_CADDY='c1\n' lg_census stack_down_except_caddy)"
assert_eq "a backup stop with only caddy running removes the rules" "$(lg_seen "$lg_out")" "compose-stopped,egress-rules-removed,Stack stopped,"
lg_rc=0
lg_out="$(LG_ROWS='running c1\nrunning c2' LG_CADDY='c1\n' lg_census stack_down_except_caddy)" || lg_rc=$?
assert_eq "caddy plus another running container keeps the rules and the backup goes on" "$(lg_seen "$lg_out") rc=$lg_rc" "compose-stopped,Tor-only egress rules stay,Stack stopped, rc=0"
assert_contains "...and the warning says the backup goes on" "$lg_out" "the backup goes on"
lg_out="$(LG_ROWS='running c1\npaused c2' LG_CADDY='c1\n' lg_census stack_down_except_caddy)"
assert_contains "caddy plus a paused container keeps the rules" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_ROWS='running c1\nrestarting c2' LG_CADDY='c1\n' lg_census stack_down_except_caddy)"
assert_contains "caddy plus a restarting container keeps the rules" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_ROWS='running c1\nrunning c2' LG_CADDY='' lg_census stack_down_except_caddy)"
assert_contains "running containers with no caddy among them keep the rules" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_FAIL=1 lg_census stack_down_except_caddy)"
assert_eq "a backup stop whose container census fails keeps the rules" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
lg_out="$(LG_ROWS='running c1' LG_CADDY='c1\n' LG_FAIL_CADDY=1 lg_census stack_down_except_caddy)"
assert_eq "a backup stop that cannot list caddy's container keeps the rules" "$(lg_seen "$lg_out")" "compose-stopped,Tor-only egress rules stay,Stack stopped,"
LG_LIVE=1 lg apply_lan_guard >/dev/null

echo "== reset and uninstall remove the Tor-only egress rules only when the engine shows no stack container active =="
cp "$LGD/.env" "$LGD/.env.egress"
lg_out="$(LG_CENSUS="running c1" lg_egress 0 'config_reset -y')"
assert_eq "config-reset whose stop worked but a stack container still runs keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:rm "
assert_contains "...and warns about them" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_CENSUS="exited c1" lg_egress 0 'config_reset -y')"
assert_eq "config-reset with only stopped containers left removes the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:rm ev:egress-off "
assert_not_contains "...without the rules warning" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_CENSUS_FAIL=1 lg_egress 0 'config_reset -y')"
assert_eq "config-reset whose container census fails keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:rm "
assert_contains "...and warns about them" "$lg_out" "Tor-only egress rules stay"
lg_out="$(LG_CENSUS="paused c1" lg_egress 0 'config_reset -y')"
assert_eq "a paused stack container counts as active" "$(lg_ev "$lg_out")" "ev:down ev:rm "
lg_out="$(LG_CENSUS="restarting c1" lg_egress 0 'config_reset -y')"
assert_eq "a restarting stack container counts as active" "$(lg_ev "$lg_out")" "ev:down ev:rm "
lg_out="$(LG_CENSUS="running c1" LG_CENSUS_LABEL="project=lan-guard --filter label=com.docker.compose.project.working_dir=$LGD" lg_egress 0 'config_reset -y')"
assert_eq "a running container of this folder's legacy project counts as active" "$(lg_ev "$lg_out")" "ev:down ev:rm "
lg_out="$(LG_CENSUS="running c1" lg_egress 1 'config_reset -y')"
assert_eq "config-reset whose stop fails with a stack container running keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down "
assert_contains "...warns that the shutdown failed" "$lg_out" "Stack shutdown failed"
assert_contains "...and about the rules" "$lg_out" "Tor-only egress rules stay"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_out="$(LG_CENSUS="running c1" lg_egress 0 'stack_uninstall -y')"
assert_eq "uninstall whose stop worked but a stack container still runs keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:rm "
assert_contains "...warns that nothing re-applies them after a reboot" "$lg_out" "nothing re-applies them after a reboot"
assert_contains "...and still finishes its cleanup" "$lg_out" "Uninstalled."
assert_not_contains "...without Compose's output from a stop that worked" "$lg_out" "compose-error-rc0"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_out="$(LG_CENSUS_FAIL=1 lg_egress 0 'stack_uninstall -y')"
assert_eq "uninstall whose container census fails keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down ev:rm "
assert_contains "...and warns about them" "$lg_out" "Tor-only egress rules stay"
LG_LIVE=1 lg apply_lan_guard >/dev/null
lg_out="$(LG_CENSUS="running c1" lg_egress 1 'stack_uninstall -y')"
assert_eq "uninstall whose stop fails with a stack container running keeps the egress rules" "$(lg_ev "$lg_out")" "ev:down "
assert_contains "...shows Compose's own error" "$lg_out" "compose-error-rc1"
assert_contains "...and warns about the rules" "$lg_out" "Tor-only egress rules stay"
assert_contains "...and still finishes its cleanup" "$lg_out" "Uninstalled."
mv "$LGD/.env.egress" "$LGD/.env"
touch "$LGD/config.json"
LG_LIVE=1 lg apply_lan_guard >/dev/null
