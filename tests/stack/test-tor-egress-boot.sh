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
        PATH="$EB/bin:$PATH" run_sourced "$EB" eb_system_bin "${EB_SYSTEM_BIN:-$EB/bin}" "$@"
}
eb_system_bin() {
    # shellcheck disable=SC2034
    SYSTEM_BIN_DIRS=("$1")
    shift
    "$@"
}
EB_UNIT="$EB/units/pithead-egress.service"

echo "== unit: render_tor_egress_boot_unit — ordered ahead of docker, pulled in by it (#2460) =="
BU=$(run_sourced "$SANDBOX" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)
assert_contains "runs before docker.service starts the containers" "$BU" "Before=docker.service"
assert_contains "every docker start requires it, so Docker does not start when it fails (boot and socket activation)" "$BU" "RequiredBy=docker.service"
assert_eq "Docker does not merely want it" "$(printf '%s\n' "$BU" | grep -c '^WantedBy=')" "0"
assert_contains "runs after the host's own firewall loaders, so they cannot flush it" "$BU" \
    "After=ufw.service firewalld.service netfilter-persistent.service nftables.service"
assert_contains "a oneshot that stays active" "$BU" "RemainAfterExit=yes"
assert_contains "records the installing checkout as its owner" "$BU" "# pithead-owner=$(cd "$SANDBOX" && pwd -P)"
assert_contains "pre-creates DOCKER-USER, tolerating an existing chain" "$BU" "ExecStart=-/usr/sbin/iptables -N DOCKER-USER"
assert_eq "the DROP is the FIRST insert, so a half-finished start fails closed" \
    "$(printf '%s\n' "$BU" | grep -m1 -- ' -I ')" \
    "ExecStart=/usr/sbin/iptables -I DOCKER-USER 1 -m comment --comment pithead-tor-egress -s 172.28.0.0/24 -j DROP -w 5"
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
        read -r -a w <<<"${cmd% -w 5}"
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

echo "== unit: systemd and then bash hand nft the rendered audit table, quotes intact (#4385) =="
eb_systemd_decode() {
    python3 -I -c '
import re, sys
m = re.fullmatch(r"ExecStart=-/bin/bash -c \x27(.*)\x27", sys.argv[1])
pairs = {"\\\\": "\\", "\\\"": "\"", "\\\x27": "\x27", "\\n": "\n", "%%": "%", "$$": "$"}
def one(t):
    tok = t.group(0)
    if tok in pairs:
        return pairs[tok]
    if tok[0] in "\\%$\x27":
        sys.exit("systemd would not pass through: " + tok)
    return tok
sys.stdout.write(re.sub(r"(?s)[\\%$].|.", one, m.group(1)))
' "$1"
}
mkdir -p "$EB_AUD/nftstub"
printf '#!/bin/sh\ncat >"%s"\n' "$EB_AUD/nft.in" >"$EB_AUD/nftstub/nft"
chmod +x "$EB_AUD/nftstub/nft"
cp "$ROOT/data/egress-map.tsv" "$EB_AUD/data/egress-map.tsv"
BUQ=$(PATH="$EB_AUD/nftstub:$PATH" run_sourced "$EB_AUD" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25)
BUQ_CMD=$(eb_systemd_decode "$(printf '%s\n' "$BUQ" | grep '^ExecStart=-/bin/bash -c ')")
PATH="$EB_AUD/nftstub:$PATH" bash -c "$BUQ_CMD"
assert_eq "nft receives exactly what render_host_egress_audit_nft prints" "$(cat "$EB_AUD/nft.in" 2>/dev/null)" \
    "$(run_sourced "$EB_AUD" render_host_egress_audit_nft appliance)"
assert_contains "with the log prefix still quoted" "$(cat "$EB_AUD/nft.in" 2>/dev/null)" \
    'log prefix "pithead-egress-audit: "'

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

# shellcheck source=tests/stack/firewall/boot-unit-ownership.sh
source "$HERE/firewall/boot-unit-ownership.sh" || return $?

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

echo "== unit: every iptables call in the boot unit waits for the xtables lock =="
eb_nowait() { grep -o "/usr/sbin/iptables [^;']*" | grep -vc -- ' -w 5$'; }
assert_eq "every iptables call in the plain unit waits up to 5 s for the xtables lock" "$(eb_nowait <<<"$BU")" "0"
BU_MARK=$(run_sourced "$SANDBOX" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25 172.28.0.26 172.28.0.27 172.28.0.28 172.28.0.29)
assert_eq "every iptables call waits in a unit with sync, P2Pool, XvB and donation markers" "$(eb_nowait <<<"$BU_MARK")" "0"
assert_eq "each marker line's insert waits for the lock" "$(grep -c "^ExecStart=/bin/bash -c '.* -j ACCEPT -w 5; fi'$" <<<"$BU_MARK")" "4"
EB_OLD=$(run_sourced "$EB" render_tor_egress_boot_unit "$EB/bin/iptables" 172.28.0.0/24 172.28.0.25)
printf '%s\n' "${EB_OLD// -w 5/}" >"$EB_UNIT"
rm -f "$EB/systemctl.log"
SYSTEMCTL_ENABLED=0 eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_eq "an enabled unit without the lock wait is rewritten by the next apply" "$(cat "$EB_UNIT")" \
    "$(run_sourced "$EB" render_tor_egress_boot_unit "$EB/bin/iptables" 172.28.0.0/24 172.28.0.25)"
assert_contains "and systemd is reloaded for it" "$(cat "$EB/systemctl.log")" "daemon-reload"
assert_contains "and it is re-linked from its [Install] section, so an older WantedBy link goes" "$(cat "$EB/systemctl.log")" "reenable pithead-egress.service"

echo "== unit: the boot unit names iptables from the system folders, never from PATH =="
mkdir -p "$EB/sys/sbin" "$EB/sys/bin" "$EB/sys/dir/iptables"
cp "$EB/bin/iptables" "$EB/sys/bin/iptables"
assert_eq "the system folders are /usr/sbin, /usr/bin, /sbin and /bin, and the environment cannot change them" \
    "$(SYSTEM_BIN_DIRS=/tmp run_sourced "$SANDBOX" eval 'printf "%s " "${SYSTEM_BIN_DIRS[@]}"')" "/usr/sbin /usr/bin /sbin /bin "
assert_eq "the first system folder holding an executable iptables wins; a folder of that name does not count" \
    "$(run_sourced "$SANDBOX" eval "SYSTEM_BIN_DIRS=('$EB/sys/sbin' '$EB/sys/dir' '$EB/sys/bin'); system_binary iptables")" "$EB/sys/bin/iptables"
run_sourced "$SANDBOX" eval "SYSTEM_BIN_DIRS=('$EB/sys/sbin' '$EB/sys/dir'); system_binary iptables" >/dev/null
assert_rc "no system folder holding it is a failure" "$?" "1"
chmod -x "$EB/sys/bin/iptables"
run_sourced "$SANDBOX" eval "SYSTEM_BIN_DIRS=('$EB/sys/bin'); system_binary iptables" >/dev/null
assert_rc "a file that cannot be executed does not count" "$?" "1"
chmod +x "$EB/sys/bin/iptables"
rm -f "$EB_UNIT"
EB_SYSTEM_BIN="$EB/sys/bin" eb_run apply_tor_egress_firewall >/dev/null 2>&1
assert_contains "apply writes the system iptables into the unit while PATH finds another one first" "$(cat "$EB_UNIT" 2>/dev/null)" \
    "ExecStart=-$EB/sys/bin/iptables -N DOCKER-USER"
assert_not_contains "...and never the copy PATH finds" "$(cat "$EB_UNIT" 2>/dev/null)" "$EB/bin/iptables"
rm -f "$EB_UNIT"
eb_out=$(EB_SYSTEM_BIN="$EB/sys/sbin" eb_run apply_tor_egress_firewall 2>&1)
assert_eq "with iptables only on PATH, no boot unit is written" "$(test -e "$EB_UNIT" && echo present)" ""
assert_contains "...and apply says so" "$eb_out" "egress-boot:no-system-iptables"

printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=false\n' >"$EB/.env"
assert_contains "DIY opt-out: doctor claims only Tor-routed commands (#4709)" "$(eb_doctor)" "The container fence is off; only Tor-routed commands are claimed"
printf 'NETWORK_SUBNET=172.28.0.0/24\nNETWORK_PREFIX=172.28.0\nTOR_EGRESS_FIREWALL=true\n' >"$EB/.env"

echo "== root caller reads the ruleset directly; a non-root caller keeps the sudo fallback (#4886) =="
ER="$SANDBOX/egress-root"
mkdir -p "$ER/bin"
printf 'NETWORK_SUBNET=172.28.0.0/24\nTOR_EGRESS_FIREWALL=true\n' >"$ER/.env"
cat >"$ER/bin/id" <<'EOF2'
#!/usr/bin/env bash
[ "$1" = -u ] && { echo "${FAKE_UID:-0}"; exit 0; }
exec /usr/bin/id "$@"
EOF2
cat >"$ER/bin/sudo" <<EOF2
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$ER/sudo.log"
[ "\${SUDO_REFUSE:-0}" = 1 ] && exit 1
while [ \$# -gt 0 ]; do case "\$1" in -n) shift ;; *) break ;; esac; done
exec "\$@"
EOF2
cat >"$ER/bin/nft" <<EOF2
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$ER/nft.log"
case "\$*" in "list tables") exit 0 ;; esac
exit 1
EOF2
chmod +x "$ER"/bin/*
er_rc() {
    local rc=0
    : >"$ER/sudo.log"
    : >"$ER/nft.log"
    FAKE_UID="$1" SUDO_REFUSE="${2:-0}" PITHEAD_ENGINE=podman PATH="$ER/bin:$PATH" \
        run_sourced "$ER" tor_egress_enforced >/dev/null 2>&1 || rc=$?
    echo "$rc"
}
assert_eq "root: an absent table reads as not enforced (rc 1)" "$(er_rc 0)" "1"
assert_eq "root: sudo is never invoked" "$(wc -c <"$ER/sudo.log" | tr -d ' ')" "0"
assert_contains "root: nft is read directly" "$(cat "$ER/nft.log")" "list tables"
assert_eq "non-root: an absent table still reads as not enforced (rc 1)" "$(er_rc 1000)" "1"
assert_contains "non-root: the read goes through sudo -n" "$(cat "$ER/sudo.log")" "-n nft list tables"
assert_eq "non-root: a sudo refusal is unreadable (rc 3), never absent" "$(er_rc 1000 1)" "3"

for eal_path in $(grep -oE '/[A-Za-z0-9./_-]+/(02f-host-egress-audit\.sh|egress-map\.tsv)' "$ROOT/os/overlay/pithead-egress-audit" | sort -u); do
    assert_contains "the audit boot unit only names files the image installs (#4938)" "$(grep '^COPY ' "$ROOT/os/rootfs/Dockerfile")" " $eal_path"
done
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
