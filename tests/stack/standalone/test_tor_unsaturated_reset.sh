#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/pithead-tor-unsaturated.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# shellcheck source=lib/pithead/02e-tor-recovery.sh
source "$ROOT/lib/pithead/02e-tor-recovery.sh"
# shellcheck source=lib/pithead/02f-tor-recovery-reasons.sh
source "$ROOT/lib/pithead/02f-tor-recovery-reasons.sh"
# shellcheck source=lib/pithead/22a-config-document.sh
source "$ROOT/lib/pithead/22a-config-document.sh"
# shellcheck source=lib/pithead/49-control-request-loop.sh
source "$ROOT/lib/pithead/49-control-request-loop.sh"
# shellcheck source=lib/pithead/48b-control-power-verbs.sh
source "$ROOT/lib/pithead/48b-control-power-verbs.sh"
# shellcheck source=lib/pithead/48b-control-tor-recover.sh
source "$ROOT/lib/pithead/48b-control-tor-recover.sh"
bundle_redact_log() { cat; }
mkdir -p "$WORK/tor/p2pool" "$WORK/control/audit" "$WORK/control/results" "$WORK/bin"
printf 'identity\n' >"$WORK/tor/p2pool/hs_ed25519_secret_key"
unsaturated() { printf 'CircuitBuildAbandonedCount 3\nTotalBuildTimes 1000\n' >"$WORK/tor/state"; }
unsaturated
sudo() {
    [ "${1:-}" != -n ] || shift
    "$@"
}
sleep() { :; }
log() { printf '%s\n' "$*" >>"$WORK/log"; }
warn() { printf '%s\n' "$*"; }
require_deployed() { :; }
mutation_lock_acquire() { _PITHEAD_LOCK_OWNED=1; }
mutation_lock_release() { :; }
control_audit() { printf '%s\n' "$5" >>"$WORK/audit"; }
control_write_result() {
    printf '%s\n' "$3" >"$1/$2.json"
    cp "$1/$2.json" "$WORK/result"
}
tor_recovery_mount() { printf '%s\n' "$WORK/tor"; }
env_get() {
    case "$1" in
    CONTROL_DIR) printf '%s\n' "$WORK/control" ;;
    TOR_AUTO_HEAL) printf 'true\n' ;;
    NETWORK_PREFIX) printf '172.28.0\n' ;;
    esac
}
docker() {
    case "$*" in
    'compose stop tor') : >"$WORK/stopped" ;;
    'compose start tor') rm -f "$WORK/stopped" ;;
    'compose restart monerod') printf 'monerod\n' >>"$WORK/redials" && [ "${REDIAL_FAIL:-}" != monerod ] ;;
    'compose restart tari') printf 'tari\n' >>"$WORK/redials" && [ "${REDIAL_FAIL:-}" != tari ] ;;
    'inspect tari --format {{.State.Running}}') printf '%s\n' "${TARI_RUNNING:-true}" ;;
    'inspect monerod --format {{.State.Running}}') [ "${MONEROD_ABSENT:-0}" = 0 ] && printf 'true\n' ;;
    'ps -a --format {{.Names}}') printf 'tor\n' ;;
    *'.State.Running'*) if [ -e "$WORK/stopped" ]; then printf 'false\n'; else printf 'true\n'; fi ;;
    *'.State.Health.Status'*) printf 'healthy\n' ;;
    esac
}
tor_recovery_info() { printf '{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":3}\n'; }
tor_recovery_bootstrap_persistent() { return 1; }
cat >"$WORK/bin/curl" <<'SH'
#!/bin/sh
[ "${EGRESS:-down}" = up ] && exit 0
exit 1
SH
chmod +x "$WORK/bin/curl"
PATH="$WORK/bin:$PATH"
export EGRESS=down

echo "== no reason holds on a healthy control port =="
tor_recovery_circuit_status() { printf 'circuit-established=1 pending=2\n'; }
if tor_recover check; then exit 1; fi
tor_recovery_circuit_status() { printf 'circuit-established=1 pending=%s\n' "$((TOR_RECOVERY_PENDING_LIMIT - 1))"; }
if tor_recover check; then exit 1; fi
tor_recovery_circuit_status() { return 1; }
if tor_recover check; then exit 1; fi

echo "== a wedged control port is a reset reason while egress is down =="
tor_recovery_circuit_status() { printf 'circuit-established=0 pending=0\n'; }
tor_recover check
grep -q 'reset reason: circuits-pending' "$WORK/log"
tor_recovery_circuit_status() { printf 'circuit-established=1 pending=%s\n' "$TOR_RECOVERY_PENDING_LIMIT"; }
tor_recover check
EGRESS=up
if tor_recover check; then exit 1; fi
EGRESS=down

echo "== an oversized pending count is not accepted as evidence =="
tor_recovery_circuit_status() { printf 'circuit-established=0 pending=1234567\n'; }
if tor_recover check; then exit 1; fi

echo "== the control port must stay wedged across both samples =="
rm -f "$WORK/samples"
tor_recovery_circuit_status() {
    if [ -e "$WORK/samples" ]; then printf 'circuit-established=1 pending=0\n'; else
        : >"$WORK/samples"
        printf 'circuit-established=0 pending=0\n'
    fi
}
if tor_recover check; then exit 1; fi

echo "== a bootstrap stall needs the same progress in both samples =="
(
    source "$ROOT/lib/pithead/02f-tor-recovery-reasons.sh"
    samples="$WORK/progress"
    persistent=tor_recovery_bootstrap_persistent
    rm -f "$samples"
    tor_recovery_bootstrap_sample() {
        if [ -e "$samples" ]; then echo "tor-id bootstrap${SECOND}-no-circuit"; else
            : >"$samples"
            echo "tor-id bootstrap45-no-circuit"
        fi
    }
    if SECOND=60 "$persistent"; then exit 1; fi
    rm -f "$samples"
    SECOND=45 "$persistent"
)

echo "== a persistent bootstrap stall is a reset reason =="
tor_recovery_circuit_status() { return 1; }
tor_recovery_bootstrap_persistent() { printf '45\n'; }
tor_recover check
grep -q 'reset reason: bootstrap-stalled' "$WORK/log"
EGRESS=up
if tor_recover check; then exit 1; fi
EGRESS=down
tor_recovery_bootstrap_persistent() { return 1; }

echo "== apply on an unsaturated reason keeps backup, cooldown, identity and audit =="
tor_recovery_circuit_status() { printf 'circuit-established=0 pending=40\n'; }
tor_recovery_info() { printf '{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":%s}\n' "$([ -e "$WORK/stopped" ] && echo 0 || echo 3)"; }
before=$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")
id=12345678-1234-4123-8123-123456789abc
jq -n --arg id "$id" '{id:$id,action:"tor-recover",actor:"tor-heal"}' >"$WORK/recover.json"
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ "$before" = "$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")" ]
[ ! -e "$WORK/tor/state" ]
ls "$WORK"/tor/state.backup.* >/dev/null
[ -s "$WORK/control/tor-recovery-at" ]
[ "$(tail -1 "$WORK/audit")" = applied ]
unsaturated
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = failed ]
jq -e '.error | contains("six-hour cooldown")' "$WORK/result" >/dev/null
[ -e "$WORK/tor/state" ]
echo "== a stale consensus is a reset reason while egress works; apply moves the cache, never the keys =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
unsaturated
EGRESS=up
tor_recovery_circuit_status() { printf 'circuit-established=1 pending=2\n'; }
seed_cache() {
    local name
    for name in cached-microdesc-consensus cached-microdescs cached-microdescs.new cached-certs; do
        printf '%s\n' "$name" >"$WORK/tor/$name"
    done
    printf 'extra\n' >"$WORK/tor/cached-extrainfo"
    touch -d "@$(($(date +%s) - $1))" "$WORK/tor/cached-microdesc-consensus"
}
seed_cache 600
if tor_recover check; then exit 1; fi
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
: >"$WORK/log"
tor_recover check
grep -q 'reset reason: stale-consensus' "$WORK/log"
rm -f "$WORK/redials"
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ "$before" = "$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")" ]
for name in cached-microdesc-consensus cached-microdescs cached-microdescs.new cached-certs; do
    [ ! -e "$WORK/tor/$name" ]
    [ "$(cat "$WORK"/tor/directory-cache.backup.*/"$name")" = "$name" ]
done
[ -f "$WORK/tor/cached-extrainfo" ]
[ ! -e "$WORK/tor/state" ]
[ "$(cat "$WORK/redials")" = "$(printf 'monerod\ntari')" ]

echo "== apply re-dials only monerod when Tari is not running =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/redials"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
unsaturated
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
TARI_RUNNING=false control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ "$(cat "$WORK/redials")" = monerod ]

echo "== a stale-consensus apply without a state file still moves the cache =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/tor/state"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
ls "$WORK"/tor/directory-cache.backup.*/cached-microdesc-consensus >/dev/null
if ls "$WORK"/tor/state.backup.* >/dev/null 2>&1; then exit 1; fi

echo "== apply keeps only the two newest directory-cache backups =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
mkdir "$WORK/tor/directory-cache.backup.100" "$WORK/tor/directory-cache.backup.200" "$WORK/tor/directory-cache.backup.900" "$WORK/tor/directory-cache.backup.keep"
mkdir "$WORK/outside"
ln -s "$WORK/outside" "$WORK/tor/directory-cache.backup.50"
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ ! -e "$WORK/tor/directory-cache.backup.100" ]
[ ! -e "$WORK/tor/directory-cache.backup.200" ]
[ -d "$WORK/tor/directory-cache.backup.900" ]
[ -d "$WORK/tor/directory-cache.backup.keep" ] && [ -L "$WORK/tor/directory-cache.backup.50" ] && [ -d "$WORK/outside" ]
[ "$(find "$WORK/tor" -maxdepth 1 -type d -name 'directory-cache.backup.[0-9]*' | wc -l)" -eq 2 ]
ls "$WORK"/tor/directory-cache.backup.*/cached-microdesc-consensus >/dev/null
rm -rf "$WORK/tor/directory-cache.backup.keep" "$WORK/tor/directory-cache.backup.50" "$WORK/outside"

echo "== pruning never removes the backup this reset just made, even behind newer names =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
mkdir "$WORK/tor/directory-cache.backup.99999999998" "$WORK/tor/directory-cache.backup.99999999999"
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ ! -e "$WORK/tor/directory-cache.backup.99999999998" ]
[ -d "$WORK/tor/directory-cache.backup.99999999999" ]
ls "$WORK"/tor/directory-cache.backup.*/cached-microdesc-consensus >/dev/null
[ "$(find "$WORK/tor" -maxdepth 1 -type d -name 'directory-cache.backup.*' | wc -l)" -eq 2 ]

echo "== a cache move that fails restarts Tor and fails the request =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
unsaturated
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
ln -sf "$WORK/tor/state" "$WORK/tor/cached-certs"
rm -f "$WORK/redials"
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = failed ]
[ ! -e "$WORK/stopped" ]
grep -qx tari "$WORK/redials"
rm -f "$WORK/tor/cached-certs"

echo "== a backup path planted while Tor stops is never followed =="
for planted in directory-cache.backup state.backup; do
    rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
    rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
    unsaturated
    seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
    mkdir "$WORK/outside"
    (
        eval "unplanted_$(declare -f docker)"
        docker() {
            unplanted_docker "$@"
            [ "$*" != 'compose stop tor' ] || ln -s "$WORK/outside" "$WORK/tor/$planted.$(cat "$WORK/control/tor-recovery-at")"
        }
        control_process_request "$WORK/recover.json" "$WORK/control"
    )
    [ "$(jq -r .status "$WORK/result")" = failed ]
    [ -z "$(ls -A "$WORK/outside")" ]
    [ -f "$WORK/tor/cached-microdesc-consensus" ]
    [ ! -e "$WORK/stopped" ]
    find "$WORK/tor" -maxdepth 1 -type l -delete
    rm -rf "$WORK/outside"
done

echo "== a saturated history does not hide a stale consensus or a peerless node =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
saturated() { printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/tor/state"; }
saturated
tor_recovery_state_saturated "$WORK/tor/state"
seed_cache 600
if tor_recover check; then exit 1; fi
: >"$WORK/log"
TOR_RECOVERY_PEERLESS=tari tor_recover check
grep -q 'reset reason: peerless-tari' "$WORK/log"
seed_cache $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
tor_recover check
grep -q 'reset reason: stale-consensus' "$WORK/log"
control_process_request "$WORK/recover.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ ! -e "$WORK/tor/state" ]
ls "$WORK"/tor/state.backup.* "$WORK"/tor/directory-cache.backup.*/cached-microdesc-consensus >/dev/null

echo "== a peerless Tari is a reset reason while egress and the consensus are fine =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/redials"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
unsaturated
seed_cache 600
EGRESS=up
if tor_recover check; then exit 1; fi
: >"$WORK/log"
TOR_RECOVERY_PEERLESS=tari tor_recover check
grep -q 'reset reason: peerless-tari' "$WORK/log"
if TARI_RUNNING=false TOR_RECOVERY_PEERLESS=tari tor_recover check; then exit 1; fi
if TOR_RECOVERY_PEERLESS=p2pool tor_recover check; then exit 1; fi
jq -n --arg id "$id" '{id:$id,action:"tor-recover",actor:"tor-heal",peerless:"tari"}' >"$WORK/peerless.json"
control_process_request "$WORK/peerless.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
ls "$WORK"/tor/directory-cache.backup.*/cached-microdesc-consensus >/dev/null
grep -qx tari "$WORK/redials"
jq -n --arg id "$id" '{id:$id,action:"tor-recover",actor:"tor-heal",peerless:"p2pool"}' >"$WORK/bad.json"
control_process_request "$WORK/bad.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]

echo "== without a local monerod a peerless-Tari reset is verified by Tor health alone =="
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/redials"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
seed_cache 600
tor_recovery_info() { return 1; }
MONEROD_ABSENT=1 control_process_request "$WORK/peerless.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
if control_process_request "$WORK/peerless.json" "$WORK/control" && [ "$(jq -r .status "$WORK/result")" = applied ]; then exit 1; fi
rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped"
rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
seed_cache 600
control_process_request "$WORK/peerless.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = failed ]
tor_recovery_info() { printf '{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":3}\n'; }

echo "== a peerless monerod reason needs the host's own zero-peer reading =="
if TOR_RECOVERY_PEERLESS=monerod tor_recover check; then exit 1; fi
tor_recovery_info() { printf '{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":0}\n'; }
: >"$WORK/log"
TOR_RECOVERY_PEERLESS=monerod tor_recover check
grep -q 'reset reason: peerless-monerod' "$WORK/log"
[ "$before" = "$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")" ]
tor_recovery_info() { printf '{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":3}\n'; }

echo "== a failed node re-dial fails the request and names the node =="
fresh_reset() {
    rm -f "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/redials"
    rm -rf "$WORK"/tor/directory-cache.backup.* "$WORK"/tor/state.backup.*
    unsaturated
    seed_cache "$1"
}
for node in tari monerod; do
    fresh_reset $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
    REDIAL_FAIL=$node control_process_request "$WORK/recover.json" "$WORK/control"
    jq -e --arg node "$node" '.status == "failed" and .attempted == true and .cooldown_sec > 21500 and (.error | contains("restart \($node) manually"))' "$WORK/result" >/dev/null
    [ "$(tail -1 "$WORK/audit")" = failed ]
    [ "$(cat "$WORK/redials")" = "$(printf 'monerod\ntari')" ]
    [ ! -e "$WORK/stopped" ]
done

echo "== a refusal inside the cooldown reports the time left and no attempt =="
printf '%s\n' "$(($(date +%s) - 3600))" >"$WORK/control/tor-recovery-at"
control_process_request "$WORK/recover.json" "$WORK/control"
jq -e '.status == "failed" and .attempted == false and .cooldown_sec > 17900 and .cooldown_sec <= 18000' "$WORK/result" >/dev/null

echo "== the automatic path keeps the trigger and its evidence in the result and the audit log =="
(
    # shellcheck source=lib/pithead/42-control-approval-helpers.sh
    source "$ROOT/lib/pithead/42-control-approval-helpers.sh"
    # shellcheck source=lib/pithead/02f-tor-recovery-reasons.sh
    source "$ROOT/lib/pithead/02f-tor-recovery-reasons.sh"
    tor_recovery_bootstrap_sample() { echo 'tor-id bootstrap45-no-circuit'; }
    tor_recovery_circuit_status() { return 1; }
    log() { printf '%s\n' "$*"; }
    evidence() { jq -r .reason "$WORK/control/results/$id.json"; }
    audited() { jq -rs 'map("\(.id) \(.status) \(.keys)")[]' "$WORK/control/audit/control.log"; }
    fresh_reset 600
    EGRESS=down control_process_request "$WORK/recover.json" "$WORK/control"
    [ "$(jq -r .status "$WORK/control/results/$id.json")" = applied ]
    stall='bootstrap-stalled - bootstrap 45 percent with no circuit in two samples 180 s apart and both clearnet targets failing'
    [ "$(evidence)" = "$stall" ]
    grep -qxF "$id applied $stall" <<<"$(audited)"
    grep -qxF " started $stall" <<<"$(audited)"
    rm -f "$WORK/samples"
    tor_recovery_circuit_status() {
        if [ -e "$WORK/samples" ]; then printf 'circuit-established=1 pending=64 built=2\n'; else
            : >"$WORK/samples"
            printf 'circuit-established=0 pending=3 built=\n'
        fi
    }
    fresh_reset 600
    EGRESS=down control_process_request "$WORK/recover.json" "$WORK/control"
    wedge='circuits-pending - circuit-established 0 pending 3 then circuit-established 1 pending 64 in two readings 60 s apart and both clearnet targets failing'
    [ "$(evidence)" = "$wedge" ]
    grep -qxF "$id applied $wedge" <<<"$(audited)"
    grep -qxF " started $wedge" <<<"$(audited)"
    fresh_reset $((TOR_RECOVERY_CONSENSUS_STALE_SEC + 3600))
    EGRESS=up control_process_request "$WORK/recover.json" "$WORK/control"
    [[ "$(evidence)" =~ ^stale-consensus\ -\ cached\ consensus\ [0-9]+\ s\ old$ ]]
    fresh_reset 600
    EGRESS=up control_process_request "$WORK/peerless.json" "$WORK/control"
    [ "$(evidence)" = 'peerless-tari - the dashboard read no peers and the container runs' ]
    fresh_reset 600
    saturated
    tor_recovery_heal_outage() { return 0; }
    EGRESS=down control_process_request "$WORK/recover.json" "$WORK/control"
    [[ "$(evidence)" = 'saturated - the dashboard heal recorded two failed recovery rounds'* ]]
)
echo 'tor unsaturated reset PASS'
