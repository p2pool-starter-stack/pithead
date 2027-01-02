# shellcheck shell=bash
# Focused P2Pool and XvB opt-out rule selection and readback (#2790).
cnfw_apply false false '' true true false
assert_eq "P2Pool and enabled direct XvB receive only their own exemptions" "$(run_sourced "$V" tor_egress_sync_ips)" $'172.28.0.28\n172.28.0.29'
CN_CHOICE_BOOT="$(run_sourced "$V" render_tor_egress_boot_unit /usr/sbin/iptables 172.28.0.0/24 172.28.0.25 172.28.0.28 172.28.0.29)"
assert_contains "boot restores the selected P2Pool exemption" "$CN_CHOICE_BOOT" "-s 172.28.0.28 -j ACCEPT"
assert_contains "boot restores the selected XvB exemption" "$CN_CHOICE_BOOT" "-s 172.28.0.29 -j ACCEPT"
assert_contains "boot checks P2Pool's current choice marker" "$CN_CHOICE_BOOT" "$(run_sourced "$V" tor_egress_choice_marker)/p2pool"
assert_contains "boot checks XvB's current choice marker" "$CN_CHOICE_BOOT" "$(run_sourced "$V" tor_egress_choice_marker)/xvb"
# Keep the old unit text, as if its rewrite failed after disabling P2Pool. Its ExecStart must
# read the current marker and refuse to restore the stale ACCEPT on the next boot.
CN_BOOT_CALLS="$V/choice-boot-calls"
export CN_BOOT_CALLS
cat >"$V/bin/choice-boot-iptables" <<'IPT'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CN_BOOT_CALLS"
IPT
chmod +x "$V/bin/choice-boot-iptables"
CN_OLD_BOOT="$(run_sourced "$V" render_tor_egress_boot_unit "$V/bin/choice-boot-iptables" 172.28.0.0/24 172.28.0.25 172.28.0.28)"
CN_OLD_ACCEPT="$(sed -n "/-s 172.28.0.28 -j ACCEPT/s/^ExecStart=\/bin\/bash -c '\(.*\)'$/\1/p" <<<"$CN_OLD_BOOT")"
assert_eq "old boot unit has a runnable conditional choice rule" "$([ -n "$CN_OLD_ACCEPT" ] && echo yes)" yes
: >"$CN_BOOT_CALLS"
bash -c "$CN_OLD_ACCEPT"
assert_contains "selected choice restores its boot ACCEPT" "$(cat "$CN_BOOT_CALLS")" "-s 172.28.0.28 -j ACCEPT"
rmdir "$(run_sourced "$V" tor_egress_choice_marker)/p2pool"
: >"$CN_BOOT_CALLS"
bash -c "$CN_OLD_ACCEPT"
assert_eq "old boot unit cannot restore a disabled choice after rewrite failure" "$(cat "$CN_BOOT_CALLS")" ""
CN_CHOICE_NFT="$(run_sourced "$V" render_tor_egress_nft 172.28.0.0/24 172.28.0.25 '' 172.28.0.28 172.28.0.29)"
assert_contains "nft permits P2Pool before the subnet drop" "$CN_CHOICE_NFT" "ip saddr 172.28.0.28 accept"
assert_contains "nft permits XvB before the subnet drop" "$CN_CHOICE_NFT" "ip saddr 172.28.0.29 accept"
CN_CHOICE_NFT_LIVE='{"nftables":[{"chain":{"name":"forward"}},
{"rule":{"chain":"forward","expr":[{"match":{"op":"==","left":{"payload":{"protocol":"ip","field":"saddr"}},"right":"172.28.0.28"}},{"accept":null}]}},
{"rule":{"chain":"forward","expr":[{"match":{"op":"==","left":{"payload":{"protocol":"ip","field":"saddr"}},"right":"172.28.0.29"}},{"accept":null}]}},
{"rule":{"chain":"forward","expr":[{"match":{"op":"==","left":{"payload":{"protocol":"ip","field":"saddr"}},"right":{"prefix":{"addr":"172.28.0.0","len":24}}}},{"drop":null}]}}]}'
if run_sourced "$V" tor_egress_sync_rules_match nft "$CN_CHOICE_NFT_LIVE"; then
    ok "nft readback accepts both selected choice exemptions"
else bad "nft readback accepts both selected choice exemptions" "live rule mismatch"; fi
CN_CHOICE_RULES=$'-A DOCKER-USER -m comment --comment pithead-tor-egress -s 172.28.0.28 -j ACCEPT\n-A DOCKER-USER -m comment --comment pithead-tor-egress -s 172.28.0.29 -j ACCEPT\n-A DOCKER-USER -m comment --comment pithead-tor-egress -s 172.28.0.0/24 -j DROP'
if run_sourced "$V" tor_egress_sync_rules_match iptables "$CN_CHOICE_RULES"; then
    ok "readback accepts only the two selected choice exemptions"
else bad "readback accepts only the two selected choice exemptions" "live rule mismatch"; fi
cnfw_apply false false '' false false false
assert_eq "disabled XvB never exempts the proxy" "$(run_sourced "$V" tor_egress_sync_ips)" ""
if run_sourced "$V" tor_egress_sync_rules_match nft "$CN_CHOICE_NFT_LIVE"; then
    bad "nft readback rejects stale choice exemptions" "accepted stale public-dial rules"
else ok "nft readback rejects stale choice exemptions"; fi
if run_sourced "$V" tor_egress_sync_rules_match iptables "$CN_CHOICE_RULES"; then
    bad "readback rejects stale choice exemptions" "accepted stale public-dial rules"
else ok "readback rejects stale choice exemptions"; fi
CN_DON_FILE="$V/donation-destination.json"
cnfw_donation_fixture() {
    case "$1" in
    clearnet) printf '%s\n' '{"recipient":"Pithead","project_address":"48edfHu7V9Z84YzzMa6fUueoELZ9ZRXq9VetWzYGzKt52XU5xvqgzYnDK9URnRoJMk1j8nLwEVsaSWJ4fhdUyZijBGUicoD","endpoint":"donation.example:3333","kind":"clearnet","tls_fingerprint":"abababababababababababababababababababababababababababababababab"}' >"$CN_DON_FILE" ;;
    onion) printf '%s\n' '{"recipient":"Pithead","project_address":"48edfHu7V9Z84YzzMa6fUueoELZ9ZRXq9VetWzYGzKt52XU5xvqgzYnDK9URnRoJMk1j8nLwEVsaSWJ4fhdUyZijBGUicoD","endpoint":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion:3333","kind":"onion","tls_fingerprint":""}' >"$CN_DON_FILE" ;;
    blank) sed 's/"recipient":"Pithead"/"recipient":" "/' "$CN_DON_FILE" >"$CN_DON_FILE.tmp" && mv "$CN_DON_FILE.tmp" "$CN_DON_FILE" ;;
    stream) {
        printf '%s\n' '{}'
        cat "$CN_DON_FILE"
    } >"$CN_DON_FILE.tmp" && mv "$CN_DON_FILE.tmp" "$CN_DON_FILE" ;;
    bom) { printf '\357\273\277' && cat "$CN_DON_FILE"; } >"$CN_DON_FILE.tmp" && mv "$CN_DON_FILE.tmp" "$CN_DON_FILE" ;;
    latin1) sed $'s/"recipient":"Pithead"/"recipient":"Pithead\xff"/' "$CN_DON_FILE" >"$CN_DON_FILE.tmp" && mv "$CN_DON_FILE.tmp" "$CN_DON_FILE" ;;
    empty) printf '%s\n' '{"recipient":"","project_address":"","endpoint":"","kind":"","tls_fingerprint":""}' >"$CN_DON_FILE" ;;
    esac
}
cnfw_donation_fixture clearnet
cnfw_apply false false '' false false true true false
assert_eq "donation off Tor exempts the proxy address" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" "172.28.0.29"
assert_eq "donation off Tor is an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" yes
cnfw_apply false false '' false true false true false
assert_eq "XvB and donation together list the proxy address once" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" "172.28.0.29"
cnfw_apply false false '' false false true true true
assert_eq "donation on Tor never exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" ""
assert_eq "donation on Tor is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_apply false false '' false false true false false
assert_eq "disabled donation never exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" ""
assert_eq "disabled donation is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_donation_env() {
    seed_env
    printf '%s\n' 'DONATION_ENABLED=true' 'DONATION_TOR_ENABLED=false' >>"$V/.env"
}
cnfw_donation_env
cnfw_donation_fixture empty
assert_eq "unavailable donation destination never exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" ""
assert_eq "unavailable donation destination is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_donation_fixture onion
assert_eq "onion donation destination never exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" ""
assert_eq "onion donation destination is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_donation_fixture clearnet
cnfw_donation_fixture blank
assert_eq "whitespace-only recipient is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_donation_fixture clearnet
cnfw_donation_fixture stream
assert_eq "a file with a second JSON value is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
for CN_DON_BAD in bom latin1; do
    cnfw_donation_fixture clearnet
    cnfw_donation_fixture "$CN_DON_BAD"
    assert_eq "a $CN_DON_BAD file is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
done
cnfw_donation_fixture clearnet
mkdir -p "$V/dashboard/mining_dashboard/config"
cp "$CN_DON_FILE" "$V/dashboard/mining_dashboard/config/donation.json"
assert_eq "the packaged default path opens the exemption for a clearnet destination" "$(run_sourced "$V" tor_egress_choice_active donation && echo yes)" yes
rm -f "$V/dashboard/mining_dashboard/config/donation.json"
assert_eq "no packaged destination file is not an active choice" "$(run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
assert_eq "available clearnet destination exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" "172.28.0.29"
assert_eq "available clearnet destination is an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" yes
rm -f "$CN_DON_FILE"
assert_eq "missing donation destination never exempts the proxy" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_sync_ips)" ""
assert_eq "missing donation destination is not an active choice" "$(DONATION_DESTINATION_FILE="$CN_DON_FILE" run_sourced "$V" tor_egress_choice_active donation && echo yes)" ""
cnfw_apply false false '' false false true true false
CN_DON_BOOT="$(run_sourced "$V" render_tor_egress_boot_unit "$V/bin/choice-boot-iptables" 172.28.0.0/24 172.28.0.25 172.28.0.29)"
assert_contains "boot checks the donation choice marker for the proxy address" "$CN_DON_BOOT" "$(run_sourced "$V" tor_egress_choice_marker)/donation"
assert_contains "boot still checks the XvB choice marker for the proxy address" "$CN_DON_BOOT" "$(run_sourced "$V" tor_egress_choice_marker)/xvb"
CN_DON_CMD="$(sed -n "s/^ExecStart=\/bin\/bash -c '\(.*\)'$/\1/p" <<<"$CN_DON_BOOT")"
CN_DON_MARK="$(run_sourced "$V" tor_egress_choice_marker)"
rm -rf "$CN_DON_MARK"
: >"$CN_BOOT_CALLS"
bash -c "$CN_DON_CMD"
assert_eq "boot restores no proxy exception when no choice marker exists" "$(cat "$CN_BOOT_CALLS")" ""
mkdir -p "$CN_DON_MARK/donation"
bash -c "$CN_DON_CMD"
assert_contains "donation marker alone restores the proxy exception at boot" "$(cat "$CN_BOOT_CALLS")" "-s 172.28.0.29 -j ACCEPT"
rm -rf "$CN_DON_MARK"
