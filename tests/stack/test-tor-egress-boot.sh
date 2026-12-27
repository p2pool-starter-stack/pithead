# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Tor-egress across a DIY host REBOOT (#2460): DOCKER-USER is emptied by a reboot while every
# container comes back on its own, so the rules must be restored by a boot unit ordered ahead of
# docker.service. These pin the unit's ordering, what running its ExecStart lines leaves in the
# chain (fresh boot, manual restart, a foreign rule, an insert failing halfway), that
# apply/opt-out/uninstall own the unit, and that doctor warns when it is missing. Self-contained
# stubs, like test-tor-egress-enforcement.sh, so run.sh's source order cannot matter.
# Sourced by tests/stack/run.sh.

EB="$SANDBOX/egress-boot"
mkdir -p "$EB/bin" "$EB/units"
printf '#!/usr/bin/env bash\nexec "$@"\n' >"$EB/bin/sudo"
printf '#!/usr/bin/env bash\necho Linux\n' >"$EB/bin/uname" # OS_TYPE is read when pithead is sourced
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s/ipt.log"\n' "$EB" >"$EB/bin/iptables"
printf '#!/usr/bin/env bash\nexit 0\n' >"$EB/bin/iptables-save"
printf '#!/usr/bin/env bash\nexit 0\n' >"$EB/bin/nft"
# systemctl logs every call; `is-enabled` answers from SYSTEMCTL_ENABLED (default: not enabled).
cat >"$EB/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$EB/systemctl.log"
[ "\$1" = is-enabled ] && exit "\${SYSTEMCTL_ENABLED:-1}"
exit 0
EOF
chmod +x "$EB"/bin/*
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
eb_run() {
    PITHEAD_ENGINE="${EB_ENGINE:-docker}" PITHEAD_APPLIANCE="${EB_APPLIANCE:-0}" PITHEAD_UNIT_DIR="$EB/units" \
        PATH="$EB/bin:$PATH" run_sourced "$EB" "$@"
}
EB_UNIT="$EB/units/pithead-egress.service"

echo "== unit: render_tor_egress_boot_unit — ordered ahead of docker, pulled in by it (#2460) =="
BU=$(run_sourced "$SANDBOX" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)
assert_contains "runs before docker.service starts the containers" "$BU" "Before=docker.service"
assert_contains "every docker start pulls it in (boot and socket activation)" "$BU" "WantedBy=docker.service"
assert_contains "runs after the host's own firewall loaders, so they cannot flush it" "$BU" \
    "After=ufw.service firewalld.service netfilter-persistent.service nftables.service"
assert_contains "a oneshot that stays active" "$BU" "RemainAfterExit=yes"
assert_contains "records the installing checkout as its owner" "$BU" "# pithead-owner=$(cd "$SANDBOX" && pwd -P)"
assert_contains "pre-creates DOCKER-USER, tolerating an existing chain" "$BU" "ExecStart=-/usr/sbin/iptables -N DOCKER-USER"
assert_eq "the DROP is the FIRST insert, so a half-finished start fails closed" \
    "$(printf '%s\n' "$BU" | grep -m1 -- ' -I ')" \
    "ExecStart=/usr/sbin/iptables -I DOCKER-USER 1 -m comment --comment pithead-tor-egress -s 172.28.0.0/24 -j DROP"
assert_eq "an insert failure fails the unit (no '-' prefix on any insert)" "$(printf '%s\n' "$BU" | grep -c '^ExecStart=-.* -I ')" "0"
assert_eq "every ExecStart runs iptables and nothing else (no checkout path, no socket-activation deadlock)" \
    "$(printf '%s\n' "$BU" | grep '^ExecStart=' | grep -vc '^ExecStart=-\{0,1\}/usr/sbin/iptables ')" "0"
assert_contains "honours a custom subnet (#180)" \
    "$(run_sourced "$SANDBOX" render_tor_egress_boot_unit /sbin/iptables 172.30.5.0/24 172.30.5.25)" "-s 172.30.5.0/24 -j DROP"

# Run the unit's ExecStart lines the way systemd does — in order, a `-` line may fail, any other
# failure stops the unit — against a model DOCKER-USER chain file (top rule first). FAIL_AT=<n>
# makes the n-th insert fail.
eb_boot() { # <unit text> <chain file>
    local unit="$1" chain="$2" line cmd tolerant n=0 spec
    local -a w
    while IFS= read -r line; do
        case "$line" in ExecStart=*) ;; *) continue ;; esac
        cmd="${line#ExecStart=}" tolerant=0
        case "$cmd" in -*) tolerant=1 cmd="${cmd#-}" ;; esac
        case "$cmd" in /bin/bash\ *) continue ;; esac
        read -r -a w <<<"$cmd"
        case "${w[1]}" in
        -N) ;;
        -I)
            n=$((n + 1))
            [ "$n" != "${FAIL_AT:-0}" ] || return 1
            spec="${w[*]:4}"
            {
                printf '%s\n' "$spec"
                cat "$chain"
            } >"$chain.new" && mv "$chain.new" "$chain"
            ;;
        -D)
            spec="${w[*]:3}"
            if grep -qxF -- "$spec" "$chain"; then
                awk -v s="$spec" '!d && $0 == s { d = 1; next } 1' "$chain" >"$chain.new" && mv "$chain.new" "$chain"
            elif [ "$tolerant" = 0 ]; then
                return 1
            fi
            ;;
        *) return 1 ;;
        esac
    done <<<"$unit"
}
EB_WANT=$(run_sourced "$SANDBOX" tor_egress_rules 172.28.0.0/24 172.28.0.25 | sed 's/^/-m comment --comment pithead-tor-egress /')

echo "== boot: the unit's ExecStart lines rebuild the fail-closed chain on an empty DOCKER-USER =="
: >"$EB/chain"
eb_boot "$BU" "$EB/chain"
assert_rc "a fresh boot's start succeeds" "$?" "0"
assert_eq "a fresh boot leaves exactly the apply-time rules, in order, DROP last" "$(cat "$EB/chain")" "$EB_WANT"
eb_boot "$BU" "$EB/chain"
assert_eq "a manual restart replaces the rules instead of stacking duplicates" "$(cat "$EB/chain")" "$EB_WANT"
printf '%s\n' "-j RETURN" >"$EB/chain"
eb_boot "$BU" "$EB/chain"
assert_eq "a foreign DOCKER-USER rule survives, below ours" "$(cat "$EB/chain")" "$(printf '%s\n%s' "$EB_WANT" "-j RETURN")"
: >"$EB/chain"
FAIL_AT=3 eb_boot "$BU" "$EB/chain"
assert_rc "an insert failing halfway fails the unit" "$?" "1"
assert_contains "and the DROP is already live — a partial start over-blocks, never opens" "$(cat "$EB/chain")" \
    "-s 172.28.0.0/24 -j DROP"

echo "== provision: apply writes and enables the boot unit on a DIY Docker host (#2460) =="
rm -f "$EB_UNIT" "$EB/systemctl.log"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "apply writes the unit the renderer produces" "$(cat "$EB_UNIT" 2>/dev/null)" \
    "$(run_sourced "$EB" render_tor_egress_boot_unit "$EB/bin/iptables" 172.28.0.0/24 172.28.0.25)"
assert_contains "apply enables it for the next boot" "$(cat "$EB/systemctl.log")" "enable pithead-egress.service"
assert_not_contains "apply does not start it (the live rules are apply's own; no double insert)" "$(cat "$EB/systemctl.log")" "--now"
assert_not_contains "and never starts or restarts it" "$(cat "$EB/systemctl.log")" "start pithead-egress"
rm -f "$EB/systemctl.log"
SYSTEMCTL_ENABLED=0 eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_not_contains "a re-apply with the same unit, already enabled, does not reload systemd" "$(cat "$EB/systemctl.log")" "daemon-reload"
printf 'NETWORK_SUBNET=172.29.0.0/24\nNETWORK_PREFIX=172.29.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
SYSTEMCTL_ENABLED=0 eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_contains "a changed subnet rewrites the unit" "$(cat "$EB_UNIT")" "-s 172.29.0.0/24 -j DROP"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"

echo "== unit: with the egress map present the boot unit also restores the log-only audit table (#4195) =="
EB_AUD="$EB/auditmap"
mkdir -p "$EB_AUD/data"
printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\nappliance\tpool lan\tallow\tallow\tlan\tlan-guard\tnone\n' >"$EB_AUD/data/egress-map.tsv"
BUA=$(PATH="$EB/bin:$PATH" run_sourced "$EB_AUD" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)
assert_contains "the audit table is loaded by a tolerant line, so it can never block the fence" \
    "$BUA" "ExecStart=-/bin/bash -c "
assert_contains "the inline nft script carries the logged would_drop counter" "$BUA" "would_drop"
assert_eq "exactly one bash loader line runs in this render" \
    "$(printf '%s\n' "$BUA" | grep -c '/bin/bash -c ')" "1"
assert_eq "the inline audit script carries no terminal drop or reject" \
    "$(printf '%s\n' "$BUA" | grep '/bin/bash -c ' | grep -Ec '(^|[[:space:]])(drop|reject)([[:space:]]|$)')" "0"
BUN=$(PATH="$EB/bin:$PATH" run_sourced "$SANDBOX" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)
assert_not_contains "no map means no audit line — never an invented table" "$BUN" "would_drop"

mkdir -p "$EB/data"
cp "$EB_AUD/data/egress-map.tsv" "$EB/data/egress-map.tsv"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_contains "apply bakes the map's audit table into the boot unit" "$(cat "$EB_UNIT")" "would_drop"
rm -rf "$EB/data" "$EB_AUD"

rm -f "$EB_UNIT"
EB_APPLIANCE=1 eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "the appliance gets no unit (pithead-boot owns its boot path)" "$([ -e "$EB_UNIT" ] && echo present)" ""
EB_ENGINE=podman eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "a podman host gets no DOCKER-USER unit" "$([ -e "$EB_UNIT" ] && echo present)" ""

echo "== provision: opt-out and uninstall remove only the boot unit (#2460) =="
eb_run apply_tor_egress_firewall >/dev/null 2>&1
printf '[Unit]\n' >"$EB/units/other-firewall.service"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
rm -f "$EB/systemctl.log"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "opting out removes the unit" "$([ -e "$EB_UNIT" ] && echo present)" ""
assert_contains "and disables it" "$(cat "$EB/systemctl.log")" "disable pithead-egress.service"
assert_eq "another service's unit is left alone" "$([ -e "$EB/units/other-firewall.service" ] && echo present)" "present"

printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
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
assert_contains "uninstall completes" "$un_out" "Uninstalled."
assert_eq "uninstall removes the boot unit" "$([ -e "$EB_UNIT" ] && echo present)" ""
assert_eq "uninstall leaves another service's unit alone" "$([ -e "$EB/units/other-firewall.service" ] && echo present)" "present"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"

echo "== removal: a sibling checkout's boot unit survives, this checkout's is removed (#4883) =="
mkdir -p "$EB/sibling"
printf '# pithead-owner=%s\n' "$EB/sibling" >"$EB_UNIT"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "a sibling checkout's unit is left alone" "$([ -e "$EB_UNIT" ] && echo present)" "present"
eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_contains "apply writes this checkout as the unit's owner" "$(cat "$EB_UNIT")" "# pithead-owner=$(cd "$EB" && pwd -P)"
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
    run_sourced "$EB_ODD" apply_tor_egress_firewall >/dev/null 2>&1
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
assert_contains "uninstall stops on a unit whose owner it cannot read" "$un_out" "uninstall stopped: pithead-egress.service"
assert_not_contains "...before it stops the stack" "$un_out" "docker compose down"
assert_eq "...and keeps .env for the retry" "$([ -e "$EB/.env" ] && echo present)" "present"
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
assert_eq "a deletion that fails is reported, not swallowed" "$eb_rc $(grep -c 'egress-boot:unit-left' <<<"$eb_out")" "1 1"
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
        bash -c 'source "\$1"; provision_tor_egress_boot_unit 172.28.0.0/24 172.28.0.25' _ "$STACK"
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
assert_contains "the keep message names up" "$eb_out" "run 'PITHEAD_STEAL_CONTROL_UNITS=1 ./pithead up' here"
cat >"$EB/up.sh" <<'EOF'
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
assert_contains "up with an unchanged configuration makes this checkout the owner" "$(cat "$EB_UNIT")" "# pithead-owner=$(cd "$EB" && pwd -P)"
eb_run remove_tor_egress_boot_unit >/dev/null 2>&1
assert_eq "...so its opt-out then removes the unit" "$([ -e "$EB_UNIT" ] && echo present)" ""
rm -rf "$EB_BS" "$EB/sibling" "$EB_UNIT"

echo "== doctor: live rules without the boot unit are not reported as reboot-safe (#2460) =="
eb_doctor() {
    (
        cd "$EB" || exit
        export PITHEAD_ENGINE=docker PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$EB/units" PATH="$EB/bin:$PATH"
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        container_is_running() { return 0; }
        tor_egress_enforced() { return 0; }
        check_egress_firewall_installed 2>&1
    )
}
dr=$(SYSTEMCTL_ENABLED=1 eb_doctor)
assert_contains "the live rules still read as installed" "$dr" "fail-closed via iptables"
assert_contains "a missing boot unit WARNs that a reboot drops the rules" "$dr" "will NOT survive a reboot"
assert_not_contains "no reboot WARN once the unit is enabled" "$(SYSTEMCTL_ENABLED=0 eb_doctor)" "will NOT survive a reboot"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
assert_contains "DIY opt-out: doctor claims only Tor-routed commands (#4709)" "$(eb_doctor)" "The container fence is off; only Tor-routed commands are claimed"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"
EAL="$SANDBOX/egress-audit-boot"
mkdir -p "$EAL/bin"
printf '#!/usr/bin/env bash\nexec "$@"\n' >"$EAL/bin/sudo"
printf '#!/usr/bin/env bash\necho Linux\n' >"$EAL/bin/uname"
printf '#!/usr/bin/env bash\n[ "$1" = -f ] || exit 1\ncat >"%s/loaded.nft"\n' "$EAL" >"$EAL/bin/nft"
chmod +x "$EAL"/bin/*
printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\nappliance\tpublished node ports\tlan\tlan\tlan\tnone\tnone\nrig\tpool\tallow\tallow\thost\tnone\tnone\n' >"$EAL/map.tsv"
eal_boot() {
    rm -f "$EAL/loaded.nft" "$EAL/state"
    PATH="$EAL/bin:$PATH" PITHEAD_EGRESS_AUDIT_SLICE="$ROOT/lib/pithead/02f-host-egress-audit.sh" \
        PITHEAD_EGRESS_AUDIT_MAP="$EAL/map.tsv" PITHEAD_EGRESS_AUDIT_STATE="$EAL/state" \
        PITHEAD_MACHINE_ROLE_FILE="$1" bash "$ROOT/os/overlay/pithead-egress-audit" 2>&1
    cat "$EAL/loaded.nft" 2>/dev/null
}
printf 'rig\n' >"$EAL/role-rig"
printf 'pithead\n' >"$EAL/role-pithead"
out=$(eal_boot "$EAL/role-rig")
assert_contains "a rig boot loads the audit table" "$out" "Log-only host egress audit table loaded"
assert_not_contains "a rig boot renders the rig rows, which this test map gives no LAN route" "$out" 'comment "lan"'
out=$(eal_boot "$EAL/role-pithead")
assert_contains "a coordinator boot loads the appliance rows, with their LAN route" "$out" 'comment "lan"'
out=$(eal_boot "$EAL/no-role")
assert_contains "a boot before the wizard writes a role loads the appliance rows" "$out" 'comment "lan"'
