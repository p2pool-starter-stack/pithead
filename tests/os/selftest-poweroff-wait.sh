#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1
SERIAL=$(mktemp)
# shellcheck source=tests/os/lib/core.sh
source "$HERE/lib/core.sh"
D=$(mktemp -d)
trap 'rm -rf "$D" "$SERIAL" "$SERIAL.failed"' EXIT
VM=selftest-vm
mkdir "$D/bin"
cat >"$D/bin/virsh" <<FAKE
#!/usr/bin/env bash
echo p >>"$D/calls"
case "\$(cat "$D/mode")" in
seq) [ "\$(wc -l <"$D/calls")" -ge 3 ] && echo "shut off" || echo running ;;
off) echo "shut off" ;;
running) echo running ;;
fail) exit 1 ;;
stall)
    sleep 5
    echo "shut off"
    ;;
esac
FAKE
chmod +x "$D/bin/virsh"
PATH="$D/bin:$PATH"
info() { :; }
_ssh() {
    echo "$SSH_TIMEOUT:$*" >"$D/ssh"
    return 255
}
reset() {
    : >"$D/calls"
    rm -f "$D/ssh"
    printf '%s' "$1" >"$D/mode"
}
calls() { wc -l <"$D/calls"; }
elapsed() { # command...
    local t=$SECONDS rc=0
    "$@" || rc=$?
    elapsed_s=$((SECONDS - t))
    return $rc
}
reset seq
_poweroff_wait 30
[ "$(calls)" -eq 3 ]
[ "$(cat "$D/ssh")" = "30:systemctl poweroff" ]
reset off
_poweroff_wait 30
[ "$(calls)" -eq 1 ]
reset running
elapsed _poweroff_wait 1 && exit 1
[ "$elapsed_s" -le 3 ]
reset fail
_poweroff_wait 1 && exit 1
reset stall
elapsed _poweroff_wait 1 && exit 1
[ "$elapsed_s" -le 3 ]
reset off
_ssh() {
    echo "$SSH_TIMEOUT:$*" >"$D/ssh"
    command sleep 2
}
_poweroff_wait 1 && exit 1
[ "$(calls)" -eq 0 ]
echo "poweroff-wait: PASS"
