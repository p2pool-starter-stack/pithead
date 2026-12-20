#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")/../.."

fail=0
check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else
        echo "FAIL: $1 (got [$2], want [$3])"
        fail=1
    fi
}
run() { printf '%s' "$heads" | bash scripts/watch/stale-bump-branches.sh "$@" | tr '\n' ' '; }

heads=$'a1\trefs/heads/bot/monero-v0.18.5.4\na2\trefs/heads/bot/monero-v0.18.5.5\na3\trefs/heads/bot/tor-0.4.9.18-r0\na4\trefs/heads/bot/xmrig-proxy-v6.27.0\na5\trefs/heads/bot/monero-notes\na6\trefs/heads/feature/bot/monero-v1\na7\trefs/heads/bot/monero-v0.18.5.3\na8\trefs/heads/bot/p2pool-v4.9\na9\trefs/heads/wip/monero-v9\n'

check "an older release branch of the component is stale, the kept one is not" \
    "$(run bot/monero- bot/monero-v0.18.5.5)" "bot/monero-v0.18.5.4 bot/monero-v0.18.5.3 "
check "with nothing to keep every release branch of the component is stale" \
    "$(run bot/tor-)" "bot/tor-0.4.9.18-r0 "
check "a same-length component's branch and a non-bot branch are never listed" \
    "$(run bot/monero- bot/monero-v0.18.5.5 | grep -c -E 'p2pool|wip' || true)" "0"
check "another component's branches are never listed" \
    "$(run bot/xmrig-proxy- bot/xmrig-proxy-v6.27.0)" ""
check "a branch whose suffix is not a version is never listed" \
    "$(run bot/monero- bot/monero-v0.18.5.5 | grep -c notes || true)" "0"
check "a branch outside bot/ is never listed" \
    "$(run bot/monero- bot/monero-v0.18.5.5 | grep -c feature || true)" "0"
rc=0
printf '' | bash scripts/watch/stale-bump-branches.sh bot/ >/dev/null 2>&1 || rc=$?
check "a prefix without a component is refused" "$rc" "2"
rc=0
printf '' | bash scripts/watch/stale-bump-branches.sh 'bot/*' >/dev/null 2>&1 || rc=$?
check "a wildcard prefix is refused" "$rc" "2"
for w in tor-bump pin-bump; do
    check "$w deletes the branches it supersedes" \
        "$(grep -c 'scripts/watch/stale-bump-branches.sh' ".github/workflows/$w.yml")" "1"
    check "$w deletes branches only after closing the PRs it supersedes" \
        "$(awk '/name: Close bump PRs this run supersedes/ { c = NR } /name: Delete bump branches this run supersedes/ { d = NR } END { print (c && d && c < d) ? "after" : "not after" }' ".github/workflows/$w.yml")" "after"
done
check "the tor bump runs are serialised" \
    "$(grep -c -E '^      group: tor-bump$' .github/workflows/tor-bump.yml)" "1"
check "a pin-bump dry run deletes no branch" \
    "$(awk '/^      - name: / { s = ($0 ~ /Delete bump branches/) } s && /^        if: inputs.dry_run != true$/ { print "guarded" }' .github/workflows/pin-bump.yml)" "guarded"
exit "$fail"
