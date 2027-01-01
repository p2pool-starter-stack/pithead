# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== black-box: restore reports the firewall from the restored setting, not from validator text (#4928) =="
build_backup_sandbox
RFW="$SANDBOX/restore-firewall"
RFW_SRC="$RFW/roots/${BK#/}"
mkdir -p "$RFW_SRC"
cp "$BK/.env" "$BK/Caddyfile" "$RFW_SRC/"
cp "$BK/config.json" "$RFW/base.json"

rfw_case() {
    local mode="$1" stored="$2" name="$3" warned="$4" rendered="$5" label="$6" out rc text
    jq --argjson stored "$stored" --arg name "$name" \
        '.network.tor_egress_firewall = $stored | .workers.list = [{name: $name}, {name: $name}]' \
        "$RFW/base.json" >"$RFW_SRC/config.json"
    tar -czf "$RFW/backup.tar.gz" -C "$RFW/roots" "${BK#/}/config.json" "${BK#/}/.env" "${BK#/}/Caddyfile"

    out=$(cd "$BK" && PITHEAD_APPLIANCE="$mode" PATH="$BK/bin:$PATH" ./pithead restore -y "$RFW/backup.tar.gz" 2>&1)
    rc=$?
    assert_rc "administrative restore succeeds: $label" "$rc" 0
    text=$([[ "$out" != *"the firewall stays enforced"* ]] || echo warned)
    assert_eq "administrative restore firewall warning: $label" "$text" "$warned"
    assert_eq "administrative restore renders the firewall: $label" \
        "$(sed -n 's/^TOR_EGRESS_FIREWALL=//p' "$BK/.env")" "$rendered"

    sed -i 's/^TOR_EGRESS_FIREWALL=.*/TOR_EGRESS_FIREWALL=unset/' "$BK/.env"
    out=$(cd "$BK" && PITHEAD_APPLIANCE="$mode" PATH="$BK/bin:$PATH" run_sourced "$BK" restore_apply "$RFW/backup.tar.gz" "" "$RFW/errf" 2>&1)
    rc=$?
    assert_rc "setup restore succeeds: $label" "$rc" 0
    text=$([[ "$out" != *"the firewall stays enforced"* ]] || echo warned)
    assert_eq "setup restore firewall warning: $label" "$text" "$warned"
    assert_eq "setup restore renders the firewall: $label" \
        "$(sed -n 's/^TOR_EGRESS_FIREWALL=//p' "$BK/.env")" "$rendered"
}

RFW_NAME="network.tor_egress_firewall=false"
rfw_case 0 false "$RFW_NAME" "" false "DIY, firewall off, worker named like the setting"
rfw_case 1 true "$RFW_NAME" "" true "appliance, firewall on, worker named like the setting"
rfw_case 0 false rig "" false "DIY, firewall off, ordinary worker name"
rfw_case 1 false rig warned true "appliance, firewall off in the backup"
rfw_case 1 '"no"' rig warned true "appliance, firewall off as a string in the backup"
