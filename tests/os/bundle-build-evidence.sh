#!/usr/bin/env bash
# Evidence for the one row five battery legs report identically and none of them read (#2060):
# a bundle build failed, and the assertion names the log path instead of the log. Sourced by
# tests/os/run.sh; uses its indentation idiom. Kept out of failure-evidence.sh so that file's
# ceiling is not the reason this dump has to be small (the zero-container-evidence.sh precedent).
#
# The build runs on the HOST, not the guest, so this is a local file read — no transport, nothing
# to lose when the VM is recycled. That is exactly why the missing payload was expensive: the
# evidence was on the bench the whole time and the row told nobody to look at it.
#
# Three outcomes, three sentences, because "nothing to show" and "nothing went wrong" are
# different facts and a shared sentence would let one read as the other:
#
#   no log file   -> the build command never ran (a missing tool, or a caller that returned early)
#   empty log     -> it ran and wrote nothing
#   log with text -> the tail, which is the failing step: _build_bundle truncates for build-image
#                    and appends for mkbundle, and _build_bundle_stamped appends for both, so the
#                    LAST lines are the last build's — never the first.

BUNDLE_LOG_TAIL="${BUNDLE_LOG_TAIL:-40}"

bundle_build_evidence() { # [log-path]
    local log="${1:-/tmp/os-fault-bundle.log}" total
    if [ ! -e "$log" ]; then
        printf '     no %s at all — the build command never ran\n' "$log"
        return 0
    fi
    if [ ! -s "$log" ]; then
        printf '     %s is empty — the build ran and wrote nothing\n' "$log"
        return 0
    fi
    total=$(wc -l <"$log" | tr -d ' ')
    printf '     --- last %s of %s lines of %s ---\n' "$BUNDLE_LOG_TAIL" "$total" "$log"
    tail -n "$BUNDLE_LOG_TAIL" "$log" | _bundle_mask | sed 's/^/     | /'
}

_bundle_mask() {
    local line host prefix rest tail addr needle
    host=${PITHEAD_REGISTRY:-}
    host=${host%%/*}
    case "$host" in
    *:*) host=${host%:*} ;;
    esac
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "${PITHEAD_REGISTRY_CA:-}" ] || line=${line//"$PITHEAD_REGISTRY_CA"/'<registry-ca>'}
        [ -z "${PITHEAD_REGISTRY_COSIGN_PUB:-}" ] || line=${line//"$PITHEAD_REGISTRY_COSIGN_PUB"/'<registry-cosign-pub>'}
        [ -z "${PITHEAD_REGISTRY:-}" ] || line=${line//"$PITHEAD_REGISTRY"/'<registry>'}
        [ -z "$host" ] || line=${line//"$host"/'<registry>'}
        prefix=''
        rest=$line
        while [[ $rest == *'lookup '*' on '* ]]; do
            tail=${rest#*'lookup '*' on '}
            prefix+=${rest%"$tail"}
            addr=${tail%%[[:space:]]*}
            rest=${tail#"$addr"}
            prefix+='<address>'
        done
        line="$prefix$rest"
        for needle in 'dial tcp ' 'dial tcp: ' 'dial udp ' 'dial udp: ' 'read udp ' 'write udp ' 'read tcp ' 'write tcp '; do
            prefix=''
            rest=$line
            while [[ $rest == *"$needle"* ]]; do
                tail=${rest#*"$needle"}
                prefix+=${rest%"$tail"}
                rest=$tail
                addr=${rest%%[[:space:]]*}
                if [ -n "$addr" ] && [ "$addr" != 'lookup' ]; then
                    rest=${rest#"$addr"}
                    prefix+='<address>'
                fi
            done
            line="$prefix$rest"
        done
        printf '%s\n' "$line"
    done
}

_bundle_build_evidence_self_test() {
    local f=0 dir out
    dir=$(mktemp -d) || return 1
    out=$(bundle_build_evidence "$dir/absent.log")
    case "$out" in *'never ran'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *empty* | *'---'*) f=$((f + 1)) ;; esac
    : >"$dir/empty.log"
    out=$(bundle_build_evidence "$dir/empty.log")
    case "$out" in *'ran and wrote nothing'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'never ran'* | *'---'*) f=$((f + 1)) ;; esac
    seq 1 100 | sed 's/^/line /' >"$dir/full.log"
    out=$(BUNDLE_LOG_TAIL=5 bundle_build_evidence "$dir/full.log")
    case "$out" in *'| line 100'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'line 1 '* | *'| line 1'$'\n'*) f=$((f + 1)) ;; esac
    case "$out" in *'last 5 of 100 lines'*) ;; *) f=$((f + 1)) ;; esac
    {
        printf 'the image will provision from bench.invalid:5000 (TLS, CA /srv/pki/bench-ca.crt)\n'
        printf 'Error: initializing source docker://bench.invalid:5000/pithead-dashboard:v9: no route\n'
        printf 'unrelated line naming ghcr.io/p2pool-starter-stack/pithead-dashboard:v9\n'
    } >"$dir/reg.log"
    out=$(PITHEAD_REGISTRY=bench.invalid:5000 PITHEAD_REGISTRY_CA=/srv/pki/bench-ca.crt \
        bundle_build_evidence "$dir/reg.log")
    case "$out" in *bench.invalid*) f=$((f + 1)) ;; esac
    case "$out" in */srv/pki/bench-ca.crt*) f=$((f + 1)) ;; esac
    case "$out" in *'<registry>/pithead-dashboard:v9'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'<registry-ca>'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'ghcr.io/p2pool-starter-stack/pithead-dashboard:v9'*) ;; *) f=$((f + 1)) ;; esac
    out=$(bundle_build_evidence "$dir/reg.log")
    case "$out" in *bench.invalid:5000/pithead-dashboard:v9*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'<registry>'*) f=$((f + 1)) ;; esac
    local reg
    for reg in 'bench.invalid:5000' 'a|b:5000' 'a&b:5000' 'a\b:5000' 'reg[1]:5000' 'r*g:5000' \
        'reg?:5000' 'a b:5000' 'a.c:5000'; do
        {
            printf 'pull failed: %s/pithead-dashboard:v9\n' "$reg"
            printf 'unrelated ghcr.io/p2pool-starter-stack line\n'
        } >"$dir/hostile.log"
        out=$(PITHEAD_REGISTRY="$reg" bundle_build_evidence "$dir/hostile.log")
        case "$out" in *"$reg"*) f=$((f + 1)) ;; esac
        case "$out" in *'<registry>/pithead-dashboard:v9'*) ;; *) f=$((f + 1)) ;; esac
        case "$out" in *'ghcr.io/p2pool-starter-stack line'*) ;; *) f=$((f + 1)) ;; esac
        case "$out" in *'--- last '*) ;; *) f=$((f + 1)) ;; esac
    done
    {
        printf 'lookup bench.invalid on 192.0.2.10:53: no such host\n'
        printf 'dial tcp 192.0.2.10:5000: connect: connection refused\n'
        printf 'lookup other.invalid on 198.51.100.20:53: no such host\n'
        printf 'dial tcp: lookup other.invalid on 198.51.100.20:53: no such host\n'
        printf 'dial tcp [2001:db8::1]:5000: connect: connection refused\n'
        printf 'dial tcp 192.0.2.30:5000: refused; dial tcp 192.0.2.31:5000: refused\n'
        printf 'lookup a.invalid on 192.0.2.32:53: i/o timeout; lookup b.invalid on 192.0.2.33:53: read on socket\n'
        printf 'lookup c.invalid on 192.0.2.34:53: read udp 203.0.113.5:4000->192.0.2.34:53: i/o timeout\n'
        printf 'write udp 203.0.113.6:1->192.0.2.35:53; read tcp 203.0.113.7:2->192.0.2.36:443; write tcp 203.0.113.8:3->192.0.2.37:443\n'
        printf 'unrelated line naming ghcr.io/p2pool-starter-stack/pithead-dashboard:v9\n'
    } >"$dir/resolver.log"
    out=$(PITHEAD_REGISTRY=bench.invalid:5000 bundle_build_evidence "$dir/resolver.log")
    case "$out" in *bench.invalid*) f=$((f + 1)) ;; esac
    case "$out" in *192.0.2.10*) f=$((f + 1)) ;; esac
    case "$out" in *198.51.100.20*) f=$((f + 1)) ;; esac
    case "$out" in *192.0.2.3*) f=$((f + 1)) ;; esac
    case "$out" in *203.0.113.*) f=$((f + 1)) ;; esac
    case "$out" in *2001:db8::1*) f=$((f + 1)) ;; esac
    case "$out" in *'<address>'*) ;; *) f=$((f + 1)) ;; esac
    case "$out" in *'ghcr.io/p2pool-starter-stack/pithead-dashboard:v9'*) ;; *) f=$((f + 1)) ;; esac
    printf 'CA /srv/bench.invalid/ca.crt key /srv/bench.invalid/cosign.pub\n' >"$dir/paths.log"
    out=$(PITHEAD_REGISTRY=bench.invalid:5000 PITHEAD_REGISTRY_CA=/srv/bench.invalid/ca.crt \
        PITHEAD_REGISTRY_COSIGN_PUB=/srv/bench.invalid/cosign.pub bundle_build_evidence "$dir/paths.log")
    case "$out" in *'CA <registry-ca> key <registry-cosign-pub>'*) ;; *) f=$((f + 1)) ;; esac
    printf 'lookup bench.invalid on 192.0.2.40:53: dial udp 192.0.2.40:53: unreachable; dial udp: 192.0.2.41:53\n' >"$dir/ns.log"
    out=$(PITHEAD_REGISTRY=bench.invalid/ops bundle_build_evidence "$dir/ns.log")
    case "$out" in *bench.invalid* | *192.0.2.4*) f=$((f + 1)) ;; esac
    rm -rf "$dir"
    [ "$f" -eq 0 ] || {
        printf 'bundle-build-evidence self-test FAILED: %s checks\n' "$f"
        return 1
    }
    printf 'bundle-build-evidence self-test passed\n'
}

if [ "${BASH_SOURCE[0]}" = "${0}" ] && [ "${1:-}" = --self-test ]; then
    set -uo pipefail
    _bundle_build_evidence_self_test
fi
