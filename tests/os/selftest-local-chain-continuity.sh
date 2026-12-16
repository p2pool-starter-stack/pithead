#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
td="$(mktemp -d)"
trap 'rm -rf "$td"' EXIT
fails=0
expect() {
    if [ "$2" = "$3" ]; then
        printf '  ok   %s\n' "$1"
    else
        printf '  FAIL %s: expected [%s] got [%s]\n' "$1" "$2" "$3" >&2
        fails=$((fails + 1))
    fi
}
verdict() { tr '\n' ' ' <<<"$1"; }

# shellcheck source=tests/os/local-chain-continuity.sh
source "$HERE/local-chain-continuity.sh"

make_chain() {
    rm -rf "$1"
    mkdir -p "$1/lmdb"
    head -c 3145728 /dev/urandom >"$1/lmdb/data.mdb"
    printf 'lock' >"$1/lmdb/lock.mdb"
    local_chain_plant_sentinel "$1" nonce-0123456789
}

chain="$td/monero"
make_chain "$chain"
before="$(local_chain_fingerprint "$chain")"

head -c 65536 /dev/urandom >>"$chain/lmdb/data.mdb"
printf 'changed' >"$chain/lmdb/lock.mdb"
expect "a node that kept syncing passes every continuity check" \
    "sentinel=pass lmdb=pass resync=pass " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

rm -f "$chain/$LOCAL_CHAIN_SENTINEL"
expect "a replaced data dir (sentinel gone) fails the sentinel check" \
    "sentinel=fail lmdb=pass resync=pass " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

make_chain "$chain"
before="$(local_chain_fingerprint "$chain")"
printf 'other' >"$chain/$LOCAL_CHAIN_SENTINEL"
expect "a rewritten sentinel fails the sentinel check" \
    "sentinel=fail lmdb=pass resync=pass " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

make_chain "$chain"
before="$(local_chain_fingerprint "$chain")"
rm -rf "$chain/lmdb"
expect "a deleted LMDB directory fails the LMDB and resync checks" \
    "sentinel=pass lmdb=fail resync=fail " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

make_chain "$chain"
before="$(local_chain_fingerprint "$chain")"
: >"$chain/lmdb/data.mdb"
expect "an emptied data.mdb (a resync from zero) fails the resync check" \
    "sentinel=pass lmdb=pass resync=fail " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

make_chain "$chain"
before="$(local_chain_fingerprint "$chain")"
rm -f "$chain/lmdb/data.mdb"
printf 'x' >"$chain/lmdb/other.mdb"
expect "a swapped LMDB file set fails the LMDB check" \
    "sentinel=pass lmdb=fail resync=fail " "$(verdict "$(local_chain_verdicts "$before" "$(local_chain_fingerprint "$chain")")")"

expect "a sentinel with an unsafe nonce is refused" "refused" "$(local_chain_plant_sentinel "$chain" 'a b' && echo planted || echo refused)"
expect "an unplanted chain has no baseline to pass against" \
    "sentinel=fail " "$(verdict "$(local_chain_verdicts "sentinel=missing
lmdb-files=data.mdb,
lmdb-size=10
lmdb-sample=x" "sentinel=missing
lmdb-files=data.mdb,
lmdb-size=10
lmdb-sample=x" | head -n1)")"

sudo() {
    [ "$1" = -n ] && shift
    "$@"
}
cp() {
    local args=() arg
    for arg in "$@"; do args+=("${arg/--reflink=always/--reflink=auto}"); done
    command cp "${args[@]}"
}
rx() { bash -c "$1"; }
quote_arg() { printf '%q' "$1"; }
export -f sudo cp
# shellcheck source=tests/integration/lib/live-state-support.sh
source "$ROOT/tests/integration/lib/live-state-support.sh"

make_chain "$chain"
expect "a forced corruption is restored to the exact pre-upgrade chain directory" \
    "rollback=pass" "$(local_chain_rollback_proof "$chain")"
expect "...and the restored directory still has its sentinel and data" \
    "ok" "$([ -f "$chain/$LOCAL_CHAIN_SENTINEL" ] && [ -s "$chain/lmdb/data.mdb" ] && echo ok || echo lost)"
expect "no snapshot is left beside the chain directory" "0" "$(find "$td" -maxdepth 1 -name '.pithead-live-*' | wc -l | tr -d ' ')"

make_chain "$chain"
restore_state_snapshots() { return 0; }
expect "a rollback that restores nothing is reported as failed" \
    "rollback=fail" "$(local_chain_rollback_proof "$chain")"
unset -f restore_state_snapshots
# shellcheck source=tests/integration/lib/live-state-support.sh
source "$ROOT/tests/integration/lib/live-state-support.sh"

capture_state_snapshots() { return 1; }
make_chain "$chain"
expect "a snapshot that cannot be taken is reported as failed" \
    "rollback=fail" "$(local_chain_rollback_proof "$chain")"
unset -f capture_state_snapshots

# shellcheck source=tests/os/image-upgrade-local-chain-leg.sh
source "$HERE/image-upgrade-local-chain-leg.sh"
ok() { printf 'OK %s\n' "$1" >>"$td/rows"; }
bad() { printf 'BAD %s\n' "$1" >>"$td/rows"; }
info() { :; }
it_skip_leg() { printf 'SKIP %s | %s | %s\n' "$1" "$2" "$3" >>"$td/rows"; }
unset -f cp sudo

: >"$td/rows"
(unset PITHEAD_OS_LOCAL_CHAIN_ROOT && image_upgrade_local_chain_skip_unset && image_upgrade_local_chain_leg)
expect "an unset key is one counted by-design skip naming the issue" \
    "SKIP local chain continuity across the image upgrade (#2225) | PITHEAD_OS_LOCAL_CHAIN_ROOT is not set on this bench; the prepared copy-on-write chain root does not exist here | by-design" "$(cat "$td/rows")"

: >"$td/rows"
(PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/missing" image_upgrade_local_chain_skip_unset)
expect "a set key records no skip" "0" "$(wc -l <"$td/rows" | tr -d ' ')"
(PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/missing" image_upgrade_local_chain_leg)
expect "a set key with no usable root fails loudly, never skips" \
    "BAD" "$(cut -d' ' -f1 "$td/rows")"

mkdir -p "$td/root/copies"
: >"$td/root/chain.img"
expect "a root with chain.img and a copies directory is usable" "usable" \
    "$(PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/root" _local_chain_root_usable && echo usable || echo refused)"
ln -s "$td/root/chain.img" "$td/root/link.img"
mv "$td/root/chain.img" "$td/root/real.img" && ln -s "$td/root/real.img" "$td/root/chain.img"
expect "a symlinked chain.img is refused" "refused" \
    "$(PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/root" _local_chain_root_usable && echo usable || echo refused)"
expect "a relative root is refused" "refused" \
    "$(PITHEAD_OS_LOCAL_CHAIN_ROOT="root" _local_chain_root_usable && echo usable || echo refused)"

_ssh() { printf '%s\n' "$GUEST_PAYLOAD"; }
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass\nrollback=pass'
expect "a complete guest result is accepted" "4" "$(_local_chain_read_results | wc -l | tr -d ' ')"
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass'
expect "a result missing the rollback verdict is refused" "refused" "$(_local_chain_read_results >/dev/null && echo accepted || echo refused)"
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass\nrollback=pass\nsecret=pass'
expect "a result with an unknown field is refused" "refused" "$(_local_chain_read_results >/dev/null && echo accepted || echo refused)"
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass\nrollback=maybe'
expect "a result with an unknown verdict is refused" "refused" "$(_local_chain_read_results >/dev/null && echo accepted || echo refused)"

: >"$td/rows"
_local_chain_report $'sentinel=pass\nlmdb=pass\nresync=fail\nrollback=pass'
expect "each verdict becomes one row citing the issue, a failed one is bad" \
    "OK:OK:BAD:OK" "$(cut -d' ' -f1 "$td/rows" | tr '\n' : | sed 's/:$//')"
expect "the rows name sentinel, LMDB, resync and rollback" "4" \
    "$(grep -c -e sentinel -e LMDB -e resync -e 'rollback net' "$td/rows")"

run_leg() {
    rm -rf "$td/legroot" && mkdir -p "$td/legroot/copies"
    head -c 4096 /dev/urandom >"$td/legroot/chain.img"
    : >"$td/rows"
    if [ -n "${PRESEED:-}" ]; then
        : >"$td/legroot/copies/gate-stale.img" && touch -d '2 days ago' "$td/legroot/copies/gate-stale.img"
        : >"$td/legroot/copies/gate-fresh.img"
        : >"$td/legroot/copies/keep-old.img" && touch -d '2 days ago' "$td/legroot/copies/keep-old.img"
        ln -s "$td/legroot/chain.img" "$td/legroot/copies/gate-link.img"
    fi
    (
        export PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/legroot"
        HOST_SCRATCH="$td/scratch" VM=vm IMAGE=img KEY=k
        git() { printf '%s\n' 0123456789abcdef0123456789abcdef01234567; }
        cp() { command cp "${@/--reflink=always/--reflink=auto}"; }
        _vm_boot_disk() { :; }
        _wait_ssh() { :; }
        _local_chain_attach() { [ -s "$1" ]; }
        _local_chain_detach() { return "$DETACH_RC"; }
        _image_upgrade_stage_guest() { :; }
        _local_chain_stage_guest() { :; }
        _image_upgrade_clear_guest_inputs() { :; }
        os_redact_addr_lines() { cat; }
        _image_upgrade_read_guest_failure() { printf 'stage=local-chain-after exit=1\n'; }
        _ssh() {
            [ "$MUTATE_SOURCE" = 0 ] || printf 'tampered' >>"$td/legroot/chain.img"
            return "${GUEST_RC:-0}"
        }
        _local_chain_read_results() { printf '%s\n' "$GUEST_PAYLOAD"; }
        image_upgrade_local_chain_leg
    ) >/dev/null 2>&1 || true
}
rows_summary() { cut -d' ' -f1 "$td/rows" | tr '\n' : | sed 's/:$//'; }
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass\nrollback=pass'
MUTATE_SOURCE=0 DETACH_RC=0 run_leg
expect "a clean run leaves one clone row, the source row and four verdict rows, all ok" "OK:OK:OK:OK:OK:OK" "$(rows_summary)"
expect "the clone is removed from the root's copies directory" "0" "$(find "$td/legroot/copies" -type f | wc -l | tr -d ' ')"
PRESEED=1 MUTATE_SOURCE=0 DETACH_RC=0 run_leg
expect "a start-of-leg sweep removes only stale gate clones" "gate-fresh.img gate-link.img keep-old.img" \
    "$(ls "$td/legroot/copies" | tr '\n' ' ' | sed 's/ $//')"
MUTATE_SOURCE=1 DETACH_RC=0 run_leg
expect "a gate that writes the source root fails its source row" "OK:BAD:OK:OK:OK:OK" "$(rows_summary)"
MUTATE_SOURCE=0 DETACH_RC=1 run_leg
expect "a clone that cannot be detached is a failed row" "OK:BAD:OK:OK:OK:OK:OK" "$(rows_summary)"
GUEST_PAYLOAD=$'sentinel=pass\nlmdb=pass\nresync=pass\nrollback=fail'
MUTATE_SOURCE=0 DETACH_RC=0 run_leg
expect "a failed rollback verdict is a failed row" "OK:OK:OK:OK:OK:BAD" "$(rows_summary)"

GUEST_RC=1 MUTATE_SOURCE=0 DETACH_RC=0 GUEST_PAYLOAD='' run_leg
expect "a guest failure names its stage in the failed row" "1" "$(grep -c 'stage=local-chain-after exit=1' "$td/rows")"
unset GUEST_RC

eval "$(sed -n '/^cleanup() {$/,/^}$/p' "$HERE/lib/core.sh")"
abort_run() {
    rm -rf "$td/legroot" && mkdir -p "$td/legroot/copies"
    head -c 4096 /dev/urandom >"$td/legroot/chain.img"
    : >"$td/order"
    (
        export PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/legroot"
        HOST_SCRATCH="$td/scratch" VM=vm IMAGE=img KEY=k
        export KEEP="$1" FAIL=0 DISK="$td/disk" SERIAL="$td/serial" SSH_ERR="$td/sshe"
        git() { printf '%s\n' 0123456789abcdef0123456789abcdef01234567; }
        cp() { command cp "${@/--reflink=always/--reflink=auto}"; }
        package_appliance_cleanup() { :; }
        info() { printf 'info %s\n' "$1" >>"$td/order"; }
        vm_destroy() { [ ! -f "$LOCAL_CHAIN_COPY" ] || echo clone-present-at-vm-destroy >>"$td/order"; }
        _vm_boot_disk() { exit 1; }
        trap cleanup EXIT
        image_upgrade_local_chain_leg
    ) >/dev/null 2>&1 || true
}
abort_run 0
expect "a boot step that exits leaves no clone behind" "0" "$(find "$td/legroot/copies" -type f | wc -l | tr -d ' ')"
expect "the EXIT cleanup removes the clone only after the VM is destroyed" "clone-present-at-vm-destroy" "$(grep -v '^info' "$td/order")"
abort_run 1
expect "a --keep run keeps the clone its VM still references" "1" "$(find "$td/legroot/copies" -type f | wc -l | tr -d ' ')"
expect "a --keep run names the clone it left" "1" "$(grep -c "^info left VM 'vm', .* and $td/legroot/copies/gate-" "$td/order")"
expect "a root path outside the safe character set is refused" "refused" \
    "$(mkdir -p "$td/ro ot/copies" && : >"$td/ro ot/chain.img" && PITHEAD_OS_LOCAL_CHAIN_ROOT="$td/ro ot" _local_chain_root_usable && echo usable || echo refused)"

eval "$(sed -n '/^run_image_upgrade_chain_probe() {$/,/^}$/p' "$ROOT/tests/integration/lib/live-gates.sh")"
it_fail() { printf 'FAIL %s\n' "$1" >>"$td/probe"; }
: >"$td/probe"
IMAGE_UPGRADE_CHAIN_PROBE="" run_image_upgrade_chain_probe
expect "an unset chain probe runs nothing and fails nothing" "0" "$(wc -l <"$td/probe" | tr -d ' ')"
IMAGE_UPGRADE_CHAIN_PROBE="echo ran >$td/probe-ran" run_image_upgrade_chain_probe
expect "a set chain probe is executed" "ran" "$(cat "$td/probe-ran")"
expect "a passing chain probe fails nothing" "0" "$(wc -l <"$td/probe" | tr -d ' ')"
IMAGE_UPGRADE_CHAIN_PROBE="false" run_image_upgrade_chain_probe
expect "a failing chain probe is a failed row" "1" "$(wc -l <"$td/probe" | tr -d ' ')"

[ "$fails" -eq 0 ] || exit 1
echo "selftest-local-chain-continuity: PASS"
