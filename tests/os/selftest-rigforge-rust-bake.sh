#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/os/rootfs/fetch-rigforge-rust.sh"
T=$(mktemp -d "${TMPDIR:?}/rigforge-rust-bake.XXXXXX")
trap 'rm -rf "$T"' EXIT
ref=8f06cb8df791f3cb16d47bbee85fde92103cbe0b
asset=rigforge-1.19.0-x86_64-unknown-linux-musl
fail() {
    echo "FAIL: $*" >&2
    exit 1
}

tree="$T/tree"
mkdir -p "$tree"
printf '1.19.0\n' >"$tree/VERSION"
printf 'ref=%s version=1.19.0\n' "$ref" >"$tree/RIGFORGE_REF"

mkrelease() {
    local d="$T/$1" payload="fixture binary $1"
    mkdir -p "$d/api" "$d/dl/v1.19.0"
    if [ -n "$2" ]; then
        printf '{"assets":[{"name":"rigforge-1.19.0.tar.gz"},{"name":"%s"},{"name":"SHA256SUMS"}]}\n' "$2" >"$d/api/v1.19.0"
        printf '%s' "$payload" >"$d/dl/v1.19.0/$2"
    else
        printf '{"assets":[{"name":"rigforge-1.19.0.tar.gz"},{"name":"SHA256SUMS"}]}\n' >"$d/api/v1.19.0"
    fi
    printf 'x' >"$d/dl/v1.19.0/rigforge-1.19.0.tar.gz"
    {
        printf '%s  rigforge-1.19.0.tar.gz\n' "$(sha256sum "$d/dl/v1.19.0/rigforge-1.19.0.tar.gz" | cut -d' ' -f1)"
        case "$3" in
        good) printf '%s  %s\n' "$(printf '%s' "$payload" | sha256sum | cut -d' ' -f1)" "$2" ;;
        bad) printf '%064d  %s\n' 0 "$2" ;;
        missing) ;;
        esac
    } >"$d/dl/v1.19.0/SHA256SUMS"
}
run() {
    RIGFORGE_RELEASE_API_BASE="file://$T/$1/api" RIGFORGE_RELEASE_DOWNLOAD_BASE="file://$T/$1/dl" \
        sh "$SCRIPT" "$tree" "$2" 2>&1
}

mkrelease good "$asset" good
out=$(run good "$T/out-good") || fail "good asset: exit $?: $out"
[ -x "$T/out-good/rigforge" ] || fail "good asset: binary not installed"
[ "$(stat -c %a "$T/out-good/rigforge")" = 755 ] || fail "good asset: binary is not mode 0755"
want=$(printf 'fixture binary good' | sha256sum | cut -d' ' -f1)
[ "$(cat "$T/out-good/.sha256")" = "$want" ] || fail "good asset: .sha256 does not record the digest"
[ "$(cat "$T/out-good/.stamp")" = "ref=$ref version=1.19.0 asset=$asset sha256=$want" ] || fail "good asset: stamp is $(cat "$T/out-good/.stamp")"

mkrelease archive "$asset.tar.gz" good
out=$(run archive "$T/out-archive") || fail "archive-only release: exit $?: $out"
case "$out" in *"skip:"*) ;; *) fail "archive-only release: no skip line: $out" ;; esac
[ ! -e "$T/out-archive" ] || fail "archive-only release: something was installed"

mkrelease absent "" good
out=$(run absent "$T/out-absent") || fail "absent asset: exit $?: $out"
case "$out" in *"skip: release v1.19.0 has no x86_64-unknown-linux-musl asset"*) ;; *) fail "absent asset: no skip line: $out" ;; esac
[ ! -e "$T/out-absent" ] || fail "absent asset: something was installed"

mkdir -p "$T/norelease/api"
out=$(RIGFORGE_RELEASE_API_BASE="file://$T/norelease/api" RIGFORGE_RELEASE_DOWNLOAD_BASE="file://$T/norelease/dl" sh "$SCRIPT" "$tree" "$T/out-norelease" 2>&1) && fail "unreachable listing must fail: $out"
[ ! -e "$T/out-norelease" ] || fail "unreachable listing: something was installed"

mkrelease bad "$asset" bad
if out=$(run bad "$T/out-bad"); then fail "checksum mismatch exited 0: $out"; fi
case "$out" in *"checksum mismatch"*) ;; *) fail "checksum mismatch not named: $out" ;; esac
[ ! -e "$T/out-bad" ] || fail "checksum mismatch: something was installed"

mkrelease missing "$asset" missing
if out=$(run missing "$T/out-missing"); then fail "asset missing from SHA256SUMS exited 0: $out"; fi
case "$out" in *"not listed"*) ;; *) fail "missing SHA256SUMS line not named: $out" ;; esac
[ ! -e "$T/out-missing" ] || fail "missing SHA256SUMS line: something was installed"

source "$ROOT/tests/os/verify-image.sh"
img="$T/img"
mkdir -p "$img/opt/rigforge"
cp "$tree/VERSION" "$img/opt/rigforge/VERSION"
rigforge_rust_seed_ok "$img" || fail "verify-image: no seed must pass"
mkdir -p "$img/opt/rigforge/prebuilt"
cp -a "$T/out-good" "$img/opt/rigforge/prebuilt/rust"
rigforge_rust_seed_ok "$img" || fail "verify-image: a verified seed must pass"
printf 'tampered' >"$img/opt/rigforge/prebuilt/rust/rigforge"
if rigforge_rust_seed_ok "$img"; then fail "verify-image: a seed that disagrees with its sha256 passed"; fi
cp "$T/out-good/rigforge" "$img/opt/rigforge/prebuilt/rust/rigforge"
printf '1.20.0\n' >"$img/opt/rigforge/VERSION"
if rigforge_rust_seed_ok "$img"; then fail "verify-image: a seed for another tree version passed"; fi

echo "PASS: rigforge rust bake"
