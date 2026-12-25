#!/usr/bin/env bash
set -Eeuo pipefail

[ "$#" -eq 1 ] && [ -n "$1" ] || {
    echo "usage: find-open-issue.sh <exact title>" >&2
    exit 2
}

author="${TRACKER_AUTHOR:-github-actions[bot]}"
gh api --paginate "repos/{owner}/{repo}/issues?state=open&per_page=100" \
    --jq '.[] | select(has("pull_request") | not) | "\(.number)\t\(.title)\t\(.user.login)"' |
    awk -F'\t' -v t="$1" -v a="$author" '$2 == t && $3 == a && !seen++ { print $1 }'
