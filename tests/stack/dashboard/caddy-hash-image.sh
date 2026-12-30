# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${V:?}"

echo "== unit: caddy_hash_password_b64 runs only a built or verified caddy image =="
mkdir -p "$V/hash-bin" "$V/hash-rel"
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >>"$HASH_LOG"' \
    'case "$1" in info | image | pull) exit 0 ;; build) [ "$HASH_BUILD_RC" = 0 ] && echo sha256:built; exit "$HASH_BUILD_RC" ;; compose) exit 1 ;; esac' \
    'case "$*" in *sigstore/cosign*) exit "$HASH_VERIFY_RC" ;; *hash-password*) echo x ;; esac' >"$V/hash-bin/docker"
chmod +x "$V/hash-bin/docker"
hash_try() {
    local dir="$1" log="$2"
    : >"$log"
    HASH_LOG="$log" HASH_BUILD_RC="${HASH_BUILD_RC:-0}" HASH_VERIFY_RC="${HASH_VERIFY_RC:-0}" STACK_VERSION=v9.9.9 \
        PATH="$V/hash-bin:$PATH" run_sourced "$dir" caddy_hash_password_b64 pw 2>/dev/null
}
hash_out=$(hash_try "$V" "$V/hash.log")
assert_eq "a source checkout builds caddy without the compose stack and hashes with that image ID" "$(cat "$V/hash.log")" \
    "$(printf '%s\n' 'build -q -t ghcr.io/p2pool-starter-stack/pithead-caddy:v9.9.9 build/caddy' 'run --rm -i --log-driver none sha256:built caddy hash-password')"
assert_eq "the hash comes from the built caddy image" "$hash_out" "$(printf x | openssl base64 -A)"
hash_rc=0
HASH_BUILD_RC=1 hash_try "$V" "$V/hash-fail.log" >/dev/null || hash_rc=$?
assert_eq "a failed caddy build refuses to hash" "$hash_rc" "1"
assert_not_contains "a failed caddy build never receives the password" "$(cat "$V/hash-fail.log")" "hash-password"
hash_dg="sha256:$(printf 'a%.0s' {1..64})"
printf '    image: ${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-caddy:${STACK_VERSION:-dev}@%s\n' "$hash_dg" >"$V/hash-rel/docker-compose.yml"
hash_try "$V/hash-rel" "$V/hash-rel.log" >/dev/null
assert_eq "a release install without a key hashes with the digest-pinned caddy image" "$(cat "$V/hash-rel.log")" \
    "run --rm -i --log-driver none ghcr.io/p2pool-starter-stack/pithead-caddy:v9.9.9@$hash_dg caddy hash-password"
: >"$V/hash-rel/cosign.pub"
hash_try "$V/hash-rel" "$V/hash-signed.log" >/dev/null
assert_contains "a signed release verifies the pinned caddy digest first" "$(head -n -1 "$V/hash-signed.log")" \
    "verify --key cosign.pub --private-infrastructure ghcr.io/p2pool-starter-stack/pithead-caddy@$hash_dg"
assert_contains "a verified release hashes with that digest" "$(tail -n 1 "$V/hash-signed.log")" "pithead-caddy:v9.9.9@$hash_dg caddy hash-password"
hash_rc=0
HASH_VERIFY_RC=1 hash_try "$V/hash-rel" "$V/hash-bad.log" >/dev/null || hash_rc=$?
assert_eq "a failed signature refuses to hash" "$hash_rc" "1"
assert_not_contains "a failed signature never receives the password" "$(cat "$V/hash-bad.log")" "hash-password"
printf '    image: ${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-caddy:${STACK_VERSION:-dev}\n' >"$V/hash-rel/docker-compose.yml"
hash_rc=0
hash_try "$V/hash-rel" "$V/hash-unpinned.log" >/dev/null || hash_rc=$?
assert_eq "a release install with no caddy digest refuses to hash" "$hash_rc" "1"
assert_eq "an unpinned caddy image is never run" "$(cat "$V/hash-unpinned.log")" ""
