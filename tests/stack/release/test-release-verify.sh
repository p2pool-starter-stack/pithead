# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Release-VERIFY domain (#1105 Phase 1): the install side of signing — verify_release_images'
# fail-closed image-verification gate, and cosign_container_path's host-to-container path mapping.
# Split from test-release-signing.sh, which keeps the producer side (what a cut signs and what it
# refuses to publish): the two are exercised by different fixtures and neither needs the other's.
# Sourced by tests/stack/run.sh after lib.sh. (The #291 firewall-ordering assertions trailing
# cosign_container_path are not here — tor/network, not signing, the documented map trap; they live
# in test-tor-network.sh.)
echo "== black-box: verify_release_images fail-closed gate (#376) =="
# The verification decision itself, against a fake docker on a PINNED PATH ($VRI/bin:/usr/bin:/bin
# — coreutils stay, so the host can never decide the outcome). Since #1072 the verifier is a
# container, so the stub is `docker`, not `cosign`: it answers the availability probe, pretends the
# pinned image is already present, and logs the cosign argv that follows the image ref — which keeps
# every assertion below reading exactly as it did when cosign was a host binary. A release install
# is a dir without dashboard/Dockerfile.
VRI="$SANDBOX/verify376"
write_fake_docker "$VRI/bin"
write_unreachable_docker "$VRI/nodocker"

# A deterministic 64-hex digest per image, and a digest-pinned compose (#461) so verify has the same
# @sha256 bytes to check that a release install's compose would pull (#451). TOR_DG is what the tor
# assertions expect the tor image to be verified/failed against.
hex64() { printf "$1%.0s" $(seq 1 64); }
TOR_DG="sha256:$(hex64 1)"
write_pinned_compose() { # $1=dir  — one image: line per first-party suffix, each pinned by @sha256
    local d="$1" n=1 suffix
    : >"$d/docker-compose.yml"
    for suffix in tor monero p2pool xmrig-proxy dashboard; do
        printf '    image: ${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-%s:${STACK_VERSION:-dev}@sha256:%s\n' \
            "$suffix" "$(hex64 "$n")" >>"$d/docker-compose.yml"
        n=$((n + 1))
    done
}
write_pinned_compose "$VRI"

# No cosign.pub (an install older than the first signed release): documented fallback — proceed,
# but say loudly that nothing was verified.
out="$(PATH="$VRI/bin:/usr/bin:/bin" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "no pubkey -> pull proceeds (documented fallback)" "$?" "0"
assert_contains "no pubkey -> loud NOT-verified warning" "$out" "NOT be signature-verified"

# cosign.pub present but the verifier cannot run (docker daemon unreachable): FAIL CLOSED — an
# unavailable verifier must not silently disable verification.
printf 'fake release public key' >"$VRI/cosign.pub"
out="$(PATH="$VRI/nodocker:/usr/bin:/bin" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "pubkey without a runnable verifier -> pull aborts" "$?" "1"
assert_contains "verifier-missing abort names docker, not a host cosign" "$out" "docker is not available"

# Valid signatures (fake cosign exits 0): all 5 images verified with the committed key, no Rekor
# (--private-infrastructure), against the EXACT @sha256 digest compose pins and pulls (#451 — bound
# to the same bytes, not the mutable tag).
: >"$VRI/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_LOG="$VRI/cosign.log" PITHEAD_REGISTRY="" \
    STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "valid signatures -> pull proceeds" "$?" "0"
assert_eq "all 5 first-party images verified" "$(grep -c '^\[cosign\] verify ' "$VRI/cosign.log")" "5"
assert_contains "verify binds to the pinned digest, not the tag (#451)" \
    "$(cat "$VRI/cosign.log")" "verify --key cosign.pub --private-infrastructure ghcr.io/p2pool-starter-stack/pithead-tor@$TOR_DG"
assert_not_contains "verify never resolves the mutable tag (#451)" "$(cat "$VRI/cosign.log")" "pithead-tor:v9.9.9"
assert_not_contains "release verification never permits HTTP" "$(cat "$VRI/cosign.log")" "--allow-http-registry"

# A debug appliance carries the test registry CA beside the verifier key, and cosign runs in a
# container — so the flag names that CA at its path inside the install-dir mount cosign_run already
# makes. Without the flag cosign falls back to HTTP against the TLS registry even though podman
# itself trusts the same CA; with a second bind mount for it, cosign_run stops being ONE mount for
# no gain. Both halves are asserted, so neither can regress silently.
printf 'test registry CA\n' >"$VRI/cosign.registry-ca.crt"
: >"$VRI/cosign.log"
: >"$VRI/docker.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_LOG="$VRI/cosign.log" COSIGN_DOCKER_LOG="$VRI/docker.log" \
    PITHEAD_REGISTRY="ghcr.io/test" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "debug-registry CA lets all signatures verify" "$?" "0"
assert_contains "cosign receives the debug-registry CA, named inside the install-dir mount" "$(cat "$VRI/cosign.log")" \
    "verify --key cosign.pub --private-infrastructure --registry-cacert cosign.registry-ca.crt ghcr.io/test/pithead-tor@$TOR_DG"
assert_not_contains "TLS debug verification never permits HTTP" "$(cat "$VRI/cosign.log")" "--allow-http-registry"
assert_contains "the CA rides the install-dir mount cosign_run already had" "$(cat "$VRI/docker.log")" "-v $VRI:/w:ro"
assert_not_contains "no second bind mount is added for the CA" "$(cat "$VRI/docker.log")" ":/registry-ca.crt:"
assert_contains "the verifier fetches no trust root it does not use" "$(cat "$VRI/docker.log")" \
    "-e SIGSTORE_CT_LOG_PUBLIC_KEY_FILE=/dev/null "
rm -f "$VRI/cosign.registry-ca.crt"

# Without a CA, the existing debug-build route configures podman for the registry's HTTP endpoint.
# Cosign must opt into HTTP on that route only; otherwise the alternate key is present but unusable.
printf 'debug\n' >"$VRI/pithead-variant"
: >"$VRI/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_LOG="$VRI/cosign.log" \
    PITHEAD_REGISTRY="debug.invalid:5000" PITHEAD_VARIANT_FILE="$VRI/pithead-variant" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "HTTP debug-registry signatures verify" "$?" "0"
assert_contains "no-CA debug verification permits HTTP" "$(cat "$VRI/cosign.log")" \
    "verify --key cosign.pub --private-infrastructure --allow-http-registry debug.invalid:5000/pithead-tor@$TOR_DG"
assert_not_contains "HTTP debug verification never invents a CA" "$(cat "$VRI/cosign.log")" "--registry-cacert"

: >"$VRI/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_LOG="$VRI/cosign.log" \
    PITHEAD_REGISTRY="custom.invalid:5000" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "custom release registry signatures verify over TLS" "$?" "0"
assert_not_contains "custom release registry never permits HTTP" "$(cat "$VRI/cosign.log")" "--allow-http-registry"

# A signature that does not verify (fake cosign exits 1): FAIL CLOSED. This is the red test for the
# whole feature — bypass or soften the verification and it goes green-to-broken.
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 \
    PITHEAD_REGISTRY="ghcr.io/test" STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "bad signature -> pull aborts (fail closed)" "$?" "1"
assert_contains "bad-signature abort names the pinned image" "$out" "Signature verification FAILED for ghcr.io/test/pithead-tor@$TOR_DG"

# An unreachable registry also makes cosign exit 1 (#2735, job 1227): still fail closed, but say the
# registry was unreachable instead of blaming the release key.
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": dial tcp 192.0.2.1:443: connect: no route to host' \
    PITHEAD_REGISTRY="ghcr.io/test" STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "unreachable registry -> pull aborts (fail closed)" "$?" "1"
assert_contains "unreachable registry is named as such" "$out" "could not complete for ghcr.io/test/pithead-tor@$TOR_DG — cosign reports a network error"
assert_not_contains "unreachable registry is not called a key mismatch" "$out" "does not match the release key"

out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 \
    COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": read tcp 192.0.2.1:443: read: connection reset by peer' \
    PITHEAD_REGISTRY="ghcr.io/test" STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "read-reset registry -> pull aborts (fail closed, #4042)" "$?" "1"
assert_contains "read-reset registry is named as a network error (#4042)" "$out" \
    "could not complete for ghcr.io/test/pithead-tor@$TOR_DG — cosign reports a network error"
assert_not_contains "read-reset registry is not called a key mismatch (#4042)" "$out" "does not match the release key"

out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 \
    COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": read tcp 192.0.2.1:443->198.51.100.7:443: read: connection timed out' \
    PITHEAD_REGISTRY="ghcr.io/test" STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "read-timeout registry -> pull aborts (fail closed, #4042)" "$?" "1"
assert_contains "read-timeout registry is named as a network error (#4042)" "$out" \
    "could not complete for ghcr.io/test/pithead-tor@$TOR_DG — cosign reports a network error"
assert_not_contains "read-timeout registry is not called a key mismatch (#4042)" "$out" "does not match the release key"

out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 \
    COSIGN_STDERR='Error: Get "https://reg.invalid/v2/": read tcp 192.0.2.1:443->198.51.100.7:443: i/o timeout' \
    PITHEAD_REGISTRY="ghcr.io/test" STACK_VERSION="v9.9.9" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "deadline read-timeout registry -> pull aborts (fail closed, #4042)" "$?" "1"
assert_contains "deadline read-timeout registry is named as a network error (#4042)" "$out" \
    "could not complete for ghcr.io/test/pithead-tor@$TOR_DG — cosign reports a network error"
assert_not_contains "deadline read-timeout registry is not called a key mismatch (#4042)" "$out" "does not match the release key"

# cosign.pub present but the compose is NOT digest-pinned (a pre-#461 or tampered bundle): FAIL
# CLOSED (#451). Without a digest there's nothing to bind verification to the pulled bytes, so the
# verify-then-pull window can't be closed — refuse rather than fall back to verifying the tag.
UNPINNED="$SANDBOX/verify451-unpinned"
mkdir -p "$UNPINNED"
printf 'fake release public key' >"$UNPINNED/cosign.pub"
printf '    image: ${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-tor:${STACK_VERSION:-dev}\n' >"$UNPINNED/docker-compose.yml"
: >"$VRI/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_LOG="$VRI/cosign.log" run_sourced "$UNPINNED" verify_release_images 2>&1)"
assert_rc "un-pinned compose + key -> pull aborts (#451)" "$?" "1"
assert_contains "un-pinned abort explains the missing digest bind" "$out" "not digest-pinned"
assert_eq "un-pinned -> cosign never asked to verify a tag" "$(cat "$VRI/cosign.log")" ""

# #557: run_sourced disables errexit (`set +e`, right after sourcing) for every test above, which
# happens to mask a real bug: the bare `sha="$(compose_pinned_digest ...)"` assignment aborts under
# pithead's own `set -Eeuo pipefail` BEFORE the crafted error() above ever runs, so a real invocation
# got a silent abort instead of the "not digest-pinned" diagnostic. Reproduce with errexit left ON —
# source directly and call the function, no run_sourced/`set +e`.
# shellcheck disable=SC1090  # dynamic source: the script under test
out557_vri="$(
    (
        cd "$UNPINNED" || exit 1
        PATH="$VRI/bin:/usr/bin:/bin"
        source "$STACK" 2>/dev/null
        verify_release_images
    ) 2>&1
)"
assert_rc "un-pinned + key, real errexit -> still aborts (#557)" "$?" "1"
assert_contains "un-pinned + key, real errexit -> crafted message still reaches the operator (#557)" \
    "$out557_vri" "not digest-pinned"

# Source checkout: locally built images are unsigned by design — skipped, silently and completely.
mkdir -p "$VRI/dashboard"
touch "$VRI/dashboard/Dockerfile"
: >"$VRI/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" COSIGN_RC=1 COSIGN_LOG="$VRI/cosign.log" run_sourced "$VRI" verify_release_images 2>&1)"
assert_rc "source checkout -> verification skipped" "$?" "0"
assert_eq "source checkout -> cosign never invoked" "$(cat "$VRI/cosign.log")" ""
rm -rf "$VRI/build"

echo "== unit: cosign_container_path maps host paths into the verifier's mount (#1072) =="
# The verifier container sees the install dir at /w, so every file argument has to be renamed into
# that mount. The refusal case is the one that matters: both callers report a cosign failure as a
# SIGNATURE failure, so a path this function got wrong would read as a tampered download and burn a
# genuine release. It must fail rather than emit a path the mount does not cover.
CCP="$SANDBOX/ccp"
mkdir -p "$CCP/data/control/staged"
touch "$CCP/cosign.pub" "$CCP/data/control/staged/.abc.tar.gz"
assert_eq "file beside pithead -> /w/<name>" \
    "$(run_sourced "$CCP" cosign_container_path "$CCP/cosign.pub")" "/w/cosign.pub"
assert_eq "staged bundle -> /w/<relative dirs>/<name>" \
    "$(run_sourced "$CCP" cosign_container_path "$CCP/data/control/staged/.abc.tar.gz")" \
    "/w/data/control/staged/.abc.tar.gz"
# The `current -> pithead-vX.Y.Z` layout: CONTROL_DIR in .env can name the same file through the
# symlink while the runner's cwd is the physical dir. Canonicalizing both sides is what makes these
# agree — a plain "${path#$PWD/}" prefix strip silently does not, and would fail closed on prod.
ln -sfn "$CCP" "$SANDBOX/ccp-current"
assert_eq "same file reached via the current symlink still resolves" \
    "$(run_sourced "$CCP" cosign_container_path "$SANDBOX/ccp-current/data/control/staged/.abc.tar.gz")" \
    "/w/data/control/staged/.abc.tar.gz"
run_sourced "$CCP" cosign_container_path "$SANDBOX/outside.txt" >/dev/null 2>&1
assert_rc "a path outside the install dir is refused, not guessed at" "$?" "1"
run_sourced "$CCP" cosign_container_path "/etc/hosts" >/dev/null 2>&1
assert_rc "an absolute path elsewhere on the box is refused" "$?" "1"

# The build side of the same gate (#1891): what the appliance BAKES so the verify above can run at
# all — the release key, the five digest pins verify binds to, and the debug-build escape. It lives
# in this fragment rather than its own because the behaviour is verify_release_images', which this
# domain owns; run.sh sits exactly on its file-budget ceiling and a new registration there would
# have to displace something that file's own position-lock comment protects.

echo "== unit: appliance image signature pins (#1891) =="
SIG="$SANDBOX/appliance-signature"
mkdir -p "$SIG/opt/pithead"
SIG_BI="$(cat "$ROOT/os/build-image.sh")"
SIG_DF="$(cat "$ROOT/os/rootfs/Dockerfile")"
assert_contains "the staged five-image compose is digest-pinned before the rootfs build" "$SIG_BI" 'pin_first_party_images os/build/stage/docker-compose.yml'
assert_contains "a synthetic-compose build (unresolvable version, by design) skips digest pinning" \
    "$SIG_BI" $'if [ "${PITHEAD_OS_SYNTHETIC_COMPOSE:-}" != 1 ]; then\n    pin_first_party_images'
assert_contains "a debug registry requires its alternate cosign public key" "$SIG_BI" 'PITHEAD_REGISTRY_COSIGN_PUB: a readable alternate public key is required'
assert_contains "a debug TLS registry bakes the CA for containerized cosign" "$SIG_BI" 'cp "$PITHEAD_REGISTRY_CA" "$stage/opt/pithead/cosign.registry-ca.crt"'
assert_contains "the Dockerfile bakes the release cosign key" "$SIG_DF" 'cosign.pub /opt/pithead/'
assert_contains "the Dockerfile ships appliance starter defaults" "$SIG_DF" 'COPY config.minimal.appliance.json /opt/pithead/config.minimal.json'
printf '%s\n' \
    'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-tor:${STACK_VERSION:-dev}' \
    'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-monero:${STACK_VERSION:-dev}' \
    'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-p2pool:${STACK_VERSION:-dev}' \
    'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-xmrig-proxy:${STACK_VERSION:-dev}' \
    'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-dashboard:${STACK_VERSION:-dev}' >"$SIG/compose.yml"
cp "$SIG/compose.yml" "$SIG/reference.yml"
printf 'image: caddy:2.11.4@sha256:%064d\n' 3 >>"$SIG/compose.yml"
printf 'image: caddy:2.11.4@sha256:%064d\n' 3 >>"$SIG/reference.yml"
MF_INDEX="sha256:$(hex64 a)"
MF_CHILD="sha256:$(hex64 b)"
# The fake stands in for `docker buildx imagetools inspect` and emits its real shape: the index
# line at column 0, the per-platform children indented under Manifests:. A child carries an
# indented Digest: of its own, so the ^ anchor and the first-match exit in pin_first_party_images
# are both load-bearing here rather than incidental.
fake_imagetools() {
    printf 'Name:      example.invalid/pithead-tor:v9.9.9\n'
    printf 'MediaType: application/vnd.oci.image.index.v1+json\n'
    printf 'Digest:    %s\n' "$MF_INDEX"
    printf '\nManifests:\n'
    printf '  Name:      example.invalid/pithead-tor:v9.9.9@%s\n' "$MF_CHILD"
    printf '  MediaType: application/vnd.oci.image.manifest.v1+json\n'
    printf '  Digest:    %s\n' "$MF_CHILD"
    printf '  Platform:  linux/amd64\n'
}
(
    export PITHEAD_BUILD_IMAGE_TEST=1
    set --
    source "$ROOT/os/build-image.sh"
    docker() { fake_imagetools; }
    pin_first_party_images "$SIG/compose.yml" example.invalid v9.9.9
)
assert_eq "all five provision pulls are immutable" "$(grep 'pithead-' "$SIG/compose.yml" | grep -c '@sha256:')" 5
# #1891, the boot-breaking one: cosign signs the manifest-LIST (index) digest — sign_images hands
# `cosign sign` exactly what release.sh's manifest_digest resolved. A multi-arch tag's per-platform
# children are not signed at all (ghcr answers 200 for the index's .sig tag and 404 for the amd64
# child's), so a resolver that pinned a child would pin bytes no signature covers and the
# fail-closed verify above would refuse on EVERY boot. Pin the index, never the child.
assert_contains "a manifest list pins the signed index digest" "$(cat "$SIG/compose.yml")" "@$MF_INDEX"
assert_not_contains "a manifest list never pins an unsigned per-platform child" "$(cat "$SIG/compose.yml")" "$MF_CHILD"

source "$ROOT/tests/os/verify-image-artifact-helpers.sh"
cp "$SIG/compose.yml" "$SIG/opt/pithead/docker-compose.yml"
compose_matches_source "$SIG" "$SIG/reference.yml"
assert_rc "the image verifier removes only first-party digest pins" "$?" 0
cp "$SIG/reference.yml" "$SIG/reference.duplicate.yml"
printf '%s\n' "$(grep 'pithead-monero:' "$SIG/reference.yml" | head -1)" >>"$SIG/reference.duplicate.yml"
cp "$SIG/compose.yml" "$SIG/opt/pithead/docker-compose.yml"
tail -1 "$SIG/reference.duplicate.yml" >>"$SIG/opt/pithead/docker-compose.yml"
compose_matches_source "$SIG" "$SIG/reference.duplicate.yml"
assert_rc "the image verifier requires every duplicate first-party reference to be pinned" "$?" 1
missing_pin_accepted=""
for suffix in tor monero p2pool xmrig-proxy dashboard; do
    sed -E "/pithead-${suffix}:/s/@sha256:[0-9a-f]{64}//" "$SIG/compose.yml" >"$SIG/opt/pithead/docker-compose.yml"
    compose_matches_source "$SIG" "$SIG/reference.yml" && missing_pin_accepted="${missing_pin_accepted}${suffix} "
done
assert_eq "the image verifier requires valid pins on all five first-party images" "$missing_pin_accepted" ""
sed -E '/pithead-tor:/s/STACK_VERSION:-dev/STACK_VERSION:-other/' "$SIG/compose.yml" >"$SIG/opt/pithead/docker-compose.yml"
compose_matches_source "$SIG" "$SIG/reference.yml"
assert_rc "the image verifier refuses a changed source tag despite a digest" "$?" 1

# Exercise the production invocation, not a copy of its override expression. The test seam
# loads the real resolver; this extracted block runs exactly where the full build pins Compose.
echo "== unit: rootfs pin-tag invocation (#3043) =="
awk '/^if \[ "\$\{PITHEAD_OS_SYNTHETIC_COMPOSE:-\}" != 1 \]; then$/ { copying=1 }
    copying { print }
    copying && /^fi$/ { exit }' "$ROOT/os/build-image.sh" >"$SIG/pin-call.sh"
assert_contains "the production pin invocation is present" "$(cat "$SIG/pin-call.sh")" 'pin_first_party_images '
for pin_case in staging unset empty synthetic; do
    pin_dir="$SIG/$pin_case"
    mkdir -p "$pin_dir/os/build/stage"
    cp "$SIG/reference.yml" "$pin_dir/os/build/stage/docker-compose.yml"
    : >"$pin_dir/lookups"
    : >"$pin_dir/expected.yml"
    : >"$pin_dir/expected-lookups"
    pin_tag=v9.9.9
    [ "$pin_case" != staging ] || pin_tag=v9.9.9-rc.1
    pin_number=0
    for pin_service in tor monero p2pool xmrig-proxy dashboard; do
        pin_number=$((pin_number + 1))
        printf 'image: ${PITHEAD_REGISTRY:-example.invalid}/pithead-%s:${STACK_VERSION:-dev}@sha256:%064d\n' \
            "$pin_service" "$pin_number" >>"$pin_dir/expected.yml"
        printf 'example.invalid/pithead-%s:%s\n' "$pin_service" "$pin_tag" >>"$pin_dir/expected-lookups"
    done
    printf 'image: caddy:2.11.4@sha256:%064d\n' 3 >>"$pin_dir/expected.yml"
    if [ "$pin_case" = synthetic ]; then
        cp "$SIG/reference.yml" "$pin_dir/expected.yml"
        : >"$pin_dir/expected-lookups"
    fi
    (
        set --
        PITHEAD_BUILD_IMAGE_TEST=1 source "$ROOT/os/build-image.sh"
        cd "$pin_dir" || exit 1
        STACK_VERSION=v9.9.9
        PITHEAD_REGISTRY=example.invalid
        unset PITHEAD_PIN_TAG PITHEAD_OS_SYNTHETIC_COMPOSE
        case "$pin_case" in
        staging) PITHEAD_PIN_TAG=v9.9.9-rc.1 ;;
        empty) PITHEAD_PIN_TAG="" ;;
        synthetic) PITHEAD_OS_SYNTHETIC_COMPOSE=1 ;;
        esac
        docker() {
            [ "$1 $2 $3" = "buildx imagetools inspect" ] || return 1
            printf '%s\n' "$4" >>lookups
            # Only the expected tag exists: final tags are absent in the staging case.
            [ "${4##*:}" = "$pin_tag" ] || return 1
            local service_number=0 service
            for service in tor monero p2pool xmrig-proxy dashboard; do
                service_number=$((service_number + 1))
                if [ "$4" = "example.invalid/pithead-$service:$pin_tag" ]; then
                    printf 'Digest: sha256:%064d\n' "$service_number"
                    return 0
                fi
            done
            return 1
        }
        source "$SIG/pin-call.sh"
    ) >"$pin_dir/output" 2>&1
    assert_rc "$pin_case pin invocation succeeds" "$?" 0
    assert_eq "$pin_case resolves exactly the five expected registry tags" \
        "$(cat "$pin_dir/lookups")" "$(cat "$pin_dir/expected-lookups")"
    assert_eq "$pin_case preserves version references and third-party pins" \
        "$(cat "$pin_dir/os/build/stage/docker-compose.yml")" "$(cat "$pin_dir/expected.yml")"
done

echo "== black-box: an appliance verifies with its baked cosign and skips only an image it already holds at the pinned digest (#978) =="
VRA="$SANDBOX/verify978"
mkdir -p "$VRA/bin"
write_pinned_compose "$VRA"
printf 'fake release public key' >"$VRA/cosign.pub"
cat >"$VRA/hostcosign" <<'COSIGN'
#!/usr/bin/env bash
printf '[host-cosign] cwd=%s ct-log-key=%s home=%s %s\n' "$PWD" "${SIGSTORE_CT_LOG_PUBLIC_KEY_FILE:-unset}" "$HOME" "$*" >>"${COSIGN_LOG:?}"
exit "${COSIGN_RC:-0}"
COSIGN
cat >"$VRA/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
case "$1 $2" in
"image inspect") grep -qxF "$3" "${LOCAL_IMAGES:?}" ;;
info*) exit 0 ;;
*) echo "[docker] $*" >>"${COSIGN_LOG:?}" ;;
esac
DOCKER
chmod +x "$VRA/hostcosign" "$VRA/bin/docker"
: >"$VRA/local"
n=1
for suffix in tor monero p2pool xmrig-proxy dashboard; do
    printf 'ghcr.io/p2pool-starter-stack/pithead-%s@sha256:%s\n' "$suffix" "$(hex64 "$n")" >>"$VRA/local"
    n=$((n + 1))
done
vra_verify() {
    PATH="$VRA/bin:/usr/bin:/bin" PITHEAD_APPLIANCE=1 PITHEAD_COSIGN_BIN="$VRA/hostcosign" LOCAL_IMAGES="$VRA/local" \
        COSIGN_LOG="$VRA/cosign.log" PITHEAD_REGISTRY="" run_sourced "$VRA" verify_release_images 2>&1
}
: >"$VRA/cosign.log"
out="$(vra_verify)"
assert_rc "an appliance holding every image at its pinned digest verifies without a registry" "$?" "0"
assert_eq "no image already held at its pinned digest is looked up in a registry" "$(wc -l <"$VRA/cosign.log" | tr -d ' ')" "0"

grep -v 'pithead-dashboard@' "$VRA/local" >"$VRA/local.new" && mv "$VRA/local.new" "$VRA/local"
out="$(vra_verify)"
assert_rc "an image that is not held still verifies through the baked binary" "$?" "0"
assert_eq "only the image that is not held is verified" "$(wc -l <"$VRA/cosign.log" | tr -d ' ')" "1"
vra_home=$(sed -n 's/.* home=\([^ ]*\) .*/\1/p' "$VRA/cosign.log" | head -1)
[ -n "$vra_home" ] && [ ! -e "$vra_home" ] && ok "the baked binary's private HOME is removed afterwards" || bad "the baked binary's private HOME is removed afterwards" "home: ${vra_home:-none}"
assert_contains "the unheld image is verified at its pinned digest" "$(cat "$VRA/cosign.log")" "verify --key cosign.pub --private-infrastructure ghcr.io/p2pool-starter-stack/pithead-dashboard@sha256:$(hex64 5)"
assert_not_contains "the baked binary never fetches the transparency-log key" "$(cat "$VRA/cosign.log")" "ct-log-key=unset"
assert_contains "the baked binary reads an empty transparency-log key" "$(cat "$VRA/cosign.log")" "ct-log-key=/dev/null"
assert_not_contains "the baked binary never runs with the shared /tmp as HOME" "$(cat "$VRA/cosign.log")" "home=/tmp "

: >"$VRA/local"
: >"$VRA/cosign.log"
out="$(vra_verify)"
assert_eq "an archive that did not load at the pinned digest is verified, not trusted" "$(grep -c 'host-cosign' "$VRA/cosign.log")" "5"

: >"$VRA/cosign.log"
out="$(COSIGN_RC=1 vra_verify)"
assert_rc "a failing baked verifier refuses" "$?" "1"

: >"$VRA/cosign.log"
out="$(PATH="$VRA/bin:/usr/bin:/bin" PITHEAD_APPLIANCE=1 PITHEAD_COSIGN_BIN="$VRA/hostcosign" COSIGN_LOG="$VRA/cosign.log" \
    run_sourced "$VRA" cosign_run verify-blob --signature /w/data/control/staged/x.sig /w/data/control/staged/x.tar.gz 2>&1)"
assert_contains "container paths are mapped onto the install dir for the baked binary" "$(cat "$VRA/cosign.log")" \
    "verify-blob --signature $VRA/data/control/staged/x.sig $VRA/data/control/staged/x.tar.gz"

: >"$VRA/cosign.log"
out="$(PATH="$VRI/bin:/usr/bin:/bin" PITHEAD_APPLIANCE=0 PITHEAD_COSIGN_BIN="$VRA/hostcosign" COSIGN_LOG="$VRA/cosign.log" \
    LOCAL_IMAGES="$VRA/local" run_sourced "$VRA" verify_release_images 2>&1)"
assert_eq "a DIY install ignores a host cosign and keeps the pinned container as its trust root" \
    "$(grep -c 'host-cosign' "$VRA/cosign.log")" "0"
assert_eq "a DIY install verifies every image through the container" "$(grep -c '^\[cosign\] verify ' "$VRA/cosign.log")" "5"
