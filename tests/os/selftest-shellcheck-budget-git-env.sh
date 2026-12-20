#!/usr/bin/env bash
set -Eeuo pipefail

git_vars_text=$(git rev-parse --local-env-vars)
mapfile -t git_vars <<<"$git_vars_text"
unset "${git_vars[@]}"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
: "${TMPDIR:=/tmp}"
T=$(mktemp -d "$TMPDIR/shellcheck-budget-git-env.XXXXXX")
trap 'rm -rf "$T"' EXIT
selftest="$ROOT/tests/os/selftest-shellcheck-budget.sh"

fail() {
    printf 'selftest-shellcheck-budget-git-env: FAIL: %s\n' "$*" >&2
    exit 1
}

control="$T/control"
mkdir -p "$control"
printf 'control\n' >"$control/kept"
git -C "$control" init -q
git -C "$control" add kept
printf 'stray\n' >"$control/untracked"
cp "$control/.git/index" "$T/control-index"
cp -a "$control" "$T/control-before"

run_inherited() {
    local name=$1 out="$T/$1.out" rc=0
    shift
    env "$@" bash "$selftest" >"$out" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] || fail "the selftest failed with an inherited $name: $(tail -5 "$out" | tr -d '\000')"
    [ "$(tail -1 "$out")" = 'selftest-shellcheck-budget: PASS' ] || fail "the selftest did not report PASS with an inherited $name"
    cmp -s "$T/control-index" "$control/.git/index" || fail "the selftest rewrote the index an inherited $name names"
    diff -r "$T/control-before" "$control" >/dev/null || fail "the selftest changed the repository an inherited $name names"
}

run_inherited GIT_INDEX_FILE GIT_INDEX_FILE="$control/.git/index"
run_inherited GIT_DIR GIT_DIR="$control/.git" GIT_WORK_TREE="$control"
run_inherited GIT_COMMON_DIR GIT_COMMON_DIR="$control/.git" GIT_OBJECT_DIRECTORY="$control/.git/objects"
git -C "$control" diff --cached >/dev/null || fail 'the inherited index no longer reads back'

printf 'selftest-shellcheck-budget-git-env: PASS\n'
