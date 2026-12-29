# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Release toolchain and literal env loading; every driver starts a fresh shell with release.sh's flags.
REL="$ROOT/scripts/release/release.sh"
RT_BASH="$(command -v bash)"
RTB="$SANDBOX/release-tools"
RT_KEYS="$SANDBOX/release-env-keys"
RT_TOOLS="$SANDBOX/release-extra-tools"
RT_SENTINEL="release-env-sentinel-3446"
mkdir -p "$RTB" "$RT_KEYS" "$RT_TOOLS"
chmod 0755 "$RTB" "$RT_KEYS" "$RT_TOOLS"
ln -sf "$(command -v stat)" "$RTB/stat"
ln -sf "$(command -v id)" "$RTB/id"

rt_drive() {
    # shellcheck disable=SC1090,SC1091
    RT_REL="$REL" RT_BIN="$RTB" RT_KEYPATH="$RT_KEYS" RT_EXTRA="$RT_TOOLS" \
        "$RT_BASH" -c '
        set --
        source "$RT_REL"
        RELEASE_KEY_DIR="$RT_KEYPATH"
        unset PITHEAD_RELEASE_ENV RELEASE_REQUIRED_STATUS_CONTEXT RELEASE_REQUIRED_STATUS_APP_ID RELEASE_REQUIRED_STATUS_APP_SLUG RELEASE_INTEGRATION_ARGS RELEASE_TOOL_PATH
        export PATH="$RT_BIN"
        source /dev/stdin
    ' 2>&1
}

for t in shellcheck shfmt node npm uv uvx go; do
    printf '#!/bin/sh\nexit 0\n' >"$RT_TOOLS/$t"
    chmod +x "$RT_TOOLS/$t"
done
printf '#!/bin/sh\necho "go version go1.22.2 linux/amd64"\n' >"$RT_TOOLS/go"

echo "== unit: release.sh checks the run toolchain in real and dry runs (#426, #3446) =="
for dry in 0 1; do
    for skip in 0 1; do
        rt_out="$(
            rt_drive <<SH
DRY_RUN=$dry
SKIP_TESTS=$skip
require_release_toolchain
SH
        )"
        rt_rc=$?
        assert_rc "toolchain guard honors skip in real and dry runs" "$rt_rc" "$((1 - skip))"
        if [ "$skip" -eq 0 ]; then
            for t in shellcheck shfmt node npm uv uvx go; do
                assert_contains "every missing tool is named" "$rt_out" "$t"
            done
            assert_contains "failure prints effective PATH" "$rt_out" "Effective PATH: $RTB"
            # MUTATION PROOF: restore the bypass hint in the error text.
            assert_not_contains "missing-tool error has no bypass hint" "$rt_out" "--skip-tests"
        fi
    done
    rt_out="$(
        rt_drive <<SH
DRY_RUN=$dry
SKIP_TESTS=0
RELEASE_TOOL_PATH="\$RT_EXTRA"
apply_release_path
require_release_toolchain
printf 'FIRST=%s\n' "\${PATH%%:*}"
/bin/sh -c 'command -v shfmt'
SH
    )"
    assert_rc "full toolchain present -> preflight passes" "$?" "0"
    for t in shellcheck shfmt node npm uv uvx go; do
        assert_contains "every resolved tool path is logged" "$rt_out" "$RT_TOOLS/$t"
    done
    assert_contains "tool directory is first on PATH" "$rt_out" "FIRST=$RT_TOOLS"
done
rt_out="$(
    rt_drive <<'SH'
export -n PATH
RELEASE_TOOL_PATH="$RT_EXTRA"
apply_release_path
/bin/sh -c 'command -v shfmt'
SH
)"
# MUTATION PROOF: remove export PATH from apply_release_path.
assert_eq "child inherits adjusted PATH" "$rt_out" "$RT_TOOLS/shfmt"

cp "$RT_TOOLS/"* "$RTB/"
rm "$RTB/shfmt"
rt_out="$(
    rt_drive <<'SH'
DRY_RUN=1
SKIP_TESTS=0
bash() { :; }
git() { printf '%s\n' "$ROOT_FOR_PREFLIGHT"; }
docker() { :; }
require_clean_release_tree() { :; }
ROOT_FOR_PREFLIGHT="$PWD"
preflight
SH
)"
# MUTATION PROOF: restore DRY_RUN=0 condition around check_release_toolchain in preflight.
assert_rc "real preflight rejects missing shfmt in dry run" "$?" "1"
# MUTATION PROOF: remove the missing-tool diagnostic.
assert_contains "missing tool -> preflight fails fast (#426)" "$rt_out" "Missing lint/test tool(s)"
assert_contains "the missing tool is named (#426)" "$rt_out" "shfmt"
assert_contains "error points at the provisioning doc (#426)" "$rt_out" "release-server.md"
for t in shellcheck shfmt node npm uv uvx go; do rm -f "$RTB/$t"; done

echo "== unit: a real cut's preflight refuses without --draft or --publish (#4353) =="
rt_out="$(
    rt_drive <<'SH'
DRY_RUN=0
DRAFT=0
PUBLISH=0
unset PITHEAD_REHEARSAL
bash() { :; }
git() { printf '%s\n' "$ROOT_FOR_PREFLIGHT"; }
docker() { :; }
require_clean_release_tree() { :; }
require_release_toolchain() { :; }
apply_signing_defaults() { :; }
resolve_signing() { :; }
check_verifier_image() { echo "VERIFIER-REACHED"; }
ROOT_FOR_PREFLIGHT="$PWD"
preflight
SH
)"
assert_rc "preflight refuses a real cut with no visibility flag" "$?" "1"
assert_contains "the refusal names the missing visibility" "$rt_out" "Refusing to cut without a stated release visibility"
assert_not_contains "the cut stops before the verifier image check" "$rt_out" "VERIFIER-REACHED"
for rt_flag in DRAFT PUBLISH; do
    rt_out="$(
        rt_drive <<SH
DRY_RUN=0
DRAFT=0
PUBLISH=0
$rt_flag=1
unset PITHEAD_REHEARSAL
bash() { :; }
git() { printf '%s\n' "\$ROOT_FOR_PREFLIGHT"; }
docker() { :; }
require_clean_release_tree() { :; }
require_release_toolchain() { :; }
apply_signing_defaults() { :; }
resolve_signing() { :; }
check_verifier_image() { echo "VERIFIER-REACHED"; exit 0; }
ROOT_FOR_PREFLIGHT="\$PWD"
preflight
SH
    )"
    assert_contains "a stated visibility ($rt_flag) passes the guard" "$rt_out" "VERIFIER-REACHED"
done

echo "== unit: a cut stops when a shipped version is behind upstream (#5081) =="
rt_versions() {
    rt_drive <<SH
DRY_RUN=$1
RELEASE_BEHIND_OK="$2"
REPO_ROOT="\$PWD"
bash() {
    case "\$1" in
    */pin-watch.sh) [ "$3" != none ] || return 1 ;;
    */tor-bump.sh)
        [ "${5:-}" != unread ] || return 1
        printf 'stale=${5:-false}\n'
        return 0
        ;;
    *) return 0 ;;
    esac
    printf '| component | pinned | upstream latest | |\n|---|---|---|---|\n| monero | x | x | current |\n'
    printf '| p2pool | x | y | $3 |\n| tari gRPC schema | x | y | $4 |\n'
    printf 'Newer Tari prereleases: none.\n\n| binary | raise | verdict |\n|---|---|---|\n| compose | x | **obsolete** |\n'
    return 1
}
${6:-require_current_versions}
echo PASSED
SH
}
rt_stale='**stale**'
rt_out="$(rt_versions 0 "" "$rt_stale" compatible)"
assert_contains "a table that cannot be read stops the cut" "$rt_out" "gave no readable table"
ln -sf "$(command -v awk)" "$RTB/awk"
rt_out="$(rt_versions 0 "" "$rt_stale" compatible)"
assert_rc "a stale version stops the cut" "$?" "1"
assert_contains "the refusal names only the stale version" "$rt_out" "not checked: p2pool. Update"
rt_out="$(rt_versions 0 "" current '**breaking drift**')"
assert_contains "a drifted schema stops the cut" "$rt_out" "not checked: tari-gRPC-schema. Update"
rt_out="$(rt_versions 0 "p2pool" "$rt_stale" compatible)"
assert_rc "an accepted version does not stop the cut" "$?" "0"
assert_contains "the accepted version is named" "$rt_out" "p2pool is behind upstream or not checked"
rt_out="$(rt_versions 0 "" current compatible)"
assert_eq "current versions pass without a word" "$rt_out" "PASSED"
rt_out="$(rt_versions 1 "" "$rt_stale" compatible)"
assert_contains "a dry run warns and goes on" "$rt_out" "[--dry-run: continuing]"
rt_out="$(rt_versions 0 "" none "")"
assert_rc "no table stops the cut" "$?" "1"
for rt_tor in true unread; do
    rt_out="$(rt_versions 0 "" current compatible "$rt_tor")"
    assert_contains "Tor behind or not readable stops the cut ($rt_tor)" "$rt_out" "not checked: tor. Update"
done
rt_out="$(rt_versions 0 "tor" current compatible true)"
assert_rc "an accepted Tor version does not stop the cut" "$?" "0"
rt_preflight='
git() { printf "%s\n" "$REPO_ROOT"; }
docker() { :; }
for f in require_clean_release_tree require_release_toolchain apply_signing_defaults resolve_signing require_release_visibility check_verifier_image; do eval "$f() { :; }"; done
is_semver() { echo CUT-GOES-ON; exit 0; }
tr() { :; }
preflight'
rt_out="$(rt_versions 0 "" "$rt_stale" compatible false "$rt_preflight")"
assert_rc "preflight stops at a stale version" "$?" "1"
assert_not_contains "nothing runs after the stop" "$rt_out" "CUT-GOES-ON"
rt_out="$(rt_versions 0 "" current compatible false "$rt_preflight")"
assert_contains "preflight goes on with current versions" "$rt_out" "CUT-GOES-ON"

echo "== unit: release.sh rejects a Go older than the raise-watch self-test needs (#3442) =="
cp "$RT_TOOLS/"* "$RTB/"
for rt_go in "go version go1.19.8 linux/amd64" "no output"; do
    case "$rt_go" in
    "no output") printf '#!/bin/sh\nexit 0\n' >"$RTB/go" ;;
    *) printf '#!/bin/sh\necho "%s"\n' "$rt_go" >"$RTB/go" ;;
    esac
    rt_out="$(
        rt_drive <<'SH'
DRY_RUN=0
SKIP_TESTS=0
check_release_toolchain
SH
    )"
    assert_rc "go below 1.21 or with no version -> preflight fails" "$?" "1"
    assert_contains "the old go is diagnosed with its version output" "$rt_out" "go 1.21 or newer is required"
    assert_contains "the found go version is reported" "$rt_out" "found: $rt_go"
done
for t in shellcheck shfmt node npm uv uvx go; do rm -f "$RTB/$t"; done

mkdir -p "$RT_KEYS/writable"
chmod 0777 "$RT_KEYS/writable"
for element in relative "$RT_TOOLS::${RTB}" "$RT_TOOLS:" "$RT_KEYS/missing" "$RT_KEYS/writable"; do
    rt_out="$(
        rt_drive <<SH
RELEASE_TOOL_PATH='$element'
apply_release_path
SH
    )"
    # MUTATION PROOF: drop absolute/empty/existence/mode validation for this element.
    assert_rc "unsafe tool path rejected" "$?" "1"
    # MUTATION PROOF: omit the rejected element from the diagnostic (empty elements use '').
    case "$element" in *::*) rt_bad="''" ;; *:) rt_bad="''" ;; *) rt_bad="$element" ;; esac
    assert_contains "unsafe tool path is diagnosed" "$rt_out" "$rt_bad"
done
# MUTATION PROOF: split only the first tool path element, ignoring a writable second one.
rt_out="$(
    rt_drive <<'SH'
RELEASE_TOOL_PATH="$RT_EXTRA:$RT_KEYPATH/writable"
apply_release_path
SH
)"
assert_rc "every tool directory is validated" "$?" "1"

printf 'RELEASE_REQUIRED_STATUS_CONTEXT=%s\nRELEASE_REQUIRED_STATUS_APP_ID=%s\nRELEASE_REQUIRED_STATUS_APP_SLUG=%s\nRELEASE_INTEGRATION_ARGS=%s\nRELEASE_TOOL_PATH=%s\n' \
    "$RT_SENTINEL" "$RT_SENTINEL" "$RT_SENTINEL" "$RT_SENTINEL" "$RT_SENTINEL" >"$RT_KEYS/env"
chmod 0600 "$RT_KEYS/env"
rt_out="$(
    rt_drive <<'SH'
RELEASE_TOOL_PATH="${RT_EXTRA}"
bash() { :; }
git() { printf '%s\n' "$PWD"; }
docker() { :; }
require_clean_release_tree() {
    [ "$RELEASE_REQUIRED_STATUS_APP_ID" = release-env-sentinel-3446 ] || exit 2
    [ "${PATH%%:*}" = "$RT_EXTRA" ] || exit 3
    /bin/sh -c 'command -v shfmt'
    exit 0
}
preflight
SH
)"
# MUTATION PROOF: remove load_release_env or apply_release_path from preflight, or move either after the clean-tree gate.
assert_rc "preflight loads settings and PATH before gates" "$?" "0"
# MUTATION PROOF: fail to export the adjusted PATH before the first gate.
assert_contains "preflight child sees tool directory" "$rt_out" "$RT_TOOLS/shfmt"
rt_out="$(
    rt_drive <<'SH'
load_release_env
for name in RELEASE_REQUIRED_STATUS_CONTEXT RELEASE_REQUIRED_STATUS_APP_ID RELEASE_REQUIRED_STATUS_APP_SLUG RELEASE_INTEGRATION_ARGS RELEASE_TOOL_PATH; do
    [ "${!name}" = release-env-sentinel-3446 ] || exit 2
done
/bin/sh -c '[ "$RELEASE_REQUIRED_STATUS_CONTEXT" = release-env-sentinel-3446 ] &&
    [ "$RELEASE_REQUIRED_STATUS_APP_ID" = release-env-sentinel-3446 ] &&
    [ "$RELEASE_REQUIRED_STATUS_APP_SLUG" = release-env-sentinel-3446 ] &&
    [ "$RELEASE_INTEGRATION_ARGS" = release-env-sentinel-3446 ] &&
    [ "$RELEASE_TOOL_PATH" = release-env-sentinel-3446 ]'
SH
)"
# MUTATION PROOF: fail to assign or export any allow-listed name.
assert_rc "env values loaded and exported" "$?" "0"
# MUTATION PROOF: log a loaded value rather than its name.
assert_not_contains "loader never logs values" "$rt_out" "$RT_SENTINEL"
for name in RELEASE_REQUIRED_STATUS_CONTEXT RELEASE_REQUIRED_STATUS_APP_ID RELEASE_REQUIRED_STATUS_APP_SLUG RELEASE_INTEGRATION_ARGS RELEASE_TOOL_PATH; do
    assert_contains "loader names each setting" "$rt_out" "loaded $name"
done
assert_contains "loader reports count" "$rt_out" "5 loaded, 0 retained"
rt_out="$(
    rt_drive <<'SH'
export RELEASE_REQUIRED_STATUS_APP_ID=existing RELEASE_REQUIRED_STATUS_APP_SLUG=''
load_release_env
[ "$RELEASE_REQUIRED_STATUS_APP_ID" = existing ] && [ "$RELEASE_REQUIRED_STATUS_APP_SLUG" = '' ]
SH
)"
assert_rc "environment values win, including empty" "$?" "0"
assert_contains "loader reports retained names and count" "$rt_out" "3 loaded, 2 retained"
# MUTATION PROOF: include skipped file values in the log.
assert_not_contains "retained settings do not leak file values" "$rt_out" "$RT_SENTINEL"

for name in UNKNOWN GHCR_TOKEN COSIGN_KEY COSIGN_PASSWORD RELEASE_SMOKE_CMD 'not-a-name' ''; do
    printf '# comment\n%s=%s\n' "$name" "$RT_SENTINEL" >"$RT_KEYS/env"
    rt_out="$(
        rt_drive <<'SH'
load_release_env
SH
    )"
    # MUTATION PROOF: accept this unknown/invalid name.
    assert_rc "unknown or invalid name rejected" "$?" "1"
    # MUTATION PROOF: omit the basename/line diagnostic.
    assert_contains "bad name identifies file and line" "$rt_out" "env line 2"
    # MUTATION PROOF: print the rejected line's value.
    assert_not_contains "rejected values are never logged" "$rt_out" "$RT_SENTINEL"
done
for line in "$RT_SENTINEL" 'RELEASE_REQUIRED_STATUS_APP_ID="unclosed' "RELEASE_REQUIRED_STATUS_APP_ID='"; do
    printf '# comment\n%s\n' "$line" >"$RT_KEYS/env"
    rt_out="$(
        rt_drive <<'SH'
load_release_env
SH
    )"
    # MUTATION PROOF: accept missing '=' or unmatched quotes.
    assert_rc "malformed line refused" "$?" "1"
    # MUTATION PROOF: omit the line number or echo malformed input.
    assert_contains "malformed line identified" "$rt_out" "env line 2"
    # MUTATION PROOF: echo malformed input in the diagnostic.
    assert_not_contains "malformed input value stays private" "$rt_out" "$RT_SENTINEL"
done
cat >"$RT_KEYS/env" <<'ENV'

# comment
export RELEASE_REQUIRED_STATUS_APP_ID="quoted value"
RELEASE_REQUIRED_STATUS_APP_SLUG='$HOME'
RELEASE_INTEGRATION_ARGS=--local --dir literal=path --readiness
RELEASE_TOOL_PATH=`literal`~$HOME
ENV
rt_out="$(
    rt_drive <<'SH'
load_release_env
[ "$RELEASE_REQUIRED_STATUS_APP_ID" = 'quoted value' ]
[ "$RELEASE_REQUIRED_STATUS_APP_SLUG" = '$HOME' ]
[ "$RELEASE_TOOL_PATH" = '`literal`~$HOME' ]
DRY_RUN=1
SKIP_TESTS=1
C_RESET="" C_YELLOW=""
test_gate
SH
)"
# MUTATION PROOF: fail to strip matching quotes, handle export/comments, or expand values.
assert_rc "quoted values and shell syntax remain literal" "$?" "0"
# MUTATION PROOF: fail to carry loaded integration arguments to test_gate.
assert_contains "file integration args reach dry-run consumer" "$rt_out" "[dry-run] make test-integration ARGS=--local --dir literal=path --readiness"
for mode in 0666 0664 0600 0644; do
    chmod "$mode" "$RT_KEYS/env"
    rt_out="$(
        rt_drive <<'SH'
load_release_env
SH
    )"
    rt_rc=$?
    case "$mode" in 066*) rt_expected=1 ;; *) rt_expected=0 ;; esac
    # MUTATION PROOF: weaken mode & 022 or reject safe modes.
    assert_rc "env mode policy enforced" "$rt_rc" "$rt_expected"
done
ln -s "$RT_KEYS/env" "$RT_KEYS/link"
rt_out="$(
    rt_drive <<'SH'
PITHEAD_RELEASE_ENV="$RT_KEYPATH/link"
load_release_env
SH
)"
# MUTATION PROOF: remove the symlink refusal.
assert_rc "symlink env file refused" "$?" "1"
rm "$RT_KEYS/env"
rt_out="$(
    rt_drive <<'SH'
load_release_env
[ -z "${RELEASE_REQUIRED_STATUS_CONTEXT+x}${RELEASE_REQUIRED_STATUS_APP_ID+x}${RELEASE_REQUIRED_STATUS_APP_SLUG+x}${RELEASE_INTEGRATION_ARGS+x}${RELEASE_TOOL_PATH+x}" ]
SH
)"
# MUTATION PROOF: fail or set defaults when the optional env file is missing.
assert_rc "missing default env is a no-op" "$?" "0"
rt_out="$(
    rt_drive <<'SH'
PITHEAD_RELEASE_ENV="$RT_KEYPATH/missing"
load_release_env
SH
)"
# MUTATION PROOF: silently ignore a missing explicitly selected env file.
assert_rc "missing explicit env fails" "$?" "1"
rt_out="$("$RT_BASH" "$REL" --help 2>&1)"
# MUTATION PROOF: remove PITHEAD_RELEASE_ENV from the help header.
assert_contains "help names env file selector" "$rt_out" "PITHEAD_RELEASE_ENV"
# MUTATION PROOF: remove RELEASE_TOOL_PATH from the help header.
assert_contains "help names tool path" "$rt_out" "RELEASE_TOOL_PATH"
