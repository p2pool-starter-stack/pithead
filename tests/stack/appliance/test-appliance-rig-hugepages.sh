# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== unit: pithead-hugepages role fork — a rig reserves nothing (#4010) =="
RH="$SANDBOX/hugepages-role"
mkdir -p "$RH"
printf 'MemTotal:       16250000 kB\n' >"$RH/meminfo-16g"
printf 'MemTotal:       4000000 kB\n' >"$RH/meminfo-4g"
printf 'rig\n' >"$RH/role-rig"
printf 'both\n' >"$RH/role-both"
printf 'pithead\n' >"$RH/role-coordinator"

hg_role_boot() {
    printf '3072\n' >"$RH/nr_hugepages"
    rm -f "$RH/marker"
    (
        export PITHEAD_MEMINFO="$2" PITHEAD_NR_HUGEPAGES_FILE="$RH/nr_hugepages" \
            PITHEAD_HUGEPAGES_MARKER="$RH/marker" PITHEAD_MACHINE_ROLE_FILE="$RH/role-$1"
        # shellcheck disable=SC1091
        source "$ROOT/os/overlay/pithead-hugepages"
        main
    )
}

out=$(hg_role_boot rig "$RH/meminfo-16g")
assert_eq "rig on the supported machine releases even the full baked pool (#4010)" "$(cat "$RH/nr_hugepages")" "0"
assert_eq "rig boot writes no degraded marker (#4010)" "$(cat "$RH/marker" 2>/dev/null || echo absent)" "absent"
assert_contains "rig boot names who sizes the pool instead (#4010)" "$out" "RigForge sizes the pool"
assert_not_contains "rig boot carries none of the coordinator's degraded prose (#4010)" "$out" "below the supported 16 GB"

out=$(hg_role_boot rig "$RH/meminfo-4g")
assert_eq "rig on a 4 GiB machine reserves nothing (#4010)" "$(cat "$RH/nr_hugepages")" "0"
assert_eq "a small rig writes no degraded marker either (#4010)" "$(cat "$RH/marker" 2>/dev/null || echo absent)" "absent"
assert_not_contains "a small rig is never told its stack will not run (#4010)" "$out" "will not run reliably"

out=$(hg_role_boot both "$RH/meminfo-4g")
assert_eq "role=both keeps the coordinator tier exactly (#4010)" "$(cat "$RH/nr_hugepages")" "0"
assert_contains "role=both still gets the coordinator's degraded words (#4010)" "$out" "far below the supported 16 GB"

out=$(hg_role_boot coordinator "$RH/meminfo-16g")
assert_eq "role=pithead keeps the full baked pool untouched (#4010)" "$(cat "$RH/nr_hugepages")" "3072"
assert_eq "role=pithead says nothing (#4010)" "$out" ""

mkdir -p "$RH/unwritable"
out=$(
    export PITHEAD_MEMINFO="$RH/meminfo-16g" PITHEAD_NR_HUGEPAGES_FILE="$RH/unwritable" \
        PITHEAD_HUGEPAGES_MARKER="$RH/marker" PITHEAD_MACHINE_ROLE_FILE="$RH/role-rig"
    # shellcheck disable=SC1091
    source "$ROOT/os/overlay/pithead-hugepages"
    main
)
assert_contains "an unwritable pool write says so (#4010)" "$out" "could not release the hugepage pool"
assert_not_contains "an unwritable pool write never claims the reservation is released (#4010)" "$out" "reservation is released"

har_role() {
    (
        cd "$RH" || exit 1
        PITHEAD_APPLIANCE=1 PITHEAD_MEMINFO="$2" PITHEAD_NR_HUGEPAGES_FILE="$RH/nr-hugepages" \
            PITHEAD_HUGEPAGES_MARKER="$RH/har-marker" run_sourced "$RH" hugepages_apply_role "$1" >/dev/null 2>&1
    )
}
printf '3072\n' >"$RH/nr-hugepages"
printf 'degraded words\npages=3072\n' >"$RH/har-marker"
har_role rig "$RH/meminfo-16g"
assert_eq "accepting the rig role releases a coordinator-tier pool (#4010)" "$(cat "$RH/nr-hugepages")" "0"
assert_eq "accepting the rig role clears the degraded marker (#4010)" "$(cat "$RH/har-marker" 2>/dev/null || echo absent)" "absent"
printf '0\n' >"$RH/nr-hugepages"
rm -f "$RH/har-marker"
printf 'MemTotal:       8192000 kB\n' >"$RH/meminfo-8g"
har_role both "$RH/meminfo-8g"
assert_eq "rig to coordinator on 8 GiB raises only to the reduced tier (#4010)" "$(cat "$RH/nr-hugepages")" "2048"
assert_eq "rig to coordinator records the reduced tier as the cap (#4010)" "$(sed -n 's/^pages=//p' "$RH/har-marker" 2>/dev/null)" "2048"
printf '4000\n' >"$RH/nr-hugepages"
har_role both "$RH/meminfo-8g"
assert_eq "a coordinator grow never shrinks a larger pool (#4010)" "$(cat "$RH/nr-hugepages")" "4000"
assert_eq "a larger pool still gets the reduced-tier cap recorded (#4010)" "$(sed -n 's/^pages=//p' "$RH/har-marker" 2>/dev/null)" "2048"

marker_of_boot() {
    hg_role_boot coordinator "$1" >/dev/null
    cat "$RH/marker"
}
har_role pithead "$RH/meminfo-8g"
assert_eq "accepting a coordinator on 8 GiB records the boot unit's own words (#4010)" \
    "$(cat "$RH/har-marker")" "$(marker_of_boot "$RH/meminfo-8g")"
har_role pithead "$RH/meminfo-4g"
assert_eq "accepting a coordinator on 4 GiB records the boot unit's own words (#4010)" \
    "$(cat "$RH/har-marker")" "$(marker_of_boot "$RH/meminfo-4g")"
assert_not_contains "a 4 GiB coordinator is never told mining can still run (#4010)" "$(cat "$RH/har-marker")" "so mining can still run"

echo "== unit: a small machine masks the baked reservation before systemd-sysctl (#4010) =="
hg_mask() {
    rm -rf "$RH/sysctl.d"
    PITHEAD_MEMINFO="$1" PITHEAD_SYSCTL_RUN_DIR="$RH/sysctl.d" bash "$ROOT/os/overlay/pithead-hugepages" --mask-baked-sysctl
    cat "$RH/sysctl.d/99-zz-pithead-small-ram.conf" 2>/dev/null || echo absent
}
assert_eq "4 GiB masks the baked 3072 pages (#4010)" "$(hg_mask "$RH/meminfo-4g")" "vm.nr_hugepages=0"
assert_eq "8 GiB keeps the baked reservation until the unit trims it (#4010)" "$(hg_mask "$RH/meminfo-8g")" "absent"
assert_eq "16 GiB keeps the baked reservation (#4010)" "$(hg_mask "$RH/meminfo-16g")" "absent"
hg_mask "$RH/meminfo-4g" >/dev/null
RH_BAKED=$(grep -oE '/etc/sysctl\.d/[^ ]+hugepages\.conf' "$ROOT/os/rootfs/Dockerfile" | head -1)
assert_eq "the mask sorts after the baked file, so its value wins (#4010)" \
    "$(printf '%s\n' "$(ls "$RH/sysctl.d")" "${RH_BAKED##*/}" | LC_ALL=C sort | tail -1)" "99-zz-pithead-small-ram.conf"

echo "== unit: the rig's pool is sized for the mode its RAM can hold (#4010) =="
mkdir -p "$RH/rigforge" "$RH/bin"
printf '#!/bin/sh\necho 2\n' >"$RH/bin/nproc"
chmod +x "$RH/bin/nproc"
printf '{"pool":"192.0.2.5:3333","worker":"shed-3"}' >"$RH/rig.json"
rig_sizing() {
    printf 'MemTotal:       %s kB\n' "$1" >"$RH/meminfo-rig"
    PATH="$RH/bin:$PATH" PITHEAD_MEMINFO="$RH/meminfo-rig" PITHEAD_RIGFORGE_DIR="$RH/rigforge" \
        run_sourced "$RH" render_rig_miner_config >/dev/null 2>&1
    jq -r '.xmrig.randomx.mode + " " + (.hugepages_pool_ceiling_mb // "none" | tostring)' "$RH/rigforge/config.json"
}
assert_eq "2 GiB: auto, and the pool stops at light mode's 140 pages (#4010)" "$(rig_sizing 2013000)" "auto 280"
assert_eq "2.5 GiB: XMRig's auto would pick fast and starve the OS, so light (#4010)" "$(rig_sizing 2500000)" "light 280"
assert_eq "4 GiB: auto with the dataset pool uncapped (#4010)" "$(rig_sizing 4000000)" "auto none"
assert_eq "more RAM at a later boot drops the cap (#4010)" "$(rig_sizing 16250000)" "auto none"

echo "== unit: doctor judges a rig's pool by RigForge's sizing, not the coordinator's budget (#4010) =="
rig_doctor() {
    printf 'HugePages_Total: %s\nHugePages_Free: 0\n' "$2" >"$RH/meminfo-doctor"
    PITHEAD_APPLIANCE=1 PITHEAD_MEMINFO="$RH/meminfo-doctor" PITHEAD_HUGEPAGES_MARKER="$RH/no-marker" \
        PITHEAD_MACHINE_ROLE_FILE="$RH/role-$1" run_sourced "$RH" check_hugepages_reserved 2>&1
}
out=$(rig_doctor rig 139)
assert_contains "a light-mode rig's 139 pages read OK (#4010)" "$out" "✓ OK   HugePages reserved: 139 total"
assert_not_contains "a rig is never measured against P2Pool's dataset (#4010)" "$out" "P2Pool"
assert_contains "a rig with no pool still warns (#4010)" "$(rig_doctor rig 0)" "⚠ WARN HugePages_Total is 0: RigForge"
assert_contains "a coordinator with 139 pages is still told it is short (#4010)" "$(rig_doctor both 139)" "only 139 of the 3072 pages"

echo "== unit: every wizard path that records a role re-decides the pool (#4010) =="
WHP_STUBS='wizard_issue_file() { printf "%s/console.issue" "$PWD"; }; agetty() { [ "$1" = --reload ]; }
container_engine() { echo true; }; export_build_provenance() { PITHEAD_REGISTRY=fixture; STACK_VERSION=dev; }
stage_wizard_spool() { mkdir -p "$1"; echo fingerprint; }; load_baked_images() { :; }; preseed_token() { echo pit-fixture; }
installer_mode_available() { return 1; }; boot_is_removable() { return 1; }; wizard_keep_requested() { return 1; }
wizard_spool_has() { return 0; }; write_handoff_card() { cat >/dev/null; }; consume_preseed_restore() { return 2; }
firstboot_consume_rig() { return 2; }; firstboot_consume_restore() { return 2; }; firstboot_consume_spool() { return 1; }
remote_node_addresses_allowed() { :; }; preflight_remote_nodes() { :; }; bash() { :; }; sleep() { :; }
wizard_prepare_miner_connection() { echo "{}"; }; reconcile_appliance_hostname() { :; }
ensure_appliance_dashboard_password() { :; }; apply_appliance_defaults() { :; }
setup() { pool_at_setup; }; setup_confirmed() { pool_at_setup; }; provision_rig_miner() { pool_at_setup; }
pool_at_setup() { cat "$PITHEAD_NR_HUGEPAGES_FILE" >"$PWD/pool-at-setup"; }
control_consume_provisioning_marker() { :; }; control_audit_provisioned() { :; }; scrub_staged_rig() { :; }'
wizard_role_pool() {
    local before="$1" seed="$2" stubs="$3" dir="$RH/wizard"
    shift 3
    rm -rf "$dir"
    mkdir -p "$dir/preseed"
    printf '%s\n' "$before" >"$dir/pool"
    printf 'stale words\npages=9\n' >"$dir/marker"
    (cd "$dir" && eval "$seed")
    PITHEAD_APPLIANCE=1 PITHEAD_PRESEED_DIR="$dir/preseed" PITHEAD_MEMINFO="$RH/meminfo-8g" \
        PITHEAD_NR_HUGEPAGES_FILE="$dir/pool" PITHEAD_HUGEPAGES_MARKER="$dir/marker" \
        run_sourced "$dir" eval "$WHP_STUBS; $stubs; firstboot_wizard $*" >"$dir/log" 2>&1
    printf '%s pool=%s %s' "$(cat "$dir/machine-role" 2>/dev/null)" "$(cat "$dir/pool-at-setup" 2>/dev/null)" \
        "$(sed -n '/^pages=/p' "$dir/marker" 2>/dev/null)"
}
WHP_RIG='{"pool":"192.0.2.5:3333","worker":"shed-3","access_token":"dcfda835679ae98638633f189d9e5979"}'
WHP_BOTH='{"local_miner":{"enabled":true}}'
assert_eq "a staged rig releases the pool before its miner starts (#4010)" \
    "$(wizard_role_pool 2048 "printf '%s' '$WHP_RIG' >preseed/pithead-rig.json" :)" "rig pool=0 "
assert_eq "a rig submitted on the page releases the pool before its miner starts (#4010)" \
    "$(wizard_role_pool 2048 : "firstboot_consume_rig() { printf '%s' '$WHP_RIG' >rig.json; }")" "rig pool=0 "
assert_eq "a pending restore raises the pool and records the cap before setup (#4010)" \
    "$(wizard_role_pool 0 "printf '%s' '$WHP_BOTH' >config.json" : --restore-pending)" "both pool=2048 pages=2048"
assert_eq "a pre-seeded configuration raises the pool and records the cap before setup (#4010)" \
    "$(wizard_role_pool 0 "printf '%s' '$WHP_BOTH' >config.json" :)" "both pool=2048 pages=2048"
assert_eq "a coordinator submitted on the page raises the pool and records the cap before setup (#4010)" \
    "$(wizard_role_pool 0 : "firstboot_consume_spool() { printf '%s' '$WHP_BOTH' >config.json; }")" "both pool=2048 pages=2048"
