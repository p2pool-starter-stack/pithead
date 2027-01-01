# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: release verification against an unreachable registry =="
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": net/http: TLS handshake timeout' \
    PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "stalled TLS handshake -> registry unreachable (#5032)" "$?" "76"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": context deadline exceeded (Client.Timeout exceeded while awaiting headers)' \
    PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "registry answering no headers -> registry unreachable (#5032)" "$?" "76"

for planted_status in 'dial tcp: lookup reg.invalid: no such host' 'manifest unknown'; do
    out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 COSIGN_STDERR="Error: \\033[2J $planted_status" \
        PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
    assert_not_contains "registry text cannot smuggle a terminal escape into the refusal (#5032)" "$out" $'\033[2J'
done

mkdir -p "$VRI/nopull"
cat >"$VRI/nopull/docker" <<'EOF'
#!/usr/bin/env bash
case "$1" in
info) exit 0 ;;
pull)
    echo "$PULL_STDERR" >&2
    exit 1
    ;;
*) exit 1 ;;
esac
EOF
chmod +x "$VRI/nopull/docker"
out="$(PATH="$VRI/nopull:/usr/bin:/bin" PULL_STDERR='Error: Get "https://reg.invalid/v2/": dial tcp: lookup reg.invalid: no such host' \
    PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "uncached verifier with no network -> registry unreachable (#5032)" "$?" "76"
assert_not_contains "uncached verifier with no network is not called a key mismatch (#5032)" "$out" "does not match the release key"
out="$(PATH="$VRI/nopull:/usr/bin:/bin" PULL_STDERR='Error: manifest unknown' \
    PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "verifier pull refused by the registry -> ordinary failure (#5032)" "$?" "1"
