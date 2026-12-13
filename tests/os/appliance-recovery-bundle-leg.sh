#!/usr/bin/env bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"

recovery_bundle_stop_script() {
    cat <<'STOP'
for c in $(podman ps --format '{{.Names}}' 2>/dev/null); do
    systemctl stop "$c.service" 2>/dev/null || true
done
podman stop -a -t 5 >/dev/null 2>&1
stop_deadline=$(($(date +%s) + 30))
while [ -n "$(podman ps -q 2>/dev/null)" ] && [ "$(date +%s)" -lt "$stop_deadline" ]; do
    sleep 2
done
[ -z "$(podman ps -q 2>/dev/null)" ] || { echo "recovery bundle leg: containers are still running, the stack is not down"; exit 1; }
STOP
}

recovery_bundle_guest_script() {
    cat <<'GUEST'
set -uo pipefail
cli=/opt/pithead/pithead
unit=
for u in p2pool.service xmrig.service docker-control.service xmrig-proxy.service; do
    if [ "$(systemctl show -p LoadState --value "$u")" = not-found ]; then
        unit=$u
        break
    fi
done
[ -n "$unit" ] || { echo "recovery bundle leg: no unloaded pithead unit name to fault"; exit 1; }
GUEST
    recovery_bundle_stop_script
    cat <<'GUEST'
dummy=pithead-zzdummy
printf '[Unit]\nDescription=support bundle leg dummy\n[Service]\nType=oneshot\nExecStart=/bin/sh -c "echo recovery-leg-dummy-marker"\n' >/etc/systemd/system/$dummy.service
systemctl daemon-reload
systemctl start "$dummy.service"
systemd-run --quiet --unit="${unit%.service}" --wait -p Type=oneshot sh -c 'echo recovery-leg-marker --rpc-login legrpcuser:legsecretpass9; exit 3' >/dev/null 2>&1
journalctl --sync >/dev/null 2>&1
for _ in $(seq 1 30); do
    journalctl --no-pager -o cat | grep -q recovery-leg-dummy-marker && journalctl --no-pager -o cat | grep -q recovery-leg-marker && break
    sleep 1
done
systemctl is-failed --quiet "$unit" || { echo "recovery bundle leg: $unit did not fail"; exit 1; }
leg_c=
leg_root=
podman rm -f pithead-leg-container >/dev/null 2>&1
trap 'podman rm -f pithead-leg-container >/dev/null 2>&1; [ -z "$leg_root" ] || rm -rf "$leg_root"' EXIT
img=$(podman images --format '{{.ID}}' 2>/dev/null | head -n 1)
if [ -n "$img" ] && podman create --name pithead-leg-container "$img" >/dev/null 2>&1; then
    leg_c=pithead-leg-container
elif leg_root=$(mktemp -d) && podman create --name pithead-leg-container --rootfs "$leg_root" /probe >/dev/null 2>&1; then
    img=rootfs
    leg_c=pithead-leg-container
fi
echo "recovery bundle leg: probe container '${leg_c:-none}' (image '${img:-none}')" >/dev/ttyS0
[ -n "$leg_c" ] || { echo "recovery bundle leg: no probe container could be created"; exit 1; }
out=$(mktemp)
"$cli" recovery-bundle --since "$(date -u -d "-1 hour" +%Y-%m-%dT%H:%M:%SZ)" --until "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$out" 2>&1
rc=$?
cat "$out" >/dev/ttyS0
arch=$(sed 's/\x1b\[[0-9;]*m//g' "$out" | sed -n 's/.*Support bundle written: //p' | tail -1)
systemctl reset-failed "$unit" 2>/dev/null
[ "$rc" -eq 0 ] || { echo "recovery bundle leg: verb exited $rc"; exit 1; }
case "$arch" in /data/pithead/support-bundles/support-bundle-*.zip) ;; *) echo "recovery bundle leg: unexpected path '$arch'"; exit 1 ;; esac
[ "$(stat -c %a "$arch")" = 600 ] || { echo "recovery bundle leg: archive mode is $(stat -c %a "$arch"), want 600"; exit 1; }
ex=$(mktemp -d)
python3 -I -m zipfile -e "$arch" "$ex" || { echo "recovery bundle leg: the archive is not a readable zip"; exit 1; }
grep -q recovery-leg-marker "$ex/bundle/logs/$unit.log" || { echo "recovery bundle leg: no journal line from failed $unit in the archive"; exit 1; }
grep -q 'rpc-login \[redacted\]' "$ex/bundle/logs/$unit.log" || { echo "recovery bundle leg: the seeded --rpc-login was not redacted in the archive"; exit 1; }
! grep -rqF legsecretpass9 "$ex" || { echo "recovery bundle leg: a seeded secret survived in the archive"; exit 1; }
grep -q recovery-leg-dummy-marker "$ex/bundle/logs/$dummy.service.log" || { echo "recovery bundle leg: the unit installed at run time was not collected"; exit 1; }
grep -q recovery-leg-dummy-marker "$ex/bundle/journal/all.log" || {
    {
        echo "recovery bundle leg: all.log $(wc -lc <"$ex/bundle/journal/all.log" | tr -s ' ')"
        jq -c '.files[] | select(.path == "journal/all.log")' "$ex/bundle/manifest.json"
        jq -c '.failures' "$ex/bundle/manifest.json"
        head -n 3 "$ex/bundle/journal/all.log" | cut -c1-160
        tail -n 3 "$ex/bundle/journal/all.log" | cut -c1-160
        journalctl --no-pager --utc --output=short-iso | grep -c recovery-leg-dummy-marker
    } >/dev/ttyS0 2>&1
    echo "recovery bundle leg: the whole-journal file lacks the dummy unit's line"
    exit 1
}
[ -s "$ex/bundle/journal/kernel.log" ] && [ -s "$ex/bundle/journal/boots.txt" ] || { echo "recovery bundle leg: kernel log or boot list is empty"; exit 1; }
jq -e '.window.oldest_retained_entry and (.journald.disk_usage | length > 0) and (.files | length > 20)' "$ex/bundle/manifest.json" >/dev/null || { echo "recovery bundle leg: manifest lacks the journal facts"; exit 1; }
for q in monerod p2pool tor dashboard caddy; do
    qstate=$(jq -r --arg p "logs/$q.service.log" '.files[] | select(.path == $p) | .state' "$ex/bundle/manifest.json")
    qload=$(systemctl show -p LoadState --value "$q.service")
    echo "recovery bundle leg: $q.service load=$qload bundle state=$qstate" >/dev/ttyS0
    if [ "$qload" = not-found ] || [ "$qload" = masked ]; then
        [ "$qstate" = missing ] || [ "$q.service" = "$unit" ] || { echo "recovery bundle leg: $q.service is not installed but the bundle reports '$qstate', want missing"; exit 1; }
    else
        [ -n "$qstate" ] && [ "$qstate" != missing ] || { echo "recovery bundle leg: $q.service is installed but the bundle reports '$qstate'"; exit 1; }
    fi
done
containers=$(podman ps -a --format '{{.Names}}')
if [ -z "$containers" ]; then
    echo "recovery bundle leg: podman lists no containers and no image exists to create one, container logs not exercised" >/dev/ttyS0
fi
for c in $containers; do
    [ -f "$ex/bundle/containers/$c.log" ] || { echo "recovery bundle leg: no container log for $c"; exit 1; }
done
[ -f "$ex/bundle/containers/$leg_c.log" ] || { echo "recovery bundle leg: no container log for the probe container"; exit 1; }
jq -e --arg p "containers/$leg_c.log" '([.failures[] | select(.step == $p)] | length == 0) and ([.files[] | select(.path == $p and .state != "failed")] | length == 1)' "$ex/bundle/manifest.json" >/dev/null || {
    jq -c --arg p "containers/$leg_c.log" '[.failures[] | select(.step == $p)], [.files[] | select(.path == $p)]' "$ex/bundle/manifest.json" >/dev/ttyS0 2>&1
    echo "recovery bundle leg: the probe container's log was not captured cleanly"
    exit 1
}
jq -e '.files[] | select(.path == "journal/all.log") | .kept_range.since != null and (.state == "ok" or .state == "journal_short")' "$ex/bundle/manifest.json" >/dev/null || { echo "recovery bundle leg: the journal file has no kept range in the manifest"; exit 1; }
rm -rf "$arch" "$out" "$ex" /etc/systemd/system/$dummy.service
systemctl daemon-reload
echo "recovery bundle leg: PASS $arch"
GUEST
}

phase_fault_recovery_bundle() {
    local out rc=0
    out=$(mktemp)
    recovery_bundle_guest_script | base64 | tr -d '\n' >"$out.payload"
    SSH_TIMEOUT=240 _ssh "base64 -d <<<'$(cat "$out.payload")' | bash" >"$out" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] && grep -Fq 'recovery bundle leg: PASS' "$out"; then
        ok "recovery-bundle writes a 600 archive under /data/pithead with the stack down, carrying a failed unit's journal lines (#4038)"
    else
        [ "$rc" -eq 0 ] && rc=1
        bad "recovery-bundle did not produce the expected archive with the stack down (#4038, exit $rc): $(tail -n 3 "$out" | os_redact_addr | tr '\n' ' ' | cut -c1-300)"
    fi
    if wait_serial 'Support bundle written: /data/pithead/support-bundles/support-bundle-' 30; then
        ok "recovery-bundle prints the archive path where the serial console shows it (#4038)"
    else
        bad "the archive path never reached the serial console (#4038)"
    fi
    rm -f "$out" "$out.payload"
}
