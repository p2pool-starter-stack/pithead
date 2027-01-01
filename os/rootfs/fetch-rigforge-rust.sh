#!/bin/sh
set -eu

tree=${1:?usage: fetch-rigforge-rust.sh TREE_DIR TARGET_DIR}
target=${2:?usage: fetch-rigforge-rust.sh TREE_DIR TARGET_DIR}
api_base=${RIGFORGE_RELEASE_API_BASE:-https://api.github.com/repos/p2pool-starter-stack/rigforge/releases/tags}
download_base=${RIGFORGE_RELEASE_DOWNLOAD_BASE:-https://github.com/p2pool-starter-stack/rigforge/releases/download}
triple=${RIGFORGE_RUST_TRIPLE:-x86_64-unknown-linux-musl}

version=$(tr -d ' \t\r\n' <"$tree/VERSION")
ref=$(sed -n 's/^ref=\([^ ]*\).*/\1/p' "$tree/RIGFORGE_REF" 2>/dev/null || true)
tag="v$version"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

code=$(curl -sS --retry 3 -o "$scratch/release.json" -w '%{http_code}' "$api_base/$tag") || {
    echo "rigforge rust: release listing for $tag could not be fetched" >&2
    exit 1
}
case "$code" in
404)
    echo "rigforge rust: skip: no release $tag"
    exit 0
    ;;
200 | 000) ;;
*)
    echo "rigforge rust: release listing for $tag returned HTTP $code" >&2
    exit 1
    ;;
esac

asset=$(grep -o '"name": *"[^"]*"' "$scratch/release.json" | sed 's/.*: *"\(.*\)"/\1/' | grep -F "$triple" | grep -E '^[A-Za-z0-9._-]+$' | grep -Ev '(SHA256SUMS|\.(sha256|sig|asc|pem|tar\.gz|tgz|tar\.xz|zip))$' | head -n 1 || true)
if [ -z "$asset" ]; then
    echo "rigforge rust: skip: release $tag has no $triple asset"
    exit 0
fi

curl -fsSL --proto-redir =https --retry 3 -o "$scratch/SHA256SUMS" "$download_base/$tag/SHA256SUMS" || {
    echo "rigforge rust: SHA256SUMS for $tag could not be fetched" >&2
    exit 1
}
curl -fsSL --proto-redir =https --retry 3 -o "$scratch/$asset" "$download_base/$tag/$asset" || {
    echo "rigforge rust: asset $asset could not be fetched" >&2
    exit 1
}

expected=$(awk -v f="$asset" '{ n = $2; sub(/^\*/, "", n); if (n == f) { print $1; exit } }' "$scratch/SHA256SUMS")
if [ -z "$expected" ]; then
    echo "rigforge rust: $asset is not listed in the $tag SHA256SUMS" >&2
    exit 1
fi
actual=$(sha256sum "$scratch/$asset" | awk '{print $1}')
if [ "$expected" != "$actual" ]; then
    echo "rigforge rust: checksum mismatch for $asset: SHA256SUMS has $expected, download is $actual" >&2
    exit 1
fi

mkdir -p "$target"
install -m 0755 "$scratch/$asset" "$target/rigforge"
printf '%s\n' "$actual" >"$target/.sha256"
printf 'ref=%s version=%s asset=%s sha256=%s\n' "$ref" "$version" "$asset" "$actual" >"$target/.stamp"
chmod 0644 "$target/.sha256" "$target/.stamp"
echo "rigforge rust: baked $asset for $tag ($actual)"
