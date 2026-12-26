# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

: "${ROOT:?}" "${SANDBOX:?}"

echo "== unit: os/rauc/loop-wait.sh — the partition wait demands block devices and polls its budget =="
# The negative half of the contract — all a non-root tier can prove: absent nodes and
# regular-file impostors both exhaust the poll and return 1. sleep/udevadm are function-stubbed
# so the 25-poll budget runs instantly. The positive half (real nodes appearing) runs for real
# on every image build — mkimage.sh and verify-image.sh both call this.
LW="$SANDBOX/loop-wait"
mkdir -p "$LW"
lw_run() { # $1 device path
    (
        # shellcheck disable=SC1091  # path is dynamic by design
        source "$ROOT/os/rauc/loop-wait.sh"
        udevadm() { :; }
        sleep() { echo x >>"$LW/sleeps"; }
        wait_loop_partitions "$1"
    )
}
: >"$LW/sleeps"
lw_run "$LW/loop0"
assert_rc "nodes that never appear -> rc 1" "$?" "1"
assert_eq "the wait polls its full 25-try budget, not a single-shot check" "$(wc -l <"$LW/sleeps" | tr -d ' ')" "25"
touch "$LW/loop0p1" "$LW/loop0p2"
lw_run "$LW/loop0"
assert_rc "regular files at p1/p2 do not satisfy the wait — block devices required" "$?" "1"
