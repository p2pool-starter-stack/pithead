#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOCKERFILE="${TOR_DOCKERFILE:-$ROOT/build/tor/Dockerfile}"
ALPINE_BRANCH_RE='^[0-9]+\.[0-9]+$'
VERSION_RE='^[0-9]+(\.[0-9]+)+-r[0-9]+$'
MIN_RE='^[0-9]+(\.[0-9]+)+$'

alpine_branch() {
    local branch
    branch="$(sed -nE 's/^FROM[[:space:]]+alpine:([0-9][0-9.]*)(@[^[:space:]]+)?[[:space:]]*$/\1/p' "$DOCKERFILE" | head -1)"
    [[ "$branch" =~ $ALPINE_BRANCH_RE ]] || {
        echo "no Alpine minor version tag on the FROM line of $DOCKERFILE" >&2
        return 1
    }
    printf '%s' "$branch"
}

index_url() {
    if [ -n "${TOR_APKINDEX_URL:-}" ]; then
        printf '%s' "$TOR_APKINDEX_URL"
        return
    fi
    printf 'https://dl-cdn.alpinelinux.org/alpine/v%s/community/x86_64/APKINDEX.tar.gz' "$(alpine_branch)"
}

current_pin() {
    [ "$(grep -cE '(^|[^[:alnum:]_${])TOR_VERSION=' "$DOCKERFILE")" = 1 ] || return 1
    sed -n 's/^ARG TOR_VERSION=//p' "$DOCKERFILE"
}

index_tor_version() {
    awk 'BEGIN { RS = ""; FS = "\n" }
        { pkg = ""; ver = ""
          for (i = 1; i <= NF; i++) {
              if ($i ~ /^P:/) pkg = substr($i, 3)
              if ($i ~ /^V:/) ver = substr($i, 3)
          }
          if (pkg == "tor") { found++; tor = ver } }
        END { if (found == 1) print tor }'
}

newer_than() {
    local newest
    [ "$1" != "$2" ] || return 1
    newest="$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" || return 2
    [ "$newest" = "$1" ]
}

min_pin() {
    sed -n 's/^ARG TOR_MIN_VERSION=//p' "$DOCKERFILE" | head -1
}

below_floor() {
    local floor
    floor="$(min_pin)"
    [ -n "$floor" ] || return 1
    [[ "$floor" =~ $MIN_RE ]] || return 0
    [ "$(printf '%s\n%s\n' "${1%-r*}" "$floor" | sort -V | head -1)" != "$floor" ]
}

apply_pin() {
    local version="$1" tmp
    [[ "$version" =~ $VERSION_RE ]] || {
        echo "refusing malformed version '$version'" >&2
        return 1
    }
    current_pin >/dev/null || {
        echo "refusing $version: $DOCKERFILE does not set TOR_VERSION exactly once" >&2
        return 1
    }
    if below_floor "$version"; then
        echo "refusing $version: below the floor $(min_pin) in $DOCKERFILE" >&2
        return 1
    fi
    tmp="$(mktemp)"
    sed "s/^ARG TOR_VERSION=.*/ARG TOR_VERSION=${version}/" "$DOCKERFILE" >"$tmp"
    cat "$tmp" >"$DOCKERFILE"
    rm -f "$tmp"
    [ "$(current_pin)" = "$version" ]
}

superseded() {
    local want="${1:-}"
    jq -r --arg want "$want" '
        def trusted: (.author.login // "") as $l | ($l | sub("^app/"; "") | sub("\\[bot\\]$"; "")) == "github-actions" or $l == "app/pithead-developer" or $l == "pithead-developer[bot]";
        def ours: ((.headRefName // "") | startswith("bot/tor-")) and (.isCrossRepository // false | not);
        (map(select(trusted and ours and .headRefName == $want)) | .[0].headRefName // "") as $keep |
        map(select(trusted and ours))[] |
        [ (.number | tostring), .headRefName, (if .headRefName == $keep then "keep" else "close" end) ] | @tsv'
}

detect() {
    local current latest branch url newer=0
    current="$(current_pin)" || current=""
    [[ "$current" =~ $VERSION_RE ]] || {
        echo "no valid TOR_VERSION pin in $DOCKERFILE" >&2
        return 1
    }
    branch="$(alpine_branch)"
    url="$(index_url)"
    latest="$(curl -fsSL --proto '=https' --proto-redir '=https' --max-filesize 20000000 --connect-timeout 20 --max-time 60 --retry 3 --retry-max-time 120 "$url" | tar -xzO APKINDEX | index_tor_version)"
    [[ "$latest" =~ $VERSION_RE ]] || {
        printf 'APKINDEX did not carry exactly one valid tor version: %q\n' "$latest" >&2
        return 1
    }
    newer_than "$latest" "$current" || newer=$?
    [ "$newer" -lt 2 ] || {
        echo "could not compare tor $latest with $current" >&2
        return 1
    }
    if [ "$newer" -eq 0 ]; then
        printf 'stale=true\ncurrent=%s\nlatest=%s\nbranch=%s\n' "$current" "$latest" "$branch"
    else
        printf 'stale=false\ncurrent=%s\nlatest=%s\nbranch=%s\n' "$current" "$latest" "$branch"
    fi
}

self_test() {
    local fail=0 t d out
    t="$(mktemp -d)"
    trap 'rm -rf "$t"' RETURN
    check() {
        if [ "$2" = "$3" ]; then
            echo "ok   $1"
        else
            echo "FAIL $1: got '$2', want '$3'"
            fail=1
        fi
    }
    printf 'C:x\nP:tor-doc\nV:9.9.9-r0\n\nC:y\nP:tor\nV:0.4.9.18-r1\n\nC:z\nP:torsocks\nV:9.9.9-r0\n' >"$t/index"
    check "index parse picks only the tor package" "$(index_tor_version <"$t/index")" "0.4.9.18-r1"
    check "two tor records are no answer" "$(printf 'P:tor\nV:0.4.9.18-r1\n\nP:tor\nV:0.4.9.18-r1\n' | index_tor_version)" ""
    check "index without tor yields nothing" "$(printf 'P:tor-doc\nV:1-r0\n' | index_tor_version)" ""
    newer_than 0.4.9.18-r0 0.4.9.17-r0 && d=newer || d=not
    check "a higher version is newer" "$d" newer
    newer_than 0.4.9.9-r0 0.4.9.17-r0 && d=newer || d=not
    check "version order is numeric, not lexical" "$d" not
    newer_than 0.4.9.17-r0 0.4.9.17-r0 && d=newer || d=not
    check "an equal version is not newer" "$d" not
    newer_than 0.4.9.17-r1 0.4.9.17-r0 && d=newer || d=not
    check "a higher revision is newer" "$d" newer
    printf 'FROM alpine:3.24@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6\nARG TOR_VERSION=0.4.9.17-r0\nRUN x "tor=${TOR_VERSION}"\n' >"$t/Dockerfile"
    check "the Alpine branch comes from the FROM tag" "$(DOCKERFILE="$t/Dockerfile" alpine_branch)" "3.24"
    printf 'FROM alpine:9.99@sha256:abc\nARG TOR_VERSION=0.4.9.17-r0\n' >"$t/Dockerfile-99"
    check "the index URL names the pinned Alpine branch" \
        "$(DOCKERFILE="$t/Dockerfile-99" TOR_APKINDEX_URL="" index_url)" \
        "https://dl-cdn.alpinelinux.org/alpine/v9.99/community/x86_64/APKINDEX.tar.gz"
    check "TOR_APKINDEX_URL overrides the derived index URL" \
        "$(TOR_APKINDEX_URL="file:///fixture/APKINDEX.tar.gz" index_url)" "file:///fixture/APKINDEX.tar.gz"
    printf 'FROM alpine@sha256:abc\nARG TOR_VERSION=0.4.9.17-r0\n' >"$t/Dockerfile-untagged"
    check "an untagged Alpine base is refused" \
        "$(DOCKERFILE="$t/Dockerfile-untagged" alpine_branch 2>/dev/null && echo accepted || echo refused)" refused
    printf 'FROM alpine:latest\nARG TOR_VERSION=0.4.9.17-r0\n' >"$t/Dockerfile-latest"
    check "a rolling Alpine tag is refused" \
        "$(DOCKERFILE="$t/Dockerfile-latest" alpine_branch 2>/dev/null && echo accepted || echo refused)" refused
    DOCKERFILE="$t/Dockerfile"
    apply_pin 0.4.9.18-r1
    out="$(cat "$t/Dockerfile")"
    check "apply_pin rewrites only the pin line" "$out" \
        $'FROM alpine:3.24@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6\nARG TOR_VERSION=0.4.9.18-r1\nRUN x "tor=${TOR_VERSION}"'
    check "apply_pin refuses a malformed version" "$(apply_pin '1; rm -rf /' 2>/dev/null && echo applied || echo refused)" refused
    check "refusal leaves the file untouched" "$(current_pin)" "0.4.9.18-r1"
    for d in 'ARG TOR_VERSION=0.1.0-r0' 'ARG TOR_VERSION=' 'arg  TOR_VERSION=0.1.0-r0'; do
        printf 'FROM alpine:3.24\nARG TOR_VERSION=0.4.9.17-r0\n%s\n' "$d" | tee "$t/twice" >"$t/twice.before"
        check "apply_pin refuses a second '$d'" "$(DOCKERFILE="$t/twice" apply_pin 0.4.9.18-r1 2>/dev/null && echo applied || echo refused)" refused
        check "a refused second '$d' leaves the file untouched" "$(cat "$t/twice")" "$(cat "$t/twice.before")"
    done
    printf 'FROM alpine:3.24@sha256:abc\nARG TOR_VERSION=0.4.9.17-r0\nARG TOR_MIN_VERSION=0.4.9.17\nRUN x "tor=${TOR_VERSION}"\n' >"$t/Dockerfile-floor"
    check "apply_pin refuses a version below the Dockerfile floor (#4263)" \
        "$(DOCKERFILE="$t/Dockerfile-floor" apply_pin 0.4.9.16-r0 2>/dev/null && echo applied || echo refused)" refused
    check "a refused floor violation leaves the pin untouched" \
        "$(DOCKERFILE="$t/Dockerfile-floor" current_pin)" "0.4.9.17-r0"
    check "apply_pin accepts a revision bump at the floor (#4263)" \
        "$(DOCKERFILE="$t/Dockerfile-floor" apply_pin 0.4.9.17-r1 2>/dev/null && echo applied || echo refused)" applied
    check "apply_pin accepts a version above the floor (#4263)" \
        "$(DOCKERFILE="$t/Dockerfile-floor" apply_pin 0.4.9.18-r1 2>/dev/null && echo applied || echo refused)" applied
    check "the floor line survives a pin rewrite (#4263)" \
        "$(DOCKERFILE="$t/Dockerfile-floor" min_pin)" "0.4.9.17"
    check "a malformed floor refuses every version (#4263)" "$(
        sed 's/^ARG TOR_MIN_VERSION=.*/ARG TOR_MIN_VERSION=not-a-version/' "$t/Dockerfile-floor" >"$t/Dockerfile-badfloor"
        DOCKERFILE="$t/Dockerfile-badfloor" apply_pin 0.4.9.18-r1 2>/dev/null && echo applied || echo refused
    )" refused
    DOCKERFILE="$t/Dockerfile"
    printf '[{"number":1,"headRefName":"bot/tor-0.4.9.18-r1","author":{"login":"app/github-actions"}},{"number":2,"headRefName":"bot/tor-0.4.9.17-r0","author":{"login":"github-actions[bot]"}},{"number":3,"headRefName":"bot/tor-9.9.9-r0","author":{"login":"github-actions"}},{"number":4,"headRefName":"bot/tor-8.8.8-r0","author":{"login":"app/dependabot"}},{"number":5,"headRefName":"bot/tor-7.7.7-r0","author":{"login":"some-human"}},{"number":6,"headRefName":"feature/tor-idea","author":{"login":"app/github-actions"}},{"number":7,"headRefName":null,"author":{"login":"app/github-actions"}}]' >"$t/prs.json"
    check "superseded keeps only the want head across all three author shapes" \
        "$(superseded bot/tor-0.4.9.18-r1 <"$t/prs.json")" \
        $'1\tbot/tor-0.4.9.18-r1\tkeep\n2\tbot/tor-0.4.9.17-r0\tclose\n3\tbot/tor-9.9.9-r0\tclose'
    check "superseded with a want nothing serves keeps none" \
        "$(superseded bot/tor-0.4.9.99-r0 <"$t/prs.json" | grep -cF keep)" "0"
    check "superseded with no want closes every own head" \
        "$(superseded '' <"$t/prs.json" | wc -l | tr -d ' ')" "3"
    check "superseded excludes foreign authors, foreign heads and null refs" \
        "$(superseded bot/tor-0.4.9.18-r1 <"$t/prs.json" | grep -cE '^[4567]')" "0"
    check "superseded on an empty list prints nothing" \
        "$(printf '[]' | superseded bot/tor-0.4.9.18-r1 | wc -l | tr -d ' ')" "0"
    check "superseded treats the developer App's bump PRs as its own" \
        "$(printf '[{"number":8,"headRefName":"bot/tor-0.4.9.18-r1","author":{"login":"app/pithead-developer"}},{"number":9,"headRefName":"bot/tor-0.4.9.17-r0","author":{"login":"pithead-developer[bot]"}}]' | superseded bot/tor-0.4.9.18-r1)" \
        $'8\tbot/tor-0.4.9.18-r1\tkeep\n9\tbot/tor-0.4.9.17-r0\tclose'
    check "superseded skips PRs from forks and a bare login that only looks like the App" \
        "$(printf '[{"number":13,"headRefName":"bot/tor-0.4.9.18-r1","author":{"login":"app/pithead-developer"},"isCrossRepository":true},{"number":14,"headRefName":"bot/tor-0.4.9.17-r0","author":{"login":"pithead-developer"}}]' | superseded bot/tor-0.4.9.18-r1 | wc -l | tr -d ' ')" "0"
    check "superseded never touches the developer App's other PRs" \
        "$(printf '[{"number":10,"headRefName":"fix/tor-egress","author":{"login":"app/pithead-developer"}},{"number":11,"headRefName":"agent/bot/tor-0.4.9.18-r1","author":{"login":"app/pithead-developer"}},{"number":12,"headRefName":"bot/monero-v0.18.5.4","author":{"login":"app/pithead-developer"}}]' | superseded '' | wc -l | tr -d ' ')" "0"
    [ "$fail" = 0 ] && echo "tor-bump self-test OK"
    return "$fail"
}

case "${1:-}" in
detect) detect ;;
apply) apply_pin "${2:?usage: tor-bump.sh apply VERSION}" ;;
superseded) superseded "${2:-}" ;;
--self-test) self_test ;;
*)
    echo "usage: tor-bump.sh detect | apply VERSION | superseded [WANT] | --self-test" >&2
    exit 2
    ;;
esac
