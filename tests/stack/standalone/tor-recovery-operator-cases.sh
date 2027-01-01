# shellcheck shell=bash
echo "== tor recovery as an operator refuses or records what the root runner left behind =="
refusal="cooldown record at $WORK/cli-control/tor-recovery-at; Tor was not stopped. Run as the owner of the control directory or with sudo."
PREPARE=': >"$WORK/cli-control/tor-recovery-at"' \
    cli_case empty-cooldown apply 1 "invalid cooldown record at $WORK/cli-control/tor-recovery-at; remove it and retry." no
PREPARE='date +%s >"$WORK/cli-control/tor-recovery-at"; chmod 000 "$WORK/cli-control/tor-recovery-at"' \
    cli_case unreadable-cooldown apply 1 "unreadable or invalid cooldown record at $WORK/cli-control/tor-recovery-at; remove it and retry." no
PREPARE='chmod 500 "$WORK/cli-control"' \
    cli_case unwritable apply 1 "$refusal" no
PREPARE='date +%s >"$WORK/cli-control/tor-recovery-at"; chmod 000 "$WORK/cli-control"' \
    cli_case unenterable apply 1 "$refusal" no
log_file="$WORK/control/audit/control.log"
for lines in 10 100000; do
    rm "$WORK/started" "$WORK/actions" "$WORK"/tor/state.backup.*
    printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/tor/state"
    printf '0\n' >"$WORK/control/tor-recovery-at"
    seq "$lines" >"$log_file"
    chmod 400 "$WORK/control/tor-recovery-at" "$log_file"
    (
        # shellcheck source=lib/pithead/42-control-approval-helpers.sh
        source "$ROOT/lib/pithead/42-control-approval-helpers.sh"
        sudo() {
            [ "$1" != tee ] || chmod 600 "${*: -1}"
            "$@"
        }
        tor_recover apply
    )
    [ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
    [ "$(wc -c <"$log_file")" -lt 524288 ]
    grep -q '"status":"started"' "$log_file"
    grep -q '"status":"applied"' "$log_file"
done
printf 'kept\n' >"$WORK/linked-log"
ln -sf "$WORK/linked-log" "$log_file"
chmod 400 "$WORK/linked-log"
(
    # shellcheck source=lib/pithead/42-control-approval-helpers.sh
    source "$ROOT/lib/pithead/42-control-approval-helpers.sh"
    warn() { printf 'refused\n' >"$WORK/link-warning"; }
    sudo() {
        [ "$1" != tee ] || chmod 600 "$WORK/linked-log"
        "$@"
    }
    tor_recovery_audit applied
)
[ "$(cat "$WORK/linked-log")" = kept ]
[ -f "$WORK/link-warning" ]
rm "$log_file"
seq 100000 >"$log_file"
chmod 400 "$log_file"
python3 -I - "$ROOT/lib/pithead/42-control-approval-helpers.sh" "$log_file" <<'PY'
import os, subprocess, sys

_, tty = os.openpty()
script = 'source "$1"; control_audit "$2" "" operator tor-recover started 2>/dev/null'
subprocess.run(["bash", "-c", script, "_", *sys.argv[1:]], stdin=tty, timeout=20, check=True)
PY
[ "$(wc -l <"$log_file")" -le 2001 ]
