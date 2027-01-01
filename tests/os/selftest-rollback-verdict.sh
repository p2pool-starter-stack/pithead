#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/rollback-verdict.sh
. "$HERE/rollback-verdict.sh"

good='{"step":"idle","verdict":{"outcome":"rolled_back","from":"2.0.1","to":"2.0.2","blocking":["container dashboard: unhealthy"]}}'
rollback_verdict_check "$good" "container dashboard"

must_fail() {
    if rollback_verdict_check "$1" "$2" >/dev/null; then
        echo "accepted: $1" >&2
        exit 1
    fi
}
must_fail '{"verdict":{"outcome":"updated","blocking":["container dashboard"]}}' "container dashboard"
must_fail '{"verdict":{"outcome":"rolled_back"}}' "container dashboard"
must_fail '{"verdict":{"outcome":"rolled_back","blocking":[]}}' "container dashboard"
must_fail '{"verdict":{"outcome":"rolled_back","blocking":["",null]}}' "container dashboard"
must_fail '{"verdict":{"outcome":"rolled_back","blocking":["doctor: cert"]}}' "container dashboard"
must_fail '' "container dashboard"
must_fail 'not json' "container dashboard"

flag='{"from":"2.0.1","to":"2.0.2","blocking":["container dashboard: unhealthy","doctor: x"]}'
rollback_blocking_check "$flag" . "container dashboard"
for bad_flag in '{"to":"2.0.2"}' '{"blocking":[]}' '{"blocking":["doctor: x"]}' 'junk'; do
    if rollback_blocking_check "$bad_flag" . "container dashboard" >/dev/null; then
        echo "accepted flag: $bad_flag" >&2
        exit 1
    fi
done

dashboard_curl() { printf '%s' "$served"; }
served='text Blocked by: text'
rollback_banner_served 192.0.2.1
served='return "no cause named";'
if rollback_banner_served 192.0.2.1; then
    echo "banner module without Blocked by accepted" >&2
    exit 1
fi
unset -f dashboard_curl

_ssh() { printf 'out(%s)\n' "$1"; }
dest=$(mktemp)
trap 'rm -f "$dest"' EXIT
rollback_evidence "$dest"
for section in verdict in-flight grubenv doctor "pithead-boot journal (previous boot)"; do
    grep -qF "== $section" "$dest"
done
for want in \
    'out(cat /data/pithead/data/control/results/os-update-state.json)' \
    'out(cat /data/pithead/data/os-update/in-flight.json)' \
    'out(grub-editenv /boot/efi/grub/grubenv list)' \
    'out(cd /data/pithead && PITHEAD_ENGINE=podman ./pithead doctor --json)' \
    'out(journalctl -u pithead-boot -b -1' \
    'out(journalctl -u pithead-boot -b 0'; do
    grep -qF "$want" "$dest" || {
        echo "missing guest command: $want" >&2
        exit 1
    }
done
_ssh() { timeout "$SSH_TIMEOUT" sleep 60; }
started=$SECONDS
ROLLBACK_EVIDENCE_TIMEOUT=2 rollback_evidence "$dest"
[ $((SECONDS - started)) -le 10 ] || {
    echo "a stalled guest held failure collection for $((SECONDS - started))s" >&2
    exit 1
}
grep -qF 'read stopped after 2s' "$dest" && [ "$(grep -c 'not collected: the evidence deadline has passed' "$dest")" -ge 4 ] || {
    echo "a stalled read or an uncollected section was not named: $(cat "$dest")" >&2
    exit 1
}
planted=PLANTED7f3a
address=4$(printf 'A%.0s' {1..79})
for cut in 124 255; do
    _ssh() {
        case "$1" in
        journalctl*'-o short-unix'*) printf '1798329767.123456 pithead pithead-boot[9]: gate wait\n' ;;
        journalctl*) printf 'Dec 26 18:08:12 pithead pithead-boot[9]: gate wait\n' ;;
        esac
        printf 'image caddy:2.11.9@sha256:0123456789abcdef\n'
        printf 'node %s at 192.0.2.7\n' "http://operator:$planted@node.invalid:18081" "http://operator:a/$planted@node.invalid" "http://operator:a@$planted@node.invalid" "operator:$planted@node.invalid"
        printf '%s' "$address"
        return "$cut"
    }
    rollback_evidence "$dest.$cut"
    [ "$(grep -c '^node \[redacted\]@\[redacted-host\]' "$dest.$cut")" = 24 ] &&
        [ "$(grep -cF '1798329767.123456 pithead pithead-boot[9]: gate wait' "$dest.$cut")" = 2 ] &&
        [ "$(grep -cF 'caddy:2.11.9@sha256:0123456789abcdef' "$dest.$cut")" = 6 ] || {
        echo "an evidence line, its time or an image digest was dropped instead of redacted: $(cat "$dest.$cut")" >&2
        exit 1
    }
    cat "$dest.$cut" >>"$dest"
    rm -f "$dest.$cut"
done
flag="{\"blocking\":[\"node http://operator:$planted@192.0.2.7:18081 down\"]}"
rollback_blocking_check "$flag" . "container dashboard" >>"$dest" && exit 1
if grep -E "$planted|operator|node\.invalid|192\.0\.2\.7|AAAA" "$dest" >&2; then
    echo "evidence kept URL userinfo, a host, an address or a cut wallet" >&2
    exit 1
fi
echo "rollback verdict helpers: ok"
