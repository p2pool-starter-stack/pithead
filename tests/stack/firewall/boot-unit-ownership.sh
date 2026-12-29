# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== removal: a sibling checkout's boot unit survives, this checkout's is removed (#4883) =="
mkdir -p "$EB/sibling"
printf '# pithead-owner=%s\n' "$EB/sibling" >"$EB_UNIT"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "a sibling checkout's unit is left alone" "$([ -e "$EB_UNIT" ] && echo present)" "present"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "apply writes this checkout as the unit's owner" "$(grep '^# pithead-owner=' "$EB_UNIT")" "# pithead-owner=$(cd "$EB" && pwd -P)"
rm -f "$EB/systemctl.log"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "this checkout's own unit is removed" "$([ -e "$EB_UNIT" ] && echo present)" ""
assert_contains "and disabled" "$(cat "$EB/systemctl.log")" "disable pithead-egress.service"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
awk -v o="$EB/sibling" '{ sub(/^# pithead-owner=.*/, "# pithead-owner=" o) } 1' "$EB_UNIT" >"$EB_UNIT.new" && mv "$EB_UNIT.new" "$EB_UNIT"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
eb_out=$(eb_run apply_tor_egress_firewall 2>&1)
assert_eq "opting out leaves a sibling checkout's unit in place" "$([ -e "$EB_UNIT" ] && echo present)" "present"
assert_contains "...and says it kept it" "$eb_out" "Keeping pithead-egress.service: it belongs to another checkout"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
un_out=$(
    cd "$EB" || exit
    export PITHEAD_ENGINE=docker PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$EB/units" PATH="$EB/bin:$PATH"
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    detect_os() { :; }
    docker() { :; }
    provision_control_runner() { :; }
    stack_uninstall -y 2>&1
)
assert_contains "uninstall completes beside a sibling's unit" "$un_out" "Uninstalled."
assert_eq "uninstall leaves a sibling checkout's unit in place" "$([ -e "$EB_UNIT" ] && echo present)" "present"
rmdir "$EB/sibling"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "a unit whose owning checkout is gone is removed" "$([ -e "$EB_UNIT" ] && echo present)" ""

EB_ODD="$EB/live stack user@corp+x"
mkdir -p "$EB_ODD"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB_ODD/.env"
assert_rc "the oddly named checkout's enabled fixture is written" "$?" "0"
PITHEAD_ENGINE=docker PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$EB/units" PATH="$EB/bin:$PATH" \
    run_sourced "$EB_ODD" eb_system_bin "$EB/bin" apply_tor_egress_firewall >/dev/null 2>&1
assert_contains "a checkout path with a space, @ and + is recorded as owner" "$(cat "$EB_UNIT")" "# pithead-owner=$(cd "$EB_ODD" && pwd -P)"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "and a sibling's opt-out leaves its unit in place" "$([ -e "$EB_UNIT" ] && echo present)" "present"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
rm -rf "$EB_ODD" "$EB_UNIT"
EB_CR="$EB/cr"$'\r'"ExecStart=/bin/false"
mkdir -p "$EB_CR"
assert_not_contains "a carriage return in the path, which systemd reads as a line break, is never written" \
    "$(run_sourced "$EB_CR" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)" "ExecStart=/bin/false"
rm -rf "$EB_CR"
mkdir -p "$EB/priv/live"
printf '# pithead-owner=%s\n' "$EB/priv/live" >"$EB_UNIT"
chmod 000 "$EB/priv"
printf '#!/usr/bin/env bash\ncase "$*" in *"test -d"*) chmod 700 "%s" ;; esac\nexec "$@"\n' "$EB/priv" >"$EB/bin/sudo"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "a sibling checkout only root can reach keeps its unit" "$([ -e "$EB_UNIT" ] && echo present)" "present"
printf '#!/usr/bin/env bash\nexec "$@"\n' >"$EB/bin/sudo"
chmod 700 "$EB/priv"
rm -rf "$EB/priv" "$EB_UNIT"

echo "== removal: an owner that cannot be read keeps the unit; only a readable unmarked unit goes (#4883) =="
mkdir -p "$EB/sibling"
eb_unreadable() {
    printf '# pithead-owner=%s\n' "$EB/sibling" >"$EB_UNIT"
    printf '#!/usr/bin/env bash\n%s\nexec "$@"\n' "$1" >"$EB/bin/sudo"
    printf '#!/usr/bin/env bash\n[ "${EB_ROOT:-0}" = 0 ] && [ "$1" = "%s" ] && exit 1\nexec %s "$@"\n' "$EB_UNIT" "$(type -P cat)" >"$EB/bin/cat"
    chmod +x "$EB/bin/cat"
}
eb_unreadable 'export EB_ROOT=1'
eb_out=$(eb_run remove_tor_egress_boot_unit 2>&1)
assert_eq "a sibling's unit only root can read is kept" "$([ -e "$EB_UNIT" ] && echo present)" "present"
assert_contains "...because its owner was read as root" "$eb_out" "it belongs to another checkout ($(cd "$EB/sibling" && pwd -P))"
eb_unreadable '[ "$1" = cat ] && exit 1'
eb_rc=0
eb_out=$(eb_run remove_tor_egress_boot_unit 2>&1) || eb_rc=$?
assert_eq "a unit nobody can read is kept and the removal fails" "$eb_rc $([ -e "$EB_UNIT" ] && echo present)" "1 present"
assert_contains "...and the reason is named" "$eb_out" "boot-unit:owner-unknown"
un_out=$(
    cd "$EB" || exit
    export PITHEAD_ENGINE=docker PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$EB/units" PATH="$EB/bin:$PATH"
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    detect_os() { :; }
    docker() { echo "docker $*"; }
    stack_uninstall -y 2>&1
)
assert_contains "uninstall stops on a unit whose owner it cannot read" "$un_out" "Uninstall stopped before removing .env"
assert_eq "...leaving the unit" "$([ -e "$EB_UNIT" ] && echo present)" "present"
assert_eq "...and keeps .env for the retry" "$([ -e "$EB/.env" ] && echo present)" "present"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
eb_rc=0
eb_run apply_tor_egress_firewall >/dev/null 2>&1 || eb_rc=$?
assert_eq "an opt-out that cannot read the unit's owner fails and keeps the unit" "$eb_rc $([ -e "$EB_UNIT" ] && echo present)" "1 present"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
rm -f "$EB/bin/cat"
printf '# pithead-owner=%s\n' "$EB/priv/live" >"$EB_UNIT"
printf '#!/usr/bin/env bash\ncase "$*" in *"test -d"*) exit 1 ;; esac\nexec "$@"\n' >"$EB/bin/sudo"
eb_rc=0
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1 || eb_rc=$?
assert_eq "an owner directory sudo could not look at is not taken for a deleted one" "$eb_rc $([ -e "$EB_UNIT" ] && echo present)" "1 present"
printf '#!/usr/bin/env bash\ncase "$*" in *"test -d"*) printf "%%s\\n" "#!/bin/sh" "echo \\"stat: cannot statx: Permission denied\\" >&2; exit 1" >"%s/stat"; chmod +x "%s/stat" ;; esac\nexec "$@"\n' "$EB/bin" "$EB/bin" >"$EB/bin/sudo"
eb_rc=0
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1 || eb_rc=$?
assert_eq "an owner directory even root is refused is not taken for a deleted one" "$eb_rc $([ -e "$EB_UNIT" ] && echo present)" "1 present"
rm -f "$EB/bin/stat"
printf '#!/usr/bin/env bash\n[ "$1" = rm ] && exit 1\nexec "$@"\n' >"$EB/bin/sudo"
printf '[Unit]\n' >"$EB_UNIT"
eb_rc=0
eb_out=$(eb_run remove_tor_egress_boot_unit 2>&1) || eb_rc=$?
assert_eq "a deletion that fails is reported, not swallowed" "$eb_rc $(grep -c 'egress-boot:removal-incomplete' <<<"$eb_out")" "1 1"
printf '#!/usr/bin/env bash\nexec "$@"\n' >"$EB/bin/sudo"
printf '[Unit]\nDescription=installed by an earlier release\n' >"$EB_UNIT"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "a readable unit with no owner line is removed" "$([ -e "$EB_UNIT" ] && echo present)" ""

echo "== removal and a sibling's install are serialized across checkouts (#4883) =="
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' | tee "$EB/.env" >"$EB/sibling/.env"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
mv "$EB/bin/systemctl" "$EB/bin/systemctl.plain"
cat >"$EB/bin/flock" <<EOF
#!/usr/bin/env bash
[ -z "\${EB_SIBLING:-}" ] || touch "$EB/race.waiting"
exec $(type -P flock) "\$@"
EOF
cat >"$EB/bin/systemctl" <<EOF
#!/usr/bin/env bash
if [ "\$1" = disable ] && [ -z "\${EB_SIBLING:-}" ]; then
    (
        cd "$EB/sibling" || exit
        export EB_SIBLING=1
        bash -c 'source "\$1"; SYSTEM_BIN_DIRS=("\$2"); provision_tor_egress_boot_unit 172.28.0.0/24 172.28.0.25' _ "$STACK" "$EB/bin"
        touch "$EB/race.done"
    ) >/dev/null 2>&1 &
    for _ in {1..600}; do
        [ ! -e "$EB/race.waiting" ] && [ ! -e "$EB/race.done" ] || break
        sleep 0.05
    done
    [ -e "$EB/race.done" ] || touch "$EB/race.blocked"
fi
exec "$EB/bin/systemctl.plain" "\$@"
EOF
chmod +x "$EB/bin/flock" "$EB/bin/systemctl"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
for _ in {1..600}; do
    [ ! -e "$EB/race.done" ] || break
    sleep 0.05
done
assert_eq "a sibling's install that lands mid-removal waits for the removal" "$([ -e "$EB/race.blocked" ] && echo waited)" "waited"
assert_contains "...and its unit is there afterwards" "$(cat "$EB_UNIT" 2>/dev/null)" "# pithead-owner=$(cd "$EB/sibling" && pwd -P)"
assert_eq "only root can open the lock file, so no other user can hold it" "$(find "$EB/units/pithead-boot-units.lock" -perm 600 | wc -l | tr -d ' ')" "1"
mv "$EB/bin/systemctl.plain" "$EB/bin/systemctl"
printf '#!/usr/bin/env bash\nexit 1\n' >"$EB/bin/flock"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
eb_rc=0
printf '# pithead-owner=%s\n' "$EB" >"$EB_UNIT"
eb_out=$(eb_run remove_tor_egress_boot_unit 2>&1) || eb_rc=$?
assert_eq "a lock that never comes free changes nothing and fails" "$eb_rc $([ -e "$EB_UNIT" ] && echo present)" "1 present"
assert_contains "...and says so" "$eb_out" "boot-unit:lock-failed"
rm -f "$EB/bin/flock" "$EB/race."*

echo "== takeover: the command the keep message names moves the unit here (#4883) =="
EB_BS="$EB/live\\nstack"
mkdir -p "$EB_BS"
printf '# pithead-owner=%s\n' "$EB_BS" >"$EB_UNIT"
eb_out=$(eb_run remove_tor_egress_boot_unit 2>&1)
assert_contains "a backslash in the owner's path is printed as it is" "$eb_out" "another checkout ($(cd "$EB_BS" && pwd -P)) that still exists"
EB_ESC="$EB/live"$'\033'"x"
mkdir -p "$EB_ESC"
printf '# pithead-owner=%s\n' "$EB_ESC" >"$EB_UNIT"
assert_contains "a control character in the owner's path never reaches the terminal" "$(eb_run remove_tor_egress_boot_unit 2>&1)" "/live?x) that still exists"
rmdir "$EB_ESC"
assert_contains "the keep message names up" "$eb_out" "run 'PITHEAD_STEAL_CONTROL_UNITS=1 ./pithead up' here"
cat >"$EB/up.sh" <<'EOF'
SYSTEM_BIN_DIRS=("${BASH_SOURCE[0]%/*}/bin")
for eb_fn in validate_config_document warn_missing_data_dirs migrate_compose_project verify_release_images \
    compose_up_checked provision_local_miner print_clearnet_banner announce_dashboard_url print_first_run_epilogue; do
    eval "$eb_fn() { :; }"
done
stack_up
EOF
eb_rc=0
PITHEAD_ENGINE=docker PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$EB/units" PATH="$EB/bin:$PATH" PITHEAD_STEAL_CONTROL_UNITS=1 \
    run_sourced_e "$EB" source "$EB/up.sh" >/dev/null 2>&1 || eb_rc=$?
assert_rc "the advised up succeeds" "$eb_rc" "0"
assert_eq "up with an unchanged configuration makes this checkout the owner" "$(grep '^# pithead-owner=' "$EB_UNIT")" "# pithead-owner=$(cd "$EB" && pwd -P)"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "...so its opt-out then removes the unit" "$([ -e "$EB_UNIT" ] && echo present)" ""
rm -rf "$EB_BS" "$EB/sibling" "$EB_UNIT"
