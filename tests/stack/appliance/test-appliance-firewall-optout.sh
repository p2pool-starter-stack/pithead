# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: tor_egress_firewall=false is refused on the appliance and accepted on DIY (#4709) =="
FWB="$SANDBOX/fwb"
mkdir -p "$FWB" && cp "$ROOT/VERSION" "$FWB/VERSION"
printf '{ "monero": {"wallet_address":"%s"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "network":{"tor_egress_firewall":false} }' "$WALLET" >"$FWB/config.json"
fw_parse() {
    (
        cd "$FWB" || exit
        # shellcheck disable=SC1090
        PITHEAD_CONFIG_FILE="$FWB/config.json" source "$STACK"
        set +e
        # shellcheck disable=SC2329
        log() { :; }
        PITHEAD_APPLIANCE="$1" parse_and_validate_config 2>&1
        printf '|rc=%s' "$?"
    )
}
fwout=$(fw_parse 1)
assert_contains "appliance refuses the firewall opt-out" "$fwout" "tor_egress_firewall=false is not allowed on the appliance"
assert_not_contains "and does not fall through to success" "$fwout" "|rc=0"
fwout=$(fw_parse 0)
assert_contains "DIY still accepts the opt-out" "$fwout" "|rc=0"
assert_not_contains "DIY gets no appliance refusal" "$fwout" "not allowed on the appliance"
jq '.network.tor_egress_firewall = true' "$FWB/config.json" >"$FWB/c.tmp" && mv "$FWB/c.tmp" "$FWB/config.json"
assert_contains "appliance accepts the firewall left on" "$(fw_parse 1)" "|rc=0"
unset FWB fwout fw_parse
