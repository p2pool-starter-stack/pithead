# shellcheck shell=bash
SB_PROOF_REQUIRED="journal/all.log journal/kernel.log journal/boots.txt host.txt doctor.json status/monerod.json status/tari.json status/p2pool.json tor/control.txt tor/state-guards.txt tor.txt network/ip-addr.txt network/ip-route.txt time/timedatectl.txt containers/ps-a.txt containers/images.txt rauc.txt rauc-detailed.txt network/networkctl.txt network/resolvectl.txt network/nft-ruleset.txt time/sync-units.txt dashboard-history.jsonl boot-slot.txt coredumps.txt caddy/access.log state-markers.txt"
SB_PROOF_UNITS="pithead-boot.service pithead-boot-version.service pithead-address-watch.service pithead-miner-recovery.service dashboard.service caddy.service tor.service monerod.service tari.service p2pool.service xmrig-proxy.service docker-proxy.service docker-control.service xmrig.service rauc.service"

_sb_state() {
    jq -r --arg p "$2" '[.files[]? | select(.path == $p) | .state // "none"] | join(",")' "$1" 2>/dev/null
}

_sb_unit_logs() {
    local dir="$1" manifest="$1/manifest.json" unit f rel state rc=0
    for unit in $SB_PROOF_UNITS; do
        [ -e "$dir/logs/$unit.log" ] || {
            echo "logs/$unit.log is missing"
            rc=1
        }
    done
    for f in "$dir"/logs/*.log; do
        [ -e "$f" ] || continue
        rel=${f#"$dir"/}
        state=$(_sb_state "$manifest" "$rel")
        if [ -z "$state" ]; then
            echo "$rel is not listed in the manifest"
            rc=1
        elif [ -s "$f" ]; then
            case "$state" in ok | journal_short) ;; *)
                echo "$rel has entries but the manifest records it as $state"
                rc=1
                ;;
            esac
        else
            case "$state" in empty | missing) ;; *)
                echo "$rel is empty and the manifest records it as $state, not empty or missing"
                rc=1
                ;;
            esac
        fi
    done
    return "$rc"
}

_sb_step_recorded() {
    jq -e --arg s "$2" '.failures | map(select(.step == $s)) | length > 0' "$1" >/dev/null 2>&1
}

_sb_step_failed() {
    jq -e --arg s "$2" '.failures | map(select(.step == $s and (.status == "failed" or .status == "timeout"))) | length > 0' "$1" >/dev/null 2>&1
}

support_bundle_verdict() {
    local dir="$1" mode="$2" in_mark="$3" before="$4" after="$5" canaries="$6" ctr_mark="$7" ctr_file="$8" manifest="$1/manifest.json" rel n=0 line rc=0 state
    if ! { [ -s "$manifest" ] && jq -e '.manifest_version == 1 and (.files | length > 0)' "$manifest" >/dev/null 2>&1; }; then
        echo "manifest.json is missing, empty or not a version 1 manifest"
        return 1
    fi
    for rel in $SB_PROOF_REQUIRED; do
        state=$(_sb_state "$manifest" "$rel")
        [ -n "$state" ] || {
            echo "$rel is not listed in the manifest"
            rc=1
        }
        if [ ! -e "$dir/$rel" ]; then
            echo "$rel is missing"
            rc=1
        elif [ ! -s "$dir/$rel" ] && { [ "$state" != empty ] || _sb_step_recorded "$manifest" "$rel"; }; then
            echo "$rel is empty and the manifest does not record it as an empty window without a failed step"
            rc=1
        fi
    done
    _sb_unit_logs "$dir" || rc=1
    grep -qF -- "--rpc-login [redacted]" < <(grep -F -- "$in_mark" "$dir/journal/all.log" 2>/dev/null) || {
        echo "the seeded in-window journal line is absent from journal/all.log or its login is not redacted in place"
        rc=1
    }
    grep -qF -- "--rpc-login [redacted]" < <(grep -F -- "$ctr_mark" "$dir/$ctr_file" 2>/dev/null) || {
        echo "the seeded container log line is absent from $ctr_file or its login is not redacted in place"
        rc=1
    }
    case "$(_sb_state "$manifest" "$ctr_file")" in ok | journal_short) ;; *)
        echo "$ctr_file is not listed in the manifest as a collected log"
        rc=1
        ;;
    esac
    grep -qF -- '"sbproof"' "$dir/caddy/access.log" 2>/dev/null || {
        echo "the seeded Caddy access entry is absent from caddy/access.log"
        rc=1
    }
    for line in "$before" "$after"; do
        ! grep -rqF -- "$line" "$dir" 2>/dev/null || {
            echo "a seeded line outside the window is present in the bundle"
            rc=1
        }
    done
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        n=$((n + 1))
        ! grep -rqF -- "$line" "$dir" 2>/dev/null || {
            echo "seeded secret #$n appears in the bundle"
            rc=1
        }
    done <"$canaries"
    [ "$n" -gt 0 ] || {
        echo "no secret was seeded, so redaction was not tested"
        rc=1
    }
    case "$mode" in
    baseline)
        ! _sb_step_recorded "$manifest" tor/control.txt || {
            echo "the baseline manifest records the Tor control step as not healthy"
            rc=1
        }
        ! _sb_step_recorded "$manifest" status/monerod.json || {
            echo "the baseline manifest records the monerod snapshot as not healthy"
            rc=1
        }
        jq -e '.reachable == true' "$dir/status/monerod.json" >/dev/null 2>&1 || {
            echo "the baseline status/monerod.json does not say the node was reachable"
            rc=1
        }
        ;;
    tor-wedged)
        grep -qF -- "Guard in=sbproof bridge_addr=[redacted]" "$dir/tor/state-guards.txt" 2>/dev/null || {
            echo "the seeded Tor state guard line is absent from tor/state-guards.txt"
            rc=1
        }
        _sb_step_failed "$manifest" tor/control.txt || {
            echo "the manifest does not record the Tor control step as failed or timed out"
            rc=1
        }
        ;;
    monerod-stopped)
        _sb_step_failed "$manifest" status/monerod.json || {
            echo "the manifest does not record the monerod snapshot as failed"
            rc=1
        }
        jq -e '.reachable == false' "$dir/status/monerod.json" >/dev/null 2>&1 || {
            echo "status/monerod.json does not say the node was unreachable"
            rc=1
        }
        ;;
    *)
        echo "unknown mode $mode"
        rc=1
        ;;
    esac
    return "$rc"
}
