#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/../.."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
total=300
case "$1 $2" in
"issue list")
    limit=30
    while [ "$#" -gt 0 ]; do [ "$1" = --limit ] && limit=$2; shift; done
    first=$((total - limit + 1))
    ;;
"api --paginate") first=1 ;;
*) exit 1 ;;
esac
for n in $(seq "$total" -1 "$first"); do
    case "$n" in
    10) printf '%s\tWeekly report\tgithub-actions[bot]\n' "$n" ;;
    250) printf '%s\tWeekly report\tsomeone-else\n' "$n" ;;
    260) printf '%s\tOnly by a contributor\tsomeone-else\n' "$n" ;;
    *) printf '%s\tOther %s\tgithub-actions[bot]\n' "$n" "$n" ;;
    esac
done
GH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

fail=0
check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else
        echo "FAIL: $1 (got [$2], want [$3])"
        fail=1
    fi
}

old=$(gh issue list --state open --limit 200 | awk -F'\t' '$2 == "Weekly report" && $3 == "github-actions[bot]" { print $1 }')
check "the fake hides the report from a 200-issue lookup" "$old" ""
check "the shared lookup finds a report past the first 200 issues" \
    "$(bash scripts/watch/find-open-issue.sh "Weekly report")" "10"
check "an absent title yields nothing" "$(bash scripts/watch/find-open-issue.sh "Missing")" ""
check "an earlier issue with the same title by another author is skipped" \
    "$(bash scripts/watch/find-open-issue.sh "Weekly report")" "10"
check "an issue opened only by another author is never returned" \
    "$(bash scripts/watch/find-open-issue.sh "Only by a contributor")" ""
check "a configured tracker author is honoured" \
    "$(TRACKER_AUTHOR=someone-else bash scripts/watch/find-open-issue.sh "Weekly report")" "250"
check "a prefix of the title does not match" "$(bash scripts/watch/find-open-issue.sh "Weekly")" ""
check "no workflow keeps the capped lookup" \
    "$(grep -l 'issue list --state open' .github/workflows/*.yml | tr '\n' ' ')" ""
for w in pin-watch trivyignore-watch scheduled-run-watch os-package-watch security-sweep; do
    check "$w uses the shared lookup" "$(grep -c 'scripts/watch/find-open-issue.sh' ".github/workflows/$w.yml")" "1"
done
exit "$fail"
