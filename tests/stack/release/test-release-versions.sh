# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
RV="$SANDBOX/release-versions"
rv_all="monero p2pool xmrig-proxy tari caddy socket-proxy compose cosign rigforge tari-gRPC-schema"
rv_refused="not checked: "
mkdir -p "$RV/bin" "$RV/badsort" "$RV/tree/os/rauc"
cp -R "$ROOT/scripts" "$ROOT/build" "$ROOT/docker-compose.yml" "$RV/tree/"
cp "$ROOT/os/rauc/populate-slot.sh" "$RV/tree/os/rauc/"
cp -R "$ROOT/os/rootfs" "$RV/tree/os/rootfs"
printf 'echo "| compose | x | y | **obsolete** |"\nexit 1\n' >"$RV/tree/scripts/watch/go-raise-watch.sh"
rv_ref="$(sed -n 's/^ARG RIGFORGE_REF=//p' "$ROOT/os/rootfs/Dockerfile")"
rv_rigforge="$(sed -n 's/^ARG RIGFORGE_VERSION=//p' "$ROOT/os/rootfs/Dockerfile")"
rv_tor="$(sed -n 's/^ARG TOR_VERSION=//p' "$ROOT/build/tor/Dockerfile")"
cat >"$RV/bin/gh" <<SH
#!/bin/sh
case "\$2 \${RV_DOWN:-}" in
*all | *docker-socket-proxy/releases/latest*socket-proxy | */rigforge/commits/*rigforge-commit) exit 1 ;;
*/p2pool/releases/latest*) echo "\${RV_P2POOL:-v0.0.1}" ;;
*/tari/releases/latest*) echo "\${RV_TARI:-v0.0.1}" ;;
*/rigforge/releases/latest*) echo "\${RV_RIGFORGE:-v0.0.1}" ;;
*/rigforge/commits/$rv_rigforge\ *) echo "\${RV_COMMIT:-$rv_ref}" ;;
*/releases/latest* | */tari/releases\?*) echo v0.0.1 ;;
*) exit 1 ;;
esac
SH
cat >"$RV/bin/docker" <<'SH'
#!/bin/sh
[ "${RV_DOWN:-}" != all ] || exit 1
case "$*" in *' breaking '*) exit "${RV_SCHEMA:-0}" ;; esac
SH
cat >"$RV/bin/curl" <<SH
#!/bin/sh
echo "\$*" >"$RV/curl-args"
[ "\${RV_DOWN:-}" != all ] || exit 1
v="$rv_tor"
case "\$*" in *https://dl-cdn.alpinelinux.org/*) v="\${RV_TOR:-\$v}" ;; esac
d="\$(mktemp -d)"
printf 'P:tor\nV:%s\n' "\$v" >"\$d/APKINDEX"
tar -czf - -C "\$d" APKINDEX
SH
printf '#!/bin/sh\nexit 1\n' >"$RV/badsort/sort"
chmod +x "$RV"/bin/* "$RV/badsort/sort"

rv_copy() {
    cp -R "$RV/tree" "$RV/$1"
}
rv_gate() {
    PATH="${RV_FIRST:+$RV_FIRST:}$RV/bin:$PATH" bash -c 'set --
        source "$0/scripts/release/release.sh"
        source /dev/stdin' "$RV/$1" 2>&1 <<SH
DRY_RUN=$2
RELEASE_BEHIND_OK="$3"
REPO_ROOT="$RV/$1"
cd "\$REPO_ROOT"
${4:-require_current_versions}
echo PASSED
SH
}

echo "== unit: a cut stops when a shipped version is behind upstream (#5081) =="
rv_out="$(rv_gate tree 0 "")"
assert_eq "current versions pass without a word" "$rv_out" "PASSED"
assert_eq "the gate knows every row of the real report" \
    "$(cd "$RV/tree" && PATH="$RV/bin:$PATH" bash scripts/watch/pin-watch.sh 2>/dev/null | sed -n '/^Newer Tari/q; /^| component /d; s/^| \([^|]*\) | .*/\1/p' | tr ' \n' '- ')" "$rv_all "
rv_out="$(RV_DOWN=all rv_gate tree 0 "")"
assert_rc "no upstream answer stops the cut" "$?" "1"
assert_contains "without upstream answers every version is named" "$rv_out" "$rv_refused$rv_all tor. Update"
rv_out="$(RV_P2POOL=v99.0 rv_gate tree 0 "")"
assert_rc "a stale version stops the cut" "$?" "1"
assert_contains "the refusal names only the stale version" "$rv_out" "${rv_refused}p2pool. Update"
rv_out="$(RV_P2POOL=v99.0 rv_gate tree 0 "p2pool")"
assert_rc "an accepted version does not stop the cut" "$?" "0"
assert_contains "the accepted version is named" "$rv_out" "p2pool is behind upstream or not checked"
rv_out="$(RV_DOWN=socket-proxy rv_gate tree 0 "xmrig-proxy")"
assert_rc "one failed lookup stops the cut" "$?" "1"
assert_contains "the failed lookup is named" "$rv_out" "${rv_refused}socket-proxy. Update"
rv_out="$(RV_P2POOL=v99.0 RV_DOWN=socket-proxy rv_gate tree 0 "p2pool")"
assert_contains "accepting one name leaves the other in the refusal" "$rv_out" "${rv_refused}socket-proxy. Update"
rv_out="$(RV_SCHEMA=100 rv_gate tree 0 "tari")"
assert_rc "accepting tari does not accept its schema" "$?" "1"
assert_contains "a drifted schema is named" "$rv_out" "${rv_refused}tari-gRPC-schema. Update"
rv_out="$(RV_SCHEMA=100 rv_gate tree 0 "tari-gRPC-schema")"
assert_rc "the schema can be accepted by its own name" "$?" "0"
rv_out="$(RV_TARI=v99.0.0 rv_gate tree 0 "tari-gRPC-schema")"
assert_contains "accepting the schema does not accept an older Tari" "$rv_out" "${rv_refused}tari. Update"
rv_out="$(RV_P2POOL=v99.0 rv_gate tree 1 "")"
assert_rc "a dry run goes on" "$?" "0"
assert_contains "a dry run warns" "$rv_out" "[--dry-run: continuing]"
assert_contains "a dry run reaches the next step" "$rv_out" "PASSED"

echo "== unit: an incomplete or unclear report stops the cut (#5081) =="
rv_copy twice
printf 'ARG P2POOL_VERSION=v4.18.1\n' >>"$RV/twice/build/p2pool/Dockerfile"
rv_out="$(rv_gate twice 0 "")"
assert_contains "two P2Pool pins are named" "$rv_out" "${rv_refused}p2pool. Update"
rv_copy partial
printf 'echo "| p2pool | x | x | current |"\nexit 1\n' >"$RV/partial/scripts/watch/pin-watch.sh"
rv_out="$(rv_gate partial 0 "")"
assert_contains "one good row does not stand for the others" "$rv_out" "${rv_refused}${rv_all/ p2pool/}. Update"
printf 'printf "| p2pool | x | x | current |\\n| p2pool | x | y | **stale** |\\n"\n' >"$RV/twice/scripts/watch/pin-watch.sh"
rv_out="$(rv_gate twice 0 "")"
assert_contains "two rows for one component are not a result" "$rv_out" "${rv_refused}$rv_all. Update"

echo "== unit: the baked RigForge is compared by version and commit (#5081) =="
rv_out="$(RV_RIGFORGE="$rv_rigforge" rv_gate tree 0 "")"
assert_eq "the latest RigForge passes" "$rv_out" "PASSED"
rv_out="$(RV_RIGFORGE=v1.18.0 rv_gate tree 0 "")"
assert_eq "a pin newer than the latest release passes" "$rv_out" "PASSED"
rv_out="$(RV_RIGFORGE=v99.0.0 rv_gate tree 0 "")"
assert_contains "an older RigForge is named" "$rv_out" "${rv_refused}rigforge. Update"
rv_out="$(RV_RIGFORGE="$rv_rigforge" RV_COMMIT=0123456789012345678901234567890123456789 rv_gate tree 0 "")"
assert_contains "a commit of another version is named" "$rv_out" "${rv_refused}rigforge. Update"
rv_out="$(RV_RIGFORGE="$rv_rigforge" RV_DOWN=rigforge-commit rv_gate tree 0 "")"
assert_rc "a failed commit lookup stops the cut" "$?" "1"
assert_contains "a RigForge whose commit lookup failed is named" "$rv_out" "${rv_refused}rigforge. Update"

echo "== unit: Tor is compared from the build input (#5081) =="
rv_out="$(RV_TOR=99.0-r0 rv_gate tree 0 "")"
assert_rc "an older Tor stops the cut" "$?" "1"
assert_contains "an older Tor is named" "$rv_out" "${rv_refused}tor. Update"
assert_contains "the package index lookup has a time limit" "$(cat "$RV/curl-args")" "--max-time 60 --retry 3 --retry-max-time 120"
rv_out="$(RV_TOR=99.0-r0 rv_gate tree 0 "tor")"
assert_rc "an accepted Tor version does not stop the cut" "$?" "0"
rv_out="$(RV_TOR=99.0-r0 TOR_APKINDEX_URL=https://example.invalid/APKINDEX.tar.gz rv_gate tree 0 "")"
assert_contains "another package index from the environment is ignored" "$rv_out" "${rv_refused}tor. Update"
printf 'FROM alpine:3.24\nARG TOR_VERSION=99.0-r0\n' >"$RV/other-dockerfile"
rv_out="$(RV_TOR=99.0-r0 TOR_DOCKERFILE="$RV/other-dockerfile" rv_gate tree 0 "")"
assert_contains "another Dockerfile from the environment is ignored" "$rv_out" "${rv_refused}tor. Update"
rv_out="$(RV_TOR=99.0-r0 RV_FIRST="$RV/badsort" rv_gate tree 0 "")"
assert_contains "a comparison that fails is not current" "$rv_out" "${rv_refused}tor. Update"
rv_copy tortwice
printf 'ARG TOR_VERSION=0.1.0-r0\n' >>"$RV/tortwice/build/tor/Dockerfile"
rv_out="$(rv_gate tortwice 0 "")"
assert_contains "two Tor pins are not a result" "$rv_out" "${rv_refused}tor. Update"
rv_copy torlies
printf 'printf "stale=false\\ncurrent=1\\nlatest=1\\nbranch=1\\n"\nexit 1\n' >"$RV/torlies/scripts/watch/tor-bump.sh"
rv_out="$(rv_gate torlies 0 "")"
assert_contains "a failed Tor check is not current" "$rv_out" "${rv_refused}tor. Update"
printf 'echo "not stale=false"\n' >"$RV/torlies/scripts/watch/tor-bump.sh"
rv_out="$(rv_gate torlies 0 "")"
assert_contains "a Tor answer in another form is not current" "$rv_out" "${rv_refused}tor. Update"

echo "== unit: preflight runs the version check (#5081) =="
rv_preflight='
git() { printf "%s\n" "$REPO_ROOT"; }
printf "exit 0\n" | tee scripts/release/resolve-pins.sh >scripts/build-pithead.sh
for f in require_clean_release_tree require_release_toolchain apply_release_path apply_signing_defaults resolve_signing require_release_visibility check_verifier_image; do eval "$f() { :; }"; done
is_semver() { echo CUT-GOES-ON; exit 0; }
printf "0.0.0\n" >VERSION
preflight'
rv_copy cut
rv_out="$(RV_P2POOL=v99.0 rv_gate cut 0 "" "$rv_preflight")"
assert_rc "preflight stops at a stale version" "$?" "1"
assert_not_contains "nothing runs after the stop" "$rv_out" "CUT-GOES-ON"
rv_out="$(rv_gate cut 0 "" "$rv_preflight")"
assert_contains "preflight goes on with current versions" "$rv_out" "CUT-GOES-ON"
