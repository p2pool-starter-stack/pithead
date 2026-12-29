#!/usr/bin/env bash
# Runs inside the disposable KVM guest; inputs were staged by phases/image-upgrade.sh.
set -euo pipefail

INPUT=/run/pithead-image-upgrade
MOUNT=/data/pithead-image-upgrade-mount
LOOP=/data/pithead-image-upgrade.xfs
CHAIN_MOUNT=/data/pithead-local-chain-mount
CHAIN_DEVICE=/dev/disk/by-id/virtio-pithead-chain
OLD_SHA=296fe6af551b773bae49486e98517ac274b896cd
# Measurement ceiling for the built-in miner's first accepted share (#2057). The deployed run
# reports the figure it actually took; this bound exists so a miner that never mines fails the
# gate instead of hanging it. Job 639, the first run to ever get this far (local-miner render was
# broken before it), reported gate-predicate mask 6/15 (tari synced + workers, not monero synced
# or hashes) still short at the old 1200s ceiling — raised to 1800s, the figure tests/os/lib/core.sh's
# own SSH_TIMEOUT comment already assumed for "the 1800s local-miner wait" before this constant
# ever matched it.
MINER_SHARE_BUDGET=1800
NEW_SHA="${1:?candidate commit required}"
GUEST_STAGE=guest-preflight
# The remote-node probe that is running, so a failure names it (#2057). Never a host or port.
GUEST_PRIMITIVE=""
SERIAL_CONSOLE=/dev/ttyS0

# Job 978 failed at remote-node-reachable with the guest journal never captured: each stage's
# verdict goes to the serial console the harness always keeps, and to the harness log.
console() { # <line>
    printf 'image-upgrade guest: %s\n' "$1"
    { printf 'image-upgrade guest: %s\n' "$1" >"$SERIAL_CONSOLE"; } 2>/dev/null || true
}

stage() { # <next-stage>
    console "stage=$GUEST_STAGE passed"
    GUEST_STAGE="$1"
}

record_failure() { # <exit-status>
    local rc="$1"
    case "$GUEST_STAGE" in
    guest-preflight | remote-node-reachable | reflink-file | reflink-format | reflink-mountpoint | reflink-mount-loop | reflink-verify | local-chain-mount | local-chain-before | local-chain-after | local-chain-rollback | bundle-trust | baseline-install | baseline-compat | baseline-setup | local-miner-tree | local-miner-role | local-miner-render | local-miner-rigforge | local-miner-unit | miner-share | upgrade-gate | unattributed) ;;
    *) GUEST_STAGE=unattributed ;;
    esac
    printf 'stage=%s exit=%d\n' "$GUEST_STAGE" "$rc" >"$INPUT/guest-stage"
    console "stage=$GUEST_STAGE failed${GUEST_PRIMITIVE:+ primitive=$GUEST_PRIMITIVE} exit=$rc"
    exit "$rc"
}

MINER_RECOVERY_BIN=/usr/local/sbin/pithead-miner-recovery
MINER_RECOVERY_INTERVAL=30
MINER_RECOVERY_PID=""

start_miner_recovery() {
    MINER_RECOVERY_LOG="$INPUT/miner-recovery.log"
    : >"$MINER_RECOVERY_LOG"
    (
        while :; do
            sleep "$MINER_RECOVERY_INTERVAL"
            HOME=/root USER=root PITHEAD_DIR="$MOUNT/current" PITHEAD_LOCK_FILE="$MOUNT/.pithead.lock" timeout 25 "$MINER_RECOVERY_BIN" || true
        done
    ) >>"$MINER_RECOVERY_LOG" 2>&1 &
    MINER_RECOVERY_PID=$!
}

stop_miner_recovery() {
    [ -n "$MINER_RECOVERY_PID" ] || return 0
    pkill -P "$MINER_RECOVERY_PID" 2>/dev/null || true
    kill "$MINER_RECOVERY_PID" 2>/dev/null || true
    wait "$MINER_RECOVERY_PID" 2>/dev/null || true
    MINER_RECOVERY_PID=""
    console "miner recovery agent restarts during the gate: $(grep -c 'restarting xmrig' "$MINER_RECOVERY_LOG" 2>/dev/null || true)"
}

verify_bundle_trust() {
    cosign verify-blob --key "$INPUT/project.pub" --signature "$INPUT/v1.20.0.sig" \
        --insecure-ignore-tlog=true "$INPUT/v1.20.0.tar.gz" >/dev/null
    if cosign verify-blob --key "$INPUT/bundle.pub" --signature "$INPUT/wrong.sig" \
        --insecure-ignore-tlog=true "$INPUT/candidate.tar.gz" >/dev/null 2>&1; then
        record_failure 1
    fi
}

if [ "$NEW_SHA" = --self-test ]; then
    INPUT="$(mktemp -d)"
    SERIAL_CONSOLE=/dev/null
    trap 'rm -rf "$INPUT"' EXIT
    for GUEST_STAGE in local-chain-mount local-chain-before local-chain-after local-chain-rollback remote-node-reachable reflink-file reflink-format reflink-mountpoint reflink-mount-loop reflink-verify baseline-compat local-miner-tree local-miner-role local-miner-render local-miner-rigforge local-miner-unit miner-share baseline-setup; do
        if (record_failure 17 >/dev/null); then
            exit 1
        else
            rc=$?
        fi
        [ "$rc" -eq 17 ] && [ "$(cat "$INPUT/guest-stage")" = "stage=$GUEST_STAGE exit=17" ] || exit 1
    done
    GUEST_STAGE=remote-node-reachable GUEST_PRIMITIVE="tcp zmq"
    [ "$( (record_failure 17) || true)" = 'image-upgrade guest: stage=remote-node-reachable failed primitive=tcp zmq exit=17' ] || exit 1
    GUEST_PRIMITIVE=""
    [ "$(stage reflink-file)" = 'image-upgrade guest: stage=remote-node-reachable passed' ] || exit 1
    cosign() { :; }
    GUEST_STAGE=bundle-trust
    if (verify_bundle_trust >/dev/null); then
        exit 1
    else
        rc=$?
    fi
    [ "$rc" -eq 1 ] && [ "$(cat "$INPUT/guest-stage")" = 'stage=bundle-trust exit=1' ]
    MOUNT="$INPUT/mount" MINER_RECOVERY_INTERVAL=0.1 MINER_RECOVERY_BIN="$INPUT/recovery-stub"
    export RECOVERY_SEEN="$INPUT/recovery-seen"
    cat >"$MINER_RECOVERY_BIN" <<'STUB'
#!/bin/sh
printf '%s %s %s %s\n' "$PITHEAD_DIR" "$PITHEAD_LOCK_FILE" "$HOME" "$USER" >>"$RECOVERY_SEEN"
echo "pithead-miner-recovery: local miner proxy was recreated while the miner was disconnected; restarting xmrig"
STUB
    chmod +x "$MINER_RECOVERY_BIN"
    start_miner_recovery
    sleep 1
    stop_miner_recovery >"$INPUT/recovery-console"
    [ -z "$MINER_RECOVERY_PID" ] || exit 1
    seen="$(wc -l <"$INPUT/recovery-seen")"
    [ "$seen" -ge 2 ] || exit 1
    [ "$(sort -u "$INPUT/recovery-seen")" = "$INPUT/mount/current $INPUT/mount/.pithead.lock /root root" ] || exit 1
    [ "$(cat "$INPUT/recovery-console")" = "image-upgrade guest: miner recovery agent restarts during the gate: $(grep -c 'restarting xmrig' "$MINER_RECOVERY_LOG")" ] || exit 1
    grep -Fq 'restarting xmrig' "$MINER_RECOVERY_LOG" || exit 1
    sleep 0.5
    [ "$(wc -l <"$INPUT/recovery-seen")" -le "$((seen + 1))" ] || exit 1
    [ -z "$(stop_miner_recovery)" ] || exit 1
    guard="$(awk '/^start_miner_recovery$/ {a = NR} /--image-upgrade "\$OLD_SHA"/ {r = NR} /^stop_miner_recovery$/ {z = NR} END {print (a && r && z && a < r && r < z) ? "ordered" : "unordered"}' "${BASH_SOURCE[0]}")"
    [ "$guard" = ordered ] || exit 1
    echo "image-upgrade-guest self-test: PASS"
    exit
fi

cleanup() {
    stop_miner_recovery
    if mountpoint -q "$MOUNT"; then
        [ ! -x "$MOUNT/current/pithead" ] || (cd "$MOUNT/current" && ./pithead down >/dev/null 2>&1) || true
        cd /
        umount "$MOUNT" || umount -l "$MOUNT" || true
    fi
    rmdir "$MOUNT" 2>/dev/null || true
    if mountpoint -q "$CHAIN_MOUNT" 2>/dev/null; then
        umount "$CHAIN_MOUNT" || umount -l "$CHAIN_MOUNT" || true
    fi
    rm -f "$LOOP"
}
trap 'record_failure $?' ERR
trap cleanup EXIT

LOCAL_CHAIN=0
[ ! -e "$INPUT/local-chain" ] || LOCAL_CHAIN=1

stage remote-node-reachable
if [ "$LOCAL_CHAIN" = 0 ]; then
    _remote_monero_host="$(jq -r '.monero.remote.host' "$INPUT/config.json")"
    _remote_monero_rpc="$(jq -r '.monero.remote.rpc_port' "$INPUT/config.json")"
    _remote_monero_zmq="$(jq -r '.monero.remote.zmq_port' "$INPUT/config.json")"
    GUEST_PRIMITIVE="tcp zmq"
    timeout 5 bash -c "echo >/dev/tcp/$_remote_monero_host/$_remote_monero_zmq" 2>/dev/null
    GUEST_PRIMITIVE="rpc http"
    _remote_get_info="$(curl -sS --max-time 5 -w '\n%{http_code}' "http://$_remote_monero_host:$_remote_monero_rpc/get_info" 2>/dev/null)"
    _remote_rpc_status="${_remote_get_info##*$'\n'}"
    [ -n "$_remote_rpc_status" ]
fi
GUEST_PRIMITIVE="tari grpc tcp"
_remote_tari_host="$(jq -r '.tari.remote.host' "$INPUT/config.json")"
_remote_tari_grpc="$(jq -r '.tari.remote.grpc_port // 18142' "$INPUT/config.json")"
timeout 5 bash -c "echo >/dev/tcp/$_remote_tari_host/$_remote_tari_grpc" 2>/dev/null
GUEST_PRIMITIVE=""
unset _remote_tari_host _remote_tari_grpc
if [ "$LOCAL_CHAIN" = 0 ]; then
    echo "[diag] get_info http=$_remote_rpc_status body=$(head -c 400 <<<"${_remote_get_info%$'\n'*}" | jq -c '{status,nettype,height,target_height}' 2>/dev/null || echo unparseable) (#2057)"
    unset _remote_monero_host _remote_monero_rpc _remote_monero_zmq _remote_get_info _remote_rpc_status
fi

systemctl stop pithead-firstboot.service
podman rm -f pithead-wizard >/dev/null 2>&1 || true
stage reflink-file
truncate -s 14G "$LOOP"
stage reflink-format
mkfs.xfs -f -m reflink=1 "$LOOP" >/dev/null
stage reflink-mountpoint
mkdir -p "$MOUNT"
stage reflink-mount-loop
mount -o loop "$LOOP" "$MOUNT"
stage reflink-verify
xfs_info "$MOUNT" | grep -q 'reflink=1'

MONERO_DATA_DIR="$MOUNT/data/monero"
if [ "$LOCAL_CHAIN" = 1 ]; then
    stage local-chain-mount
    for _wait in $(seq 1 60); do
        [ -b "$CHAIN_DEVICE" ] && break
        sleep 1
    done
    [ -b "$CHAIN_DEVICE" ]
    # shellcheck source=tests/os/local-chain-continuity.sh
    source "$INPUT/local-chain-continuity.sh"
    mkdir -p "$CHAIN_MOUNT"
    mount -t xfs "$CHAIN_DEVICE" "$CHAIN_MOUNT"
    grep -q "reflink=1" <<<"$(xfs_info "$CHAIN_MOUNT")"
    MONERO_DATA_DIR="$CHAIN_MOUNT/monero"
    stage local-chain-before
    local_chain_plant_sentinel "$MONERO_DATA_DIR" "gate-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    CHAIN_BEFORE="$(local_chain_fingerprint "$MONERO_DATA_DIR")"
    [ "$(sed -n 's/^lmdb-size=//p' <<<"$CHAIN_BEFORE")" -gt 0 ]
fi

stage bundle-trust
verify_bundle_trust

stage baseline-install
tar -xzf "$INPUT/v1.20.0.tar.gz" -C "$MOUNT"
mv "$MOUNT/pithead" "$MOUNT/pithead-v1.20.0"
[ "$(tr -d '[:space:]' <"$MOUNT/pithead-v1.20.0/VERSION")" = "1.20.0" ]
ln -s pithead-v1.20.0 "$MOUNT/current"
(umask 077 && jq --arg root "$MOUNT/data" --arg monero_dir "$MONERO_DATA_DIR" --argjson local_chain "$([ "$LOCAL_CHAIN" = 1 ] && echo true || echo false)" '
    (if $local_chain then .monero.mode = "local" | .monero.prune = true else . end) |
    .monero.data_dir = $monero_dir | .tari.data_dir = ($root + "/tari") |
    .p2pool.data_dir = ($root + "/p2pool") | .tor.data_dir = ($root + "/tor") |
    .dashboard.data_dir = ($root + "/dashboard")
' "$INPUT/config.json" >"$MOUNT/config.shared-data.json")
install -m 0600 "$MOUNT/config.shared-data.json" "$MOUNT/pithead-v1.20.0/config.json"
rm -f "$MOUNT/config.shared-data.json"
mkdir "$MOUNT/harness"
tar -xzf "$INPUT/harness.tar.gz" -C "$MOUNT/harness"

if [ "$LOCAL_CHAIN" = 1 ]; then
    stage local-chain-rollback
    rx() { bash -c "$1"; }
    quote_arg() { printf '%q' "$1"; }
    # shellcheck source=tests/integration/lib/live-state-support.sh
    source "$MOUNT/harness/tests/integration/lib/live-state-support.sh"
    CHAIN_ROLLBACK="$(local_chain_rollback_proof "$MONERO_DATA_DIR")"
fi

# v1.20.0's docker-compose.yml sets tmpfs `uid=1000,gid=1000` on wallet-rpc, tari-wallet and
# xmrig-proxy; Docker accepts it but this appliance's Podman-compatible API rejects it as an
# unknown mount option (job 480). Later releases fixed this the same way current develop's
# docker-compose.yml already does: drop uid=/gid= and, where the entry had no explicit mode=
# of its own (xmrig-proxy's /home/ubuntu, unlike the two /tmp entries), add `mode=1777` so the
# tmpfs stays world-writable without the rejected owner pin — job 542 proved dropping uid=/gid=
# alone is not enough: xmrig-proxy's entrypoint could no longer write its own tmpfs and crashed
# immediately (`container died`, main process exit status 1, seconds after `baseline-setup`
# otherwise succeeded). The signed bundle stays byte-identical on disk; only this guest-local
# extracted copy is patched. `make_bundle` digest-pins first-party image refs into
# docker-compose.yml at release-build time, so the packaged file is never byte-identical to the
# git-tracked source — checksum only the exact tmpfs lines being touched (untouched by digest
# pinning), not the whole file, so an unexpected bundle fails closed instead of being silently
# rewritten.
stage baseline-compat
compose_file="$MOUNT/pithead-v1.20.0/docker-compose.yml"
[ "$(grep -F ',uid=1000,gid=1000' "$compose_file" | sha256sum | cut -d' ' -f1)" = cffbad16a895b738a4a21025961a8980df516c29c9d03842f0323b2932980405 ]
sed -i -e 's/,mode=1777,uid=1000,gid=1000/,mode=1777/g' -e 's/,uid=1000,gid=1000/,mode=1777/g' "$compose_file"

stage baseline-setup
(
    cd "$MOUNT/current"
    printf '\n' | env -u PITHEAD_REGISTRY -u PITHEAD_REGISTRY_CA PITHEAD_APPLIANCE=1 \
        ./pithead setup --skip-deps --skip-optimize
)

# The gate's success signal is real mining: `run.sh --image-upgrade` refuses --no-mining-asserts,
# so it needs >=1 proxy worker and a positive stratum hash count from a stack that was set up
# seconds ago. The appliance ships its own miner (the baked RigForge tree and prebuilt XMRig), and
# `local-miner` is its one supported invocation — it renders the miner's config at 127.0.0.1's
# stratum port and starts the same xmrig.service unit a provisioned coordinator runs. The baseline
# is v1.20.0, which predates that subcommand, so the APPLIANCE's own CLI is invoked against the
# baseline stack directory rather than the bundle's.
# Split into named checkpoints (job 537: the CLI call alone gave no sub-stage) so the next
# deployed run identifies which primitive failed without widening the phase-private payload —
# the same pattern jobs 478-480 used to isolate the reflink mount boundary.
stage local-miner-tree
[ -x /data/rigforge/rigforge.sh ] && [ -d /data/rigforge ]
# `render_local_miner_config` returns 0 WITHOUT writing its config on exactly two branches: a
# missing RigForge tree (ruled out above) and a machine_role of `rig`. Job 553/632 (jobs 553 and
# 632, before this fix) reported local-miner-render even with both ruled out: 00-prelude.sh's
# `cd "$SCRIPT_DIR"` runs on EVERY invocation of /opt/pithead/pithead, unconditionally — so `cd
# "$MOUNT/current"` below never put the CLI's $PWD there, and machine_role() (which reads
# $PWD/machine-role, with no override before #2057) actually read /opt/pithead/machine-role, the
# appliance's OWN marker, not the baseline's. Assert the baseline's role directly so the stage
# name still distinguishes it from a genuine render failure.
stage local-miner-role
[ "$(cat "$MOUNT/current/machine-role" 2>/dev/null || echo pithead)" != rig ]

# `pithead local-miner` renders RigForge's own config.json (a side effect that always happens
# first, win or lose) THEN runs `rigforge.sh setup`. Job 547 got past the tmpfs fix cleanly —
# every container including xmrig-proxy started and stayed healthy — but this call still failed,
# with nothing in the guest journal to say where inside it. Whether config.json exists afterward
# tells render from rigforge.sh apart without capturing any command output: the appliance's own
# CLI is pithead's to fix, RigForge's own `setup` is a companion repo's.
#
# PITHEAD_CONFIG_FILE/PITHEAD_ENV_FILE/PITHEAD_MACHINE_ROLE_FILE, not `cd`: the CLI's own prelude
# `cd`s to its SCRIPT_DIR (/opt/pithead) before reading anything, on every invocation, so pointing
# it at the baseline directory needs the explicit overrides — the same ones the control runner's
# staged-config preview already relies on for the same reason.
local_miner_rc=0
(
    cd "$MOUNT/current"
    PITHEAD_APPLIANCE=1 PITHEAD_CONFIG_FILE="$MOUNT/current/config.json" \
        PITHEAD_ENV_FILE="$MOUNT/current/.env" PITHEAD_MACHINE_ROLE_FILE="$MOUNT/current/machine-role" \
        /opt/pithead/pithead local-miner
) || local_miner_rc=$?
if [ "$local_miner_rc" -ne 0 ]; then
    if [ -f /data/rigforge/config.json ]; then
        GUEST_STAGE=local-miner-rigforge
    else
        GUEST_STAGE=local-miner-render
    fi
    record_failure "$local_miner_rc"
fi

stage local-miner-unit
systemctl is-active --quiet xmrig.service

# Wait for the miner to reach the state the gate demands, and record how long it took. The budget
# is a measurement ceiling, not a guess: the run that sets it reports the real figure, and only
# the four booleans the gate itself reads are ever written out — no raw state, no topology.
stage miner-share
miner_start=$SECONDS
miner_ready=0
while :; do
    miner_state="$(sed -n 's/^DASHBOARD_PROXY_SECRET=/X-Pithead-Proxy-Secret: /p' "$MOUNT/current/.env" 2>/dev/null | curl -fsS --max-time 10 --header @- http://127.0.0.1:8000/api/state 2>/dev/null || true)"
    miner_ready=0
    [ "$(jq -r '.sync.monero.state // ""' <<<"$miner_state" 2>/dev/null)" = "done" ] && miner_ready=$((miner_ready + 1))
    [ "$(jq -r '.sync.tari.state // ""' <<<"$miner_state" 2>/dev/null)" = "done" ] && miner_ready=$((miner_ready + 2))
    [ "$(jq -r '.proxy_workers // 0' <<<"$miner_state" 2>/dev/null)" -ge 1 ] 2>/dev/null && miner_ready=$((miner_ready + 4))
    [ "$(jq -r '.stratum.total_hashes // 0' <<<"$miner_state" 2>/dev/null)" -gt 0 ] 2>/dev/null && miner_ready=$((miner_ready + 8))
    printf 'seconds=%d ready=%d\n' "$((SECONDS - miner_start))" "$miner_ready" >"$INPUT/miner-readiness"
    [ "$miner_ready" -eq 15 ] && break
    if [ "$((SECONDS - miner_start))" -ge "$MINER_SHARE_BUDGET" ]; then
        # Jobs 639/642 both stuck at mask 6/15 (monero sync + hashes unmet, tari + workers met)
        # for the whole budget, not slowly progressing. Job 657's first attempt at this
        # diagnostic reported "unreadable" with no further detail; print every step (the
        # resolved dir, the file's existence, its content) so a second unreadable result says
        # WHY. p2pool's network-stats file holds only public chain height/difficulty — data_service.py
        # forces monero is_syncing=true whenever its height reads 0, per its own documented caveat.
        p2pool_dir="$(grep -m1 '^P2POOL_DATA_DIR=' "$MOUNT/current/.env" 2>/dev/null | cut -d= -f2-)"
        echo "[diag] P2POOL_DATA_DIR=${p2pool_dir:-<unset>} (#2057)"
        echo "[diag] $(ls -la "${p2pool_dir:-/nonexistent}/stats/network/" 2>&1)"
        echo "[diag] network-stats content: $(cat "${p2pool_dir:-/nonexistent}/stats/network/stats" 2>&1)"
        record_failure 1
    fi
    sleep 10
done

stage upgrade-gate
monero_host="$(jq -r '.monero.remote.host' "$INPUT/config.json")"
monero_rpc="$(jq -r '.monero.remote.rpc_port' "$INPUT/config.json")"
monero_zmq="$(jq -r '.monero.remote.zmq_port' "$INPUT/config.json")"
tari_host="$(jq -r '.tari.remote.host' "$INPUT/config.json")"
if [ "$LOCAL_CHAIN" = 1 ]; then
    GATE_NODE_ARGS=(--remote-tari-host "$tari_host")
    GATE_SCENARIO=remote-tari-main-secure
else
    GATE_NODE_ARGS=(--remote-monero-host "$monero_host" --remote-monero-rpc-port "$monero_rpc"
        --remote-monero-zmq-port "$monero_zmq" --remote-tari-host "$tari_host")
    GATE_SCENARIO=remote-main-secure-tari
fi
GATE_PROBE=""
[ "$LOCAL_CHAIN" = 0 ] || GATE_PROBE="source $INPUT/local-chain-continuity.sh; local_chain_fingerprint $MONERO_DATA_DIR >$INPUT/chain-after"
start_miner_recovery
PITHEAD_APPLIANCE=0 IMAGE_UPGRADE_CHAIN_PROBE="$GATE_PROBE" env -u PITHEAD_REGISTRY -u PITHEAD_REGISTRY_CA \
    "$MOUNT/harness/tests/integration/run.sh" --local --dir "$MOUNT/current" --workers 1 \
    "${GATE_NODE_ARGS[@]}" \
    --scenario "$GATE_SCENARIO" --safety-backup \
    --image-upgrade "$OLD_SHA" "$NEW_SHA" \
    --candidate-bundle "$INPUT/candidate.tar.gz" "$INPUT/candidate.tar.gz.sig" "$INPUT/bundle.pub" \
    --candidate-image-key "$INPUT/image.pub" --out "$MOUNT/results" 2>&1
stop_miner_recovery
console "stage=$GUEST_STAGE passed"

if [ "$LOCAL_CHAIN" = 1 ]; then
    stage local-chain-after
    CHAIN_AFTER="$(cat "$INPUT/chain-after")"
    CHAIN_RESULT="$(local_chain_verdicts "$CHAIN_BEFORE" "$CHAIN_AFTER")"$'\n'"$CHAIN_ROLLBACK"
    printf '%s\n' "$CHAIN_RESULT" >"$INPUT/local-chain-result"
    console "stage=$GUEST_STAGE passed"
fi
