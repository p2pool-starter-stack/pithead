#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
source "$HERE/../lib/onion-lan-proof.sh"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

drive() {
    (
        # shellcheck disable=SC2034
        OUT_DIR="$T/$2" BASELINE_CONFIG=base
        mkdir -p "$OUT_DIR"
        printf '/live' >"$OUT_DIR/tor"
        printf 0 >"$OUT_DIR/immutable"
        IT_PASS=0 IT_FAIL=0
        it_pass() { IT_PASS=$((IT_PASS + 1)); }
        it_fail() { IT_FAIL=$((IT_FAIL + 1)); }
        it_skip_leg() { :; }
        render_scenario_config() { printf '%s' "$2"; }
        push_config() { printf '%s' "$1" >"$OUT_DIR/config"; }
        wait_status_ok() { :; }
        has_compose_profile() { :; }
        _lan_timer_pause() { :; }
        wait_for() { :; }
        redact() { cat; }
        onion() { if [ "$1" = /live ] || [ "$DEFECT" = same-keys ]; then printf 'live-%s.onion' "$2"; else printf 'moved-%s.onion' "$2"; fi; }
        env_on_box() {
            local dir
            dir=$(cat "$OUT_DIR/tor")
            case "$1" in
            TOR_DATA_DIR) printf '%s' "$dir" ;;
            *_ONION_ADDRESS)
                [ "$DEFECT" != stale-env ] || dir=/live
                local s=${1%_ONION_ADDRESS}
                onion "$dir" "${s,,}"
                ;;
            esac
        }
        pithead() {
            case "$1" in
            apply)
                case "$(cat "$OUT_DIR/config")" in
                tor.data_dir=*) printf /moved >"$OUT_DIR/tor" ;;
                *) printf /live >"$OUT_DIR/tor" ;;
                esac
                ;;
            up)
                [ "$(cat "$OUT_DIR/immutable")" = 1 ] || return 0
                [ "$DEFECT" = degraded-success ] && return 0
                echo "held: requested LAN binding(s) MONERO_RPC_BIND:18081"
                return 3
                ;;
            esac
        }
        rx() {
            local dir
            case "$1" in
            *container_engine*) echo docker ;;
            *lan_guard_container*) echo monerod ;;
            *'id -u'*) echo 1000:1000 ;;
            *'stat -c'*) if [ "$DEFECT" = no-repair ]; then echo 0:0; else echo 1000:1000; fi ;;
            *'test -s'*) echo present ;;
            *'chattr +i'*) printf 1 >"$OUT_DIR/immutable" ;;
            *'chattr -i data/lan-guard'*) printf 0 >"$OUT_DIR/immutable" ;;
            *systemd-run*) : ;;
            *tari-runtime-config*)
                dir=$(cat "$OUT_DIR/tor")
                [ "$DEFECT" != stale-node ] || dir=/live
                local node
                node=$(onion "$dir" tari)
                printf 'public_addresses = ["/onion3/%s:18189"]\n' "${node%.onion}"
                ;;
            *'docker port'*)
                if [ "$(cat "$OUT_DIR/immutable")" = 1 ] && [ "$DEFECT" != lan-open ]; then
                    echo 127.0.0.1:18081
                elif [ "$DEFECT" != unpublished ]; then
                    echo 0.0.0.0:18081
                fi
                ;;
            *itest-tor-moved*rm* | *'rm -rf'*) : ;;
            *'printf %s'*) printf /moved ;;
            *'cat '*)
                dir=/live
                case "$1" in *'/moved/'*) dir=/moved ;; esac
                local s=${1%/hostname*}
                onion "$dir" "${s##*/}"
                ;;
            esac
        }
        DEFECT=$2
        "$1" >/dev/null 2>&1
        printf '%s' "$?"
    )
}

echo "== live Tor move and LAN status proofs fail on the defects they guard (#2951, #5115, #5116) =="
assert_eq "a Tor move that republishes and restores passes" "$(drive run_tor_move_proof good)" 0
assert_eq "an apply that keeps the cached addresses fails the proof" "$(drive run_tor_move_proof stale-env)" 1
assert_eq "a move that serves the same keys fails the proof" "$(drive run_tor_move_proof same-keys)" 1
assert_eq "a running Tari node left on the old address fails the proof" "$(drive run_tor_move_proof stale-node)" 1
stale_report=$(
    rx() {
        case "$1" in
        *hostname*) echo moved-tari.onion ;;
        *) echo 'public_addresses = ["/onion3/live-tari:18189"]' ;;
        esac
    }
    it_fail() { printf '%s' "$*"; }
    _proof_tari_node_onion /moved row
)
assert_eq "a stale node address is reported without printing either address" \
    "$stale_report" "row the running node's public address differs from the served hostname"
assert_eq "a repaired marker and a degraded start that exits 3 pass" "$(drive run_lan_guard_status_proof lan-good)" 0
assert_eq "an unrepaired marker directory fails the proof" "$(drive run_lan_guard_status_proof no-repair)" 1
assert_eq "a node port that is not published after the repair fails the proof" "$(drive run_lan_guard_status_proof unpublished)" 1
assert_eq "a degraded start reported as success fails the proof" "$(drive run_lan_guard_status_proof degraded-success)" 1
assert_eq "a degraded start that stays on the LAN fails the proof" "$(drive run_lan_guard_status_proof lan-open)" 1

printf 'onion and LAN live-proof harness: %s passed, %s failed\n' "$IT_PASS" "$IT_FAIL"
[ "$IT_FAIL" -eq 0 ]
