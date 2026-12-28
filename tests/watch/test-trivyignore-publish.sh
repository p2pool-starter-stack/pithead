#!/usr/bin/env bash
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

awk '
    /^      - name: Publish it to the tracking issue$/ { in_step = 1; next }
    in_step && /^      - name:/ { exit }
    in_step && /^        run: \|$/ { in_run = 1; next }
    in_step && in_run { sub(/^          /, ""); print }
' "$root/.github/workflows/trivyignore-watch.yml" >"$tmp/step.sh"
if [ ! -s "$tmp/step.sh" ]; then
    echo "FAIL: publish step not found in the workflow"
    exit 1
fi

cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
"api --paginate")
    [ -z "${OPEN_ISSUE:-}" ] || printf '%s\t%s\tgithub-actions[bot]\n' "$OPEN_ISSUE" "$TITLE"
    ;;
"issue view") printf '_Last fully successful check: 2026-01-05_\n' ;;
"issue edit" | "issue close" | "issue create") printf '%s %s\n' "$1" "$2" >>"$GH_LOG" ;;
*) exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"

fail=0
check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else
        echo "FAIL: $1 (got [$2], want [$3])"
        fail=1
    fi
}

run_step() {
    mkdir -p "$tmp/work/scripts"
    rm -rf "$tmp/work/scripts/watch"
    cp -R "$root/scripts/watch" "$tmp/work/scripts/watch"
    if [ "$2" = none ]; then
        printf '| row |\n' >"$tmp/work/report.md"
    else
        printf '| row |\n\n<!-- trivyignore-watch: obsolete=%s checked=2 -->\n' "$2" >"$tmp/work/report.md"
    fi
    : >"$tmp/gh.log"
    (
        cd "$tmp/work"
        PATH="$tmp/bin:$PATH" GH_LOG="$tmp/gh.log" TITLE="Obsolete .trivyignore mutes (weekly report)" \
            RC="$1" OPEN_ISSUE="$3" bash "$tmp/step.sh" >/dev/null
    )
    tr '\n' ',' <"$tmp/gh.log"
}

check "clean scan with an open issue edits then closes it" "$(run_step 0 0 7)" "issue edit,issue close,"
check "clean scan with no open issue creates nothing" "$(run_step 0 0 '')" ""
check "obsolete mutes with an open issue only update it" "$(run_step 0 2 7)" "issue edit,"
check "obsolete mutes with no open issue open one" "$(run_step 0 2 '')" "issue create,"
check "a failed scan never closes the open issue" "$(run_step 1 0 7)" "issue edit,"
check "a failed scan with no open issue opens one" "$(run_step 1 0 '')" "issue create,"
check "a clean exit without the marker never closes the issue" "$(run_step 0 none 7)" "issue edit,"
exit "$fail"
