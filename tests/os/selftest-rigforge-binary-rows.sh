#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export OS_RUN_SUITE=1
source "$HERE/phases/rigforge-binary.sh" || exit $?
td="$(mktemp -d)" && trap 'rm -rf "$td"' EXIT
fx_inst="absent" fx_rc=0 fx_baked="absent"
ok() { printf 'ok %s\n' "$1" >>"$td/log"; }
bad() { printf 'bad %s\n' "$1" >>"$td/log"; }
_ssh() {
    case "$1" in
    *'--version') echo 'rigforge 1.19.0' ;;
    *'/opt/rigforge/bin/'*) printf '%s\n' "$fx_baked" ;;
    *'/data/rigforge/bin/'*) printf '%s\n' "$fx_inst" ;;
    'cat /opt/rigforge/RIGFORGE_REF') echo 'ref=abc version=1.18.1' ;;
    'RIGFORGE_IMPL=rust /data/rigforge/rigforge.sh version'*) printf '1.19.0\nrc=%s\n' "$fx_rc" ;;
    *) return 1 ;;
    esac
}
_rig_rust_row
grep -Fq 'ok RigForge Rust implementation did not run: no binary installed' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_inst="aa11 rigforge-v1.19.0-x86_64-unknown-linux-musl"
_rig_rust_row
grep -Fq 'ok RigForge ran with RIGFORGE_IMPL=rust on the installed binary (version: rigforge 1.19.0' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_rc=3
_rig_rust_row
grep -Fq 'bad RigForge with RIGFORGE_IMPL=rust failed' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_inst=""
_rig_rust_row
grep -Fq 'bad could not read the installed RigForge binary state' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_inst="absent"
_image_upgrade_rigforge_binary_row
grep -Fq 'ok the booted candidate image' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_inst="aa11 rigforge-v1.19.0-x86_64-unknown-linux-musl"
_image_upgrade_rigforge_binary_row
grep -Fq 'bad the booted candidate image' "$td/log" || {
    echo "rigforge-binary-rows self-test failed at line $LINENO" >&2
    exit 1
}
: >"$td/log" && fx_inst="aa11 rigforge-v1.19.0-x86_64-unknown-linux-musl" fx_baked="aa11 rigforge-v1.19.0-x86_64-unknown-linux-musl"
_image_upgrade_rigforge_binary_row
grep -Fq 'ok the booted candidate image' "$td/log" || {
    echo "rigforge-binary-rows self-test: equal present states not accepted" >&2
    exit 1
}
mkdir -p "$td/root/bin"
printf 'x' >"$td/root/bin/rigforge-v1.0.0-x86_64-unknown-linux-musl"
_ssh() { sh -c "$1"; }
[ "$(_rigforge_binary_state "$td/root")" = "$(printf x | sha256sum | cut -d' ' -f1) rigforge-v1.0.0-x86_64-unknown-linux-musl" ] || {
    echo "rigforge-binary-rows self-test: real state read failed" >&2
    exit 1
}
[ "$(_rigforge_binary_state "$td/none")" = "absent" ] || {
    echo "rigforge-binary-rows self-test: absent state read failed" >&2
    exit 1
}
echo "rigforge-binary-rows self-test: PASS"
