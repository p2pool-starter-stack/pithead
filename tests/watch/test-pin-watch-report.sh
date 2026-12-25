#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
fail=0
check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else
        echo "FAIL: $1 (got [$2], want [$3])"
        fail=1
    fi
}
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
cat >"$t/watch-ok.sh" <<'S'
printf '# report\n\n_Last fully successful check: 2026-12-20 08:00 UTC_\n'
S
cat >"$t/watch-bad.sh" <<'S'
printf '# report\n\n**NOT checked**\n'
exit 1
S
printf 'echo "Every third-party image pin matches."\n' >"$t/pins-ok.sh"
printf 'echo "1 lookup(s) unchecked"; exit 1\n' >"$t/pins-bad.sh"
cat >"$t/pins-drift.sh" <<'S'
echo "MISMATCH: caddy:2.11.9"
[ "${RESOLVE_PINS_MISMATCH_OK:-0}" = 1 ] || exit 1
echo "1 pin(s) mismatched (reported, not failed)."
S
run() { PIN_WATCH="$t/$1" RESOLVE_PINS="$t/$2" bash scripts/watch/pin-watch-report.sh "$t/out.md"; }

run watch-ok.sh pins-ok.sh && rc=0 || rc=$?
check "a clean run exits 0" "$rc" "0"
check "a clean run keeps its success stamp" "$(grep -c '^_Last fully successful check:' "$t/out.md")" "1"
check "a clean run carries the digest section" "$(grep -c '^## Third-party image digest pins' "$t/out.md")" "1"

run watch-ok.sh pins-bad.sh && rc=0 || rc=$?
check "a digest lookup that cannot run fails the report" "$rc" "1"
check "a failed digest lookup drops the fresh success stamp" "$(grep -c '^_Last fully successful check:' "$t/out.md")" "0"
check "a failed digest lookup is still published" "$(grep -c 'lookup(s) unchecked' "$t/out.md")" "1"

run watch-ok.sh pins-drift.sh && rc=0 || rc=$?
check "a re-pointed tag is reported in report mode without failing" "$rc" "0"
check "a re-pointed tag is named in the report" "$(grep -c '^MISMATCH: caddy:2.11.9' "$t/out.md")" "1"

run watch-bad.sh pins-ok.sh && rc=0 || rc=$?
check "a failed pin lookup fails the report" "$rc" "1"
check "a failed pin lookup still appends the digests" "$(grep -c '^## Third-party image digest pins' "$t/out.md")" "1"

printf ':\n' >"$t/watch-empty.sh"
run watch-empty.sh pins-ok.sh && rc=0 || rc=$?
check "an empty pin report fails" "$rc" "1"
check "an empty pin report is replaced by a notice" "$(grep -c 'produced no report' "$t/out.md")" "1"
exit "$fail"
