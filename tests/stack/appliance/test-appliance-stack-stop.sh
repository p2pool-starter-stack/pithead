#!/usr/bin/env bash
: "${STACK_SUITE:?source this fragment through tests/stack/run.sh}"

echo "== static: the appliance stops the stack before systemd kills container scopes (#3591) =="
STOP_UNIT="$ROOT/os/overlay/pithead-stack-stop.service"
STOP_DROPIN="$ROOT/os/overlay/pithead-stack-stop-order.conf"
ROOTFS="$ROOT/os/rootfs/Dockerfile"
unit_text="" dropin_text=""
[ ! -f "$STOP_UNIT" ] || unit_text=$(cat "$STOP_UNIT")
[ ! -f "$STOP_DROPIN" ] || dropin_text=$(cat "$STOP_DROPIN")

assert_rc "the stack-stop unit exists" "$([ -f "$STOP_UNIT" ] && echo 0 || echo 1)" 0
assert_contains "the stack-stop unit is a oneshot" "$unit_text" "Type=oneshot"
assert_contains "the stack-stop unit stays active until shutdown" "$unit_text" "RemainAfterExit=yes"
assert_contains "the stack-stop unit starts as a no-op" "$unit_text" "ExecStart=/bin/true"
assert_contains "the stack-stop unit stops every container at shutdown" "$unit_text" "ExecStop=/usr/bin/podman stop --all"
assert_contains "the stack-stop unit waits for the longest container grace" "$unit_text" "TimeoutStopSec=180"
assert_contains "the stack-stop unit never starts without the data mount" "$unit_text" "ConditionPathIsMountPoint=/data"
assert_contains "the stack-stop unit needs the data mount while stopping" "$unit_text" "RequiresMountsFor=/data"
assert_contains "the stack-stop unit is part of multi-user.target" "$unit_text" "WantedBy=multi-user.target"
for boot_owner in pithead-boot.service pithead-firstboot.service pithead-setup-again.service podman.service pithead-address-watch.service pithead-miner-recovery.service; do
    assert_contains "the stack-stop unit starts before every unit that can start a container, so they stop first" \
        "$(grep -E '^Before=' <<<"$unit_text")" "$boot_owner"
done
unset boot_owner
assert_eq "the stack-stop unit orders itself before no socket unit, which would make a boot ordering cycle" \
    "$(grep -E '^Before=' <<<"$unit_text" | grep -oE '[^ =]+\.socket' || true)" ""

assert_rc "the scope drop-in exists" "$([ -f "$STOP_DROPIN" ] && echo 0 || echo 1)" 0
assert_contains "the scope drop-in has a Unit section" "$dropin_text" "[Unit]"
assert_contains "container scopes start before the stack-stop unit, so they stop after it" \
    "$dropin_text" "Before=pithead-stack-stop.service"

assert_contains "the rootfs installs the stack-stop unit" "$(cat "$ROOTFS")" \
    "os/overlay/pithead-stack-stop.service"
assert_contains "the rootfs installs the drop-in under the libpod scope prefix directory" "$(cat "$ROOTFS")" \
    "/etc/systemd/system/libpod-.scope.d/50-pithead-stop-order.conf"
assert_contains "the rootfs installs the drop-in from the overlay file" "$(cat "$ROOTFS")" \
    "os/overlay/pithead-stack-stop-order.conf"
enable_line=$(grep -E '^RUN .*systemctl enable ' "$ROOTFS")
assert_contains "the rootfs enables the stack-stop unit" "$enable_line" "systemctl enable pithead-stack-stop.service"

assert_contains "the rootfs installs the overlay heal" "$(cat "$ROOTFS")" \
    "os/overlay/pithead-overlay-heal"
assert_contains "the rootfs makes the overlay heal executable" "$(grep -E '^RUN chmod \+x ' "$ROOTFS")" \
    "/usr/local/sbin/pithead-overlay-heal"
heal_graphroot=$(sed -n 's/.*graphroot = "\([^"]*\)".*/\1/p' "$ROOTFS" | head -n 1)
assert_eq "the rootfs configures the container graphroot" "$heal_graphroot" "/data/containers/storage"
assert_contains "the heal defaults to that graphroot" "$(cat "$ROOT/os/overlay/pithead-overlay-heal")" "$heal_graphroot"
for heal_site in pithead-boot pithead-firstboot pithead-setup-again; do
    assert_eq "every unit that brings the stack up runs the heal in a private mount namespace as its first pre-start step" \
        "$(grep -E '^ExecStartPre=' "$ROOT/os/overlay/$heal_site.service" 2>/dev/null | head -n 1)" \
        "ExecStartPre=-/usr/bin/unshare -m /usr/local/sbin/pithead-overlay-heal"
done
unset heal_site

if command -v systemd-analyze >/dev/null 2>&1 && [ -f "$STOP_UNIT" ]; then
    verify_dir="$SANDBOX/stack-stop-verify"
    mkdir -p "$verify_dir/sockets.target.wants" "$verify_dir/multi-user.target.wants" "$verify_dir/libpod-.scope.d"
    cp "$STOP_UNIT" "$verify_dir/pithead-stack-stop.service"
    [ ! -f "$STOP_DROPIN" ] || cp "$STOP_DROPIN" "$verify_dir/libpod-.scope.d/50-pithead-stop-order.conf"
    printf '[Socket]\nListenStream=/run/podman-verify.sock\n[Install]\nWantedBy=sockets.target\n' >"$verify_dir/podman.socket"
    ln -sf ../podman.socket "$verify_dir/sockets.target.wants/podman.socket"
    ln -sf ../pithead-stack-stop.service "$verify_dir/multi-user.target.wants/pithead-stack-stop.service"
    verify_out=$(SYSTEMD_UNIT_PATH="$verify_dir:" SYSTEMD_LOG_LEVEL=warning systemd-analyze verify --man=no multi-user.target 2>&1)
    verify_bad=$(grep -Ei 'unknown key|unknown section|failed to parse|invalid|assignment outside|syntax|ordering cycle' <<<"$verify_out" || true)
    assert_eq "systemd-analyze finds no syntax problem or ordering cycle with the stack-stop unit enabled" "$verify_bad" ""
else
    ok "systemd-analyze verify skipped: systemd-analyze or the unit is not available here"
fi
unset heal_graphroot unit_text dropin_text enable_line verify_dir verify_out verify_bad
