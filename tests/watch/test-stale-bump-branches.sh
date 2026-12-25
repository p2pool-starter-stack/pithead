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
    check "$w leaves the run's own checkout for the steps after its push" \
        "$(awk '/^      - name: / { s = ($0 ~ /Push the bump and open its PR/); if (s) f = 1 } s && /^ *start="\$\(git rev-parse HEAD\)"$/ && !g { st = 1 } s && /^ *trap .git checkout -q -f --detach "\$start". EXIT$/ && st { t = 1 } s && /git / && !/^ *start=/ && !/^ *trap / { g = 1 } s && /git( -[cC] [^ ]+)* (checkout|switch|reset|restore|merge|pull|rebase)/ && !/^ *trap / && !/git checkout -B "\$(BRANCH|branch)"$/ && !t { n++ } END { print f ? n + 0 : "no push step" }' ".github/workflows/$w.yml")" "0"
done
restore="$(awk '/^      - name: / { s = ($0 ~ /Push the bump and open its PR/) } s && /^          (start=|trap )/ { sub(/^ +/, ""); print }' .github/workflows/tor-bump.yml)"
repo="$(mktemp -d)"
trap 'rm -rf "$repo"' EXIT
git -c init.defaultBranch=develop init -q "$repo"
printf 'ARG TOR_VERSION=1\n' >"$repo/Dockerfile"
git -C "$repo" add Dockerfile
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m old
old="$(git -C "$repo" rev-parse HEAD)"
: >"$repo/stale-bump-branches.sh"
git -C "$repo" add stale-bump-branches.sh
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m new
start="$(git -C "$repo" rev-parse HEAD)"
leave() {
    local rc=0
    (cd "$repo" && bash -c "set -Eeuo pipefail
$restore
git checkout -q -B bot/tor-1 $old
printf 'ARG TOR_VERSION=2\n' >Dockerfile
git add Dockerfile
exit $1") || rc=$?
    printf '%s:%s:%s' "$rc" "$(git -C "$repo" rev-parse HEAD)" "$(git -C "$repo" status --porcelain | wc -l | tr -d ' ')"
}
check "tor's push step puts the run's checkout back after adopting an older branch" "$(leave 0)" "0:$start:0"
check "tor's push step puts the run's checkout back and keeps its failure status" "$(leave 3)" "3:$start:0"
check "the tor bump runs are serialised" \
    "$(grep -c -E '^      group: tor-bump$' .github/workflows/tor-bump.yml)" "1"
check "a pin-bump dry run deletes no branch" \
    "$(awk '/^      - name: / { s = ($0 ~ /Delete bump branches/) } s && /^        if: inputs.dry_run != true$/ { print "guarded" }' .github/workflows/pin-bump.yml)" "guarded"
exit "$fail"
