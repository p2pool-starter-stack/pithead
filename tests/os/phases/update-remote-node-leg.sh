# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
: "${OS_RUN_SUITE:?source via the suite runner}"
_update_remote_node_unwedge_tor() {
    _ssh bash -s <<'GUEST'
set -e
cd /data/pithead
data=$(sed -n 's/^TOR_DATA_DIR=//p' .env)
rm -f docker-compose.override.yml
docker compose stop tor >/dev/null 2>&1 || true
if [ -f "$data/state" ]; then
    rc=0
    grep -vx -e 'CircuitBuildAbandonedCount 1000' -e 'TotalBuildTimes 1000' "$data/state" >"$data/state.leg6" || rc=$?
    [ "$rc" -le 1 ] || { echo "tor state unreadable (grep rc=$rc)"; exit 1; }
    cat "$data/state.leg6" >"$data/state"
    rm -f "$data/state.leg6"
fi
docker compose up -d --no-deps --force-recreate tor >/dev/null 2>&1 || { echo "tor could not be recreated"; exit 1; }
for _ in $(seq 90); do
    s=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$(docker compose ps -aq tor | head -n 1)" 2>/dev/null) || s=unreadable
    [ "$s" = healthy ] && exit 0
    sleep 10
done
echo "tor health after 15 min: ${s:-unreadable}"
exit 1
GUEST
}

_update_remote_node_booted_slot() {
    SSH_TIMEOUT=20 _ssh "sed -n 's/.*rauc\.slot=\([AB]\).*/\1/p' /proc/cmdline" 2>/dev/null
}

_update_remote_node_state() {
    _ssh "sed -n 's/^DASHBOARD_PROXY_SECRET=/X-Pithead-Proxy-Secret: /p' /data/pithead/.env | curl -sS --max-time 5 --header @- $1 http://127.0.0.1:8000/api/state"
}

_update_remote_node_dashboard_row() {
    local deadline
    deadline=$(($(date +%s) + 300))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if _update_remote_node_state -f 2>/dev/null | jq -e '.monero.health.level == "red" and (.monero.health.reasons[0] | startswith("hostname no longer allowed, use an IP literal"))' >/dev/null 2>&1; then
            ok "leg 6: the dashboard state reports the Monero node down with the migration message"
            return
        fi
        sleep 10
    done
    bad "leg 6: the dashboard state carries no migration message for the Monero node (5 min bound)"
    {
        # shellcheck disable=SC2016
        _ssh 'echo "dashboard-env=[$(docker exec dashboard printenv REMOTE_NODE_MIGRATION 2>&1)] env-file=[$(grep ^REMOTE_NODE_MIGRATION= /data/pithead/.env)]"; docker logs --since 10m dashboard 2>&1 | grep -m 3 "Data Collection Error"'
        _update_remote_node_state '-o /dev/null -w api-state-http=%{http_code}'
        echo
        _update_remote_node_state -f | jq -c '.monero.health'
    } 2>&1 | os_redact_addr | cut -c1-300 | sed 's/^/leg 6 dashboard diag: /'
}

_update_remote_node_leg_body() {
    info "leg 6 — a remote node given by hostname must not roll the update back (#4710)"
    if [ "${LEG4_PITHEAD_BOOT_PROVED:-0}" != "1" ]; then
        it_skip_leg "hostname remote node does not roll back an update (#4710)" \
            "leg 4 did not reach a committed, provisioned guest on this run, so there is no live pithead-boot to update" missing
        return
    fi
    local bundle brc tag srv srv_pid host_addr port=8932 aged out before serial_mark deadline slot_before slot journal verb
    bundle=$(_build_bundle v3wedge)
    brc=$?
    if [ "$brc" -ne 0 ] || [ -z "$bundle" ]; then
        bundle_build_evidence
        bad "leg 6: the bundle build failed — read the build output above (/tmp/os-fault-bundle.log)"
        return
    fi
    tag="v$(tr -d ' \t\r\n' <VERSION)"
    srv=$(mktemp -d)
    cp "$bundle" "$srv/pithead-os-$tag.raucb"
    printf '{"tag_name":"%s","html_url":"http://bench.invalid/rel","assets":[{"name":"pithead-os-%s.raucb","size":%s}]}' \
        "$tag" "$tag" "$(wc -c <"$srv/pithead-os-$tag.raucb" | tr -d ' ')" >"$srv/releases-latest.json"
    host_addr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -n "$host_addr" ] || host_addr="192.168.122.1"
    if ! srv_pid=$(_serve_update_dir "$srv" "$port"); then
        rm -rf "$srv"
        bad "leg 6: the bench release server never answered on :$port — the harness, not the product"
        return
    fi
    if ! aged=$(aged_version "${tag#v}") || ! _ssh "printf 'http://$host_addr:$port' > /data/pithead/os-update-test-base && printf '%s\n' '$aged' > /data/pithead/VERSION"; then
        kill "$srv_pid" 2>/dev/null
        rm -rf "$srv"
        bad "leg 6: could not age the guest or plant the update-server seam"
        return
    fi
    if ! _update_remote_node_unwedge_tor; then
        kill "$srv_pid" 2>/dev/null
        rm -rf "$srv"
        bad "leg 6: the wedged Tor left by the earlier legs did not come back healthy (15 min bound), so this update could only commit through the network advisory"
        return
    fi
    ok "leg 6: Tor is healthy again before the update, so the boot gate judges the remote node, not a network fault"
    if ! _ssh "cd /data/pithead && cp config.json config.json.leg6 && jq '.monero.mode = \"remote\" | .monero.remote = {host: \"node.invalid\", rpc_port: 18081, zmq_port: 18083}' config.json.leg6 >config.json"; then
        kill "$srv_pid" 2>/dev/null
        rm -rf "$srv"
        bad "leg 6: could not seed a hostname remote node into the guest's config"
        return
    fi
    ok "leg 6: the guest's config names its Monero node by hostname"
    _ssh 'rm -f /data/pithead/data/os-update/.check-stamp /data/pithead/data/os-update/.check-stamp-short'
    out=$(_os_step '{"action":"check"}' 120)
    if [ "$(printf '%s' "$out" | jq -r '.status')" = "checked" ]; then
        out=$(_os_step "{\"action\":\"download\",\"version\":\"$tag\"}" 900)
        [ "$(printf '%s' "$out" | jq -r '.status')" = "downloaded" ] && out=$(_os_step '{"action":"verify"}' 180)
        [ "$(printf '%s' "$out" | jq -r '.status')" = "verified" ] && out=$(_os_step '{"action":"install"}' 900)
    fi
    kill "$srv_pid" 2>/dev/null
    rm -rf "$srv"
    if [ "$(printf '%s' "$out" | jq -r '.status')" != "installed" ]; then
        bad "leg 6: the dashboard could not check, download, verify and install the bundle (got: $(printf '%s' "$out" | os_redact_addr | cut -c1-200))"
        return
    fi
    serial_mark=$(wc -c <"$SERIAL") || {
        bad "leg 6: could not mark the serial console before the reboot"
        return
    }
    slot_before=$(_update_remote_node_booted_slot)
    case "$slot_before" in A | B) ;; *)
        bad "leg 6: could not read the booted RAUC slot before the reboot (got '${slot_before:-none}')"
        return
        ;;
    esac
    before=$(_boot_id) || {
        bad "leg 6: could not read the boot id before the reboot intent"
        return
    }
    _os_step '{"action":"reboot"}' 30 >/dev/null 2>&1 || true
    _wait_new_boot "$before" 420 || {
        bad "leg 6: guest never returned after booting the updated slot"
        return
    }
    deadline=$(($(date +%s) + 1800))
    journal=""
    while [ "$(date +%s)" -lt "$deadline" ]; do
        journal=$(_ssh "journalctl -u pithead-boot -b 0 2>/dev/null" 2>/dev/null)
        grep -qF 'booted slot committed' <<<"$journal" && break
        slot=$(_update_remote_node_booted_slot)
        [ -n "$slot" ] && [ "$slot" != "$slot_before" ] || break
        sleep 15
    done
    slot=$(_update_remote_node_booted_slot)
    if [ -n "$slot" ] && [ "$slot" != "$slot_before" ] && grep -qF 'booted slot committed' <<<"$journal"; then
        ok "leg 6: the updated slot committed with a hostname remote node and did not fall back"
    else
        bad "leg 6: expected the updated slot (not $slot_before) committed, got slot '${slot:-none}' — the hostname config rolled the update back"
        return
    fi
    if grep -qF 'remote node down (monero): hostname no longer allowed, use an IP literal' <<<"$journal"; then
        ok "leg 6: the boot journal shows 'remote node down' with the migration message"
    else
        bad "leg 6: the boot journal has no 'remote node down' migration line"
    fi
    out=$(tail -c "+$((serial_mark + 1))" "$SERIAL")
    if grep -qF 'remote node down (monero): hostname no longer allowed, use an IP literal' <<<"$out"; then
        ok "leg 6: the console shows 'remote node down' with the migration message"
    else
        bad "leg 6: the serial console has no 'remote node down' migration line"
    fi
    for verb in status doctor; do
        out=$(_ssh "cd /data/pithead && ./pithead $verb 2>&1")
        if grep -qF 'remote node down (monero): hostname no longer allowed, use an IP literal' <<<"$out"; then
            ok "leg 6: 'pithead $verb' shows the migration message"
        else
            bad "leg 6: 'pithead $verb' does not show the migration message"
            {
                _ssh 'cd /data/pithead && grep "^REMOTE_NODE_MIGRATION=" .env; stat -c "env-mtime=%y" .env'
                tail -n 15 <<<"$out"
            } 2>&1 | os_redact_addr | cut -c1-200 | sed "s/^/leg 6 $verb diag: /"
        fi
    done
    brc=0
    # shellcheck disable=SC2016
    _ssh 'grep -qF "REMOTE_NODE_MIGRATION=" /data/pithead/docker-compose.yml; rc=$?; [ "$rc" != 1 ] || ! grep -q "^tag " /opt/pithead/COMPOSE_SOURCE || rc=10; exit "$rc"' || brc=$?
    if [ "$brc" = 10 ]; then
        it_skip_leg "leg 6: the dashboard state reports the migrated remote node (#4710)" \
            "this image ships the docker-compose.yml of its already-released VERSION tag (#1215), which passes no REMOTE_NODE_MIGRATION to the dashboard; an image for the next, untagged version ships the tree's file and runs this check" missing
    else
        _update_remote_node_dashboard_row
    fi
    out=$(_ssh 'cd /data/pithead && ./pithead apply -y 2>&1; echo "apply-rc=$?"')
    if grep -qF 'hostname no longer allowed, use an IP literal' <<<"$out" && grep -qxF 'apply-rc=1' <<<"$out"; then
        ok "leg 6: an operator 'apply' on the same config still refuses the hostname"
    else
        bad "leg 6: an operator 'apply' did not refuse the hostname config"
    fi
}

_update_remote_node_leg_restore() {
    _ssh 'cd /data/pithead && { [ ! -f config.json.leg6 ] || { mv -f config.json.leg6 config.json && ./pithead apply -y >/dev/null 2>&1; }; }' ||
        bad "leg 6: could not restore the guest's config and re-apply it"
}

phase_update_remote_node_leg() {
    local fail_before=$FAIL
    _update_remote_node_leg_body
    _update_remote_node_leg_restore
    if [ "$FAIL" -gt "$fail_before" ]; then
        rollback_evidence "$SERIAL.leg6-evidence"
        info "leg 6 failure evidence kept at $SERIAL.leg6-evidence"
        bash scripts/sanitize-test-log.sh --lines 200 "$SERIAL.leg6-evidence"
    fi
}
