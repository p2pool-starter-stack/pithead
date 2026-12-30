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
