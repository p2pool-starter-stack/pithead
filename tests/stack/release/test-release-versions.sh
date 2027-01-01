# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
RV="$SANDBOX/release-versions"
rv_all="monero p2pool xmrig-proxy tari tari-wallet caddy socket-proxy compose cosign rigforge tari-gRPC-schema"
rv_refused="not checked: "
mkdir -p "$RV/bin" "$RV/badsort" "$RV/short" "$RV/apk" "$RV/tree/os/rauc"
cp -R "$ROOT/scripts" "$ROOT/build" "$ROOT/docker-compose.yml" "$RV/tree/"
cp "$ROOT/os/rauc/populate-slot.sh" "$RV/tree/os/rauc/"
cp -R "$ROOT/os/rootfs" "$RV/tree/os/rootfs"
printf 'touch "$RV_DIR/go-raise-ran"\nexit "${RV_GO:-0}"\n' >"$RV/tree/scripts/watch/go-raise-watch.sh"
sed -n 's/^ARG RIGFORGE_REF=//p' "$ROOT/os/rootfs/Dockerfile" >"$RV/ref"
sed -n 's/^ARG RIGFORGE_VERSION=//p' "$ROOT/os/rootfs/Dockerfile" >"$RV/rigforge"
sed -n 's/^ARG TOR_VERSION=//p' "$ROOT/build/tor/Dockerfile" >"$RV/tor"
command -v timeout >"$RV/timeout"
rv_rigforge="$(cat "$RV/rigforge")"
cat >"$RV/bin/gh" <<'SH'
#!/bin/sh
ref="$(cat "$RV_DIR/ref")"
rigforge="$(cat "$RV_DIR/rigforge")"
case "$2 ${RV_DOWN:-}" in
*all | *docker-socket-proxy/releases/latest*socket-proxy | */rigforge/commits/refs/tags/*rigforge-tag) exit 1 ;;
*/p2pool/releases/latest*) echo "${RV_P2POOL:-v0.0.1}" ;;
*/tari/releases/latest*) echo "${RV_TARI:-v0.0.1}" ;;
*/tari/releases\?*) echo "${RV_TARI_LIST:-v0.0.1}" ;;
*/rigforge/releases/latest*) echo "${RV_RIGFORGE:-v0.0.1}" ;;
*/rigforge/commits/"$rigforge "* | */rigforge/commits/refs/tags/"$rigforge "*) echo "${RV_COMMIT:-$ref}" ;;
*/releases/latest*) echo v0.0.1 ;;
*) exit 1 ;;
esac
SH
cat >"$RV/bin/docker" <<'SH'
#!/bin/sh
[ "${RV_DOWN:-}" != all ] || exit 1
[ "${RV_DOWN:-}" != hang ] || exec sleep 20
case "$*" in *' breaking '*) exit "${RV_SCHEMA:-0}" ;; esac
SH
cat >"$RV/bin/curl" <<'SH'
#!/bin/sh
echo "$*" >"$RV_DIR/curl-args"
[ "${RV_DOWN:-}" != all ] || exit 1
v="$(cat "$RV_DIR/tor")"
case "$*" in *https://dl-cdn.alpinelinux.org/*) v="${RV_TOR:-$v}" ;; esac
printf 'P:tor\nV:%s\n%s\n' "$v" "${RV_RECORD:-}" >"$RV_DIR/apk/APKINDEX"
tar -czf - -C "$RV_DIR/apk" APKINDEX
SH
cat >"$RV/short/timeout" <<'SH'
#!/bin/sh
shift 3
exec "$(cat "$RV_DIR/timeout")" -k 1 3 "$@"
SH
printf '#!/bin/sh\n[ "$1" != -V ] || exit 1\nexec /usr/bin/sort "$@"\n' >"$RV/badsort/sort"
chmod +x "$RV"/bin/* "$RV"/short/* "$RV/badsort/sort"

rv_copy() {
    mkdir -p "$RV/$1"
    cp -R "$RV/tree/." "$RV/$1/"
}
rv_gate() {
    RV_DIR="$RV" PATH="${RV_FIRST:+$RV_FIRST:}$RV/bin:$PATH" bash -c 'set --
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

rv_watch() {
    (cd "$RV/tree" && RV_DIR="$RV" PATH="$RV/bin:$PATH" bash scripts/watch/pin-watch.sh "$@" 2>/dev/null)
}

echo "== unit: a cut stops when a shipped version is behind upstream (#5081) =="
rv_out="$(rv_gate tree 0 "")"
assert_eq "current versions pass without a word" "$rv_out" "PASSED"
assert_eq "the watcher lists every current component" "$(rv_watch --versions | tr '\n' ' ')" "$rv_all "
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
assert_contains "accepting the schema does not accept an older Tari" "$rv_out" "${rv_refused}tari tari-wallet. Update"
rv_out="$(RV_TARI=v99.0.1-pre.0 RV_TARI_LIST=$'v99.0.1-pre.0\nv0.0.1' rv_gate tree 0 "")"
assert_eq "a prerelease marked as latest does not stop the cut" "$rv_out" "PASSED"
rv_out="$(RV_TARI=v99.0.1-pre.0 RV_TARI_LIST=$'v99.0.1-pre.0\nv0.0.1\nv99.0.0' rv_gate tree 0 "")"
assert_contains "a newer stable release beside that prerelease does" "$rv_out" "${rv_refused}tari tari-wallet. Update"
rv_out="$(RV_DOWN=hang RV_FIRST="$RV/short" rv_gate tree 0 "")"
assert_rc "a check that hangs stops the cut" "$?" "1"
assert_contains "after a hanging check every version is named" "$rv_out" "$rv_refused$rv_all"
[ ! -e "$RV/go-raise-ran" ]
assert_rc "the release check runs no Go module measurement" "$?" "0"
rv_out="$(RV_P2POOL=v99.0 rv_gate tree 1 "")"
assert_rc "a dry run goes on" "$?" "0"
assert_contains "a dry run warns" "$rv_out" "[--dry-run: continuing]"
assert_contains "a dry run reaches the next step" "$rv_out" "PASSED"

echo "== unit: an unclear pin or answer stops the cut (#5081) =="
for rv_line in 'ARG P2POOL_VERSION=label:v99.0' 'ARG  P2POOL_VERSION=v0.0.0' 'arg P2POOL_VERSION=v0.0.0' 'ENV P2POOL_VERSION=v0.0.0'; do
    rv_copy twice
    printf '%s\n' "$rv_line" >>"$RV/twice/build/p2pool/Dockerfile"
    rv_out="$(rv_gate twice 0 "")"
    assert_contains "a second P2Pool pin in any spelling is not a result" "$rv_line: $rv_out" "${rv_refused}p2pool. Update"
done
rv_copy wallet
sed -i.bak -E 's#(minotari_console_wallet):v[^@]+#\1:v0.0.0-mainnet#' "$RV/wallet/docker-compose.yml"
rv_out="$(rv_gate wallet 0 "")"
assert_contains "an older Tari wallet beside a current node is named" "$rv_out" "${rv_refused}tari-wallet. Update"
rv_copy proxies
awk '/image: tecnativa/ && n++ { sub(/:v[0-9.]+@/, ":v0.0.0@"); $0 = $0 " # second" } 1' "$ROOT/docker-compose.yml" >"$RV/proxies/docker-compose.yml"
rv_out="$(rv_gate proxies 0 "")"
assert_contains "a second socket proxy of another version is named" "$rv_out" "${rv_refused}socket-proxy. Update"
rv_copy comment
{
    printf '# %s\n' "ghcr.io/tari-project/minotari_node:v99.0.0-mainnet" "image: ghcr.io/tari-project/minotari_node:v99.0.0-mainnet"
    sed -E 's#(minotari_node):v[^@]+#\1:v0.0.0-mainnet#' "$ROOT/docker-compose.yml"
} >"$RV/comment/docker-compose.yml"
rv_out="$(rv_gate comment 0 "")"
assert_contains "a version in a comment does not hide an older one" "$rv_out" "${rv_refused}tari. Update"
rv_copy partial
printf 'echo p2pool\n' >"$RV/partial/scripts/watch/pin-watch.sh"
rv_out="$(rv_gate partial 0 "")"
assert_contains "one good name does not stand for the others" "$rv_out" "${rv_refused}${rv_all/ p2pool/}. Update"
printf 'printf "%%s\\n" %s\nexit 1\n' "$rv_all" >"$RV/partial/scripts/watch/pin-watch.sh"
rv_out="$(rv_gate partial 0 "")"
assert_contains "a failed watcher is no answer, whatever it printed" "$rv_out" "$rv_refused$rv_all. Update"

echo "== unit: the weekly report fails when a pin was not checked (#5081) =="
rv_out="$(rv_watch)"
assert_rc "a complete report succeeds" "$?" "0"
assert_contains "a complete report carries the success stamp" "$rv_out" "Last fully successful check"
[ -e "$RV/go-raise-ran" ]
assert_rc "the weekly report still measures the Go modules" "$?" "0"
rv_out="$(RV_P2POOL=v99.0 rv_watch)"
assert_rc "a stale pin is a finding, not a failure" "$?" "0"
assert_contains "a stale pin is counted as stale" "$rv_out" "stale=1 failed=0"
for rv_case in "RV_COMMIT=0123456789012345678901234567890123456789" "RV_DOWN=rigforge-tag"; do
    rv_out="$(export "${rv_case?}" && rv_watch)"
    assert_rc "the report fails without a matching RigForge tag" "$?" "1"
    assert_contains "the missing match counts as a failure, not as stale" "$rv_case: $rv_out" "stale=0 failed=1"
    assert_not_contains "a report with a failure has no success stamp" "$rv_out" "Last fully successful check"
done

echo "== unit: the baked RigForge is compared by version and commit (#5081) =="
rv_out="$(RV_RIGFORGE="$rv_rigforge" rv_gate tree 0 "")"
assert_eq "the latest RigForge passes" "$rv_out" "PASSED"
rv_out="$(RV_RIGFORGE=v1.18.0 rv_gate tree 0 "")"
assert_eq "a pin newer than the latest release passes" "$rv_out" "PASSED"
rv_out="$(RV_RIGFORGE=v99.0.0 rv_gate tree 0 "")"
assert_contains "an older RigForge is named" "$rv_out" "${rv_refused}rigforge. Update"
rv_out="$(RV_RIGFORGE="$rv_rigforge" RV_COMMIT=0123456789012345678901234567890123456789 rv_gate tree 0 "")"
assert_contains "a commit of another version is named" "$rv_out" "${rv_refused}rigforge. Update"
rv_out="$(RV_RIGFORGE="$rv_rigforge" RV_DOWN=rigforge-tag rv_gate tree 0 "")"
assert_contains "a branch with the version's name does not replace the missing tag" "$rv_out" "${rv_refused}rigforge. Update"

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
rv_out="$(RV_TOR=0.1.0-r0 rv_gate tree 0 "")"
assert_contains "a Tor version the package index no longer offers is named" "$rv_out" "${rv_refused}tor. Update"
for rv_case in "" "$(cat "$RV/tor")"; do
    rv_out="$(RV_RECORD=$'\nP:tor\nV:'"$rv_case" rv_gate tree 0 "")"
    assert_contains "a second Tor record, empty or equal, is not a result" "$rv_case: $rv_out" "${rv_refused}tor. Update"
done
rv_out="$(RV_TOR=$'\033[31m' rv_gate tree 0 "")"
assert_contains "a control character from the package index is escaped" "$rv_out" "tor version: \$'\\E[31m'"
for rv_line in 'ARG TOR_VERSION=0.1.0-r0' 'ARG TOR_VERSION=' 'arg TOR_VERSION=0.1.0-r0'; do
    rv_copy tortwice
    printf '%s\n' "$rv_line" >>"$RV/tortwice/build/tor/Dockerfile"
    rv_out="$(rv_gate tortwice 0 "")"
    assert_contains "a second Tor pin in any spelling is not a result" "$rv_line: $rv_out" "${rv_refused}tor. Update"
done
rv_copy torlies
cat >"$RV/torlies/scripts/watch/tor-bump.sh" <<'SH'
tor="$(cat "$RV_DIR/tor")"
printf 'stale=false\ncurrent=%s\nlatest=%s\nbranch=3.24\n' "${RV_CURRENT:-$tor}" "${RV_LATEST:-$tor}"
exit "${RV_RC:-0}"
SH
rv_out="$(rv_gate torlies 0 "")"
assert_eq "a complete Tor answer passes" "$rv_out" "PASSED"
for rv_case in RV_RC=1 RV_LATEST=99.0-r0 RV_CURRENT=99.0-r0; do
    rv_out="$(export "${rv_case?}" && rv_gate torlies 0 "")"
    assert_contains "a failed or contradictory Tor answer is not current" "$rv_case: $rv_out" "${rv_refused}tor. Update"
done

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
