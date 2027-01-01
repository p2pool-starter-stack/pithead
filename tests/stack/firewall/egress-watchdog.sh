# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

printf 'appliance\tupdate fetch\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\ttime sync\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 80\nappliance\tmonero\tallow\tallow\thost\tnone\tnone\tchoice:monero tcp 18080\nappliance\ttari\tallow\tallow\thost\tnone\tnone\tchoice:tari tcp 18189\nappliance\tpull\tbuild\tbuild\thost\tnone\tnone\tallowlisted tcp 443\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 4247\n' >>"$EAU/map-nolan.tsv"
EAU_CLS=$(run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-nolan.tsv" "" "monero")
assert_contains "host-route rows with an audit match render an allowlisted class, ports merged" "$EAU_CLS" 'tcp dport { 443, 80 } counter comment "allowlisted"'
assert_contains "an enabled operator choice renders its own choice class" "$EAU_CLS" 'tcp dport { 18080 } counter comment "choice"'
assert_not_contains "a choice's switch is its own: Tari's port is not labelled while only Monero's is on" "$EAU_CLS" "18189"
assert_not_contains "a choice the operator did not make is not labelled, so its traffic stays outside" "$EAU_CLS" "4247"
assert_not_contains "no choice enabled renders no choice class" "$(run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-nolan.tsv" "" "")" 'comment "choice"'
assert_eq "classes add counters only: still no terminal verdict anywhere" \
    "$(printf '%s\n' "$EAU_CLS" | grep -Ec '(^|[[:space:]])(accept|drop|reject)([[:space:]]|$)')" "0"
assert_contains "IPv6 traffic to an allowlisted port is classed even when the map has no lan row" "$EAU_CLS" \
    'meta nfproto ipv6 oifname != "lo" ct state != { established, related } ip6 daddr != { fe80::/10, ff00::/8 } tcp dport { 443, 80 } counter comment "allowlisted"'
assert_contains "the committed map classes host DNS to whatever resolver the network handed out as allowlisted, udp, v4 and v6 alike" "$EAU_REPO" 'udp dport { 123, 53 } counter comment "allowlisted"'
assert_contains "and tcp" "$EAU_REPO" 'tcp dport { 443, 80, 53 } counter comment "allowlisted"'

echo "== boot path: the overlay script's own sequence, with only the audit slice sourced =="
EAU_BOOT="$EAU/boot"
mkdir -p "$EAU_BOOT"
printf 'XVB_ENABLED=true\nXVB_TOR_ENABLED=false\nMONERO_CLEARNET_SYNC=true\nTARI_CLEARNET_SYNC=false\n' >"$EAU_BOOT/env-on"
printf 'XVB_ENABLED=true\nXVB_TOR_ENABLED=true\n' >"$EAU_BOOT/env-off"
eau_boot() {
    (
        export PATH="$EAU/bin:$PATH" OS_TYPE=Linux ENV_FILE="$1" EAU_NFT_CAPTURE=1 PITHEAD_EGRESS_AUDIT_STATE="$EAU_BOOT/state"
        log() { printf '%s\n' "$1"; }
        warn() { printf '%s\n' "$1" >&2; }
        . "$ROOT/lib/pithead/02f-host-egress-audit.sh"
        apply_host_egress_audit "$ROOT/data/egress-map.tsv"
    ) 2>"$EAU_BOOT/stderr"
}
rm -f "$EAU/load.nft" "$EAU_BOOT/state"
eau_boot "$EAU_BOOT/env-on" >/dev/null
assert_eq "the boot path with only the slice sourced prints nothing on stderr" "$(cat "$EAU_BOOT/stderr")" ""
assert_contains "the boot-loaded table counts a Monero clearnet sync choice and the XvB direct choice (two switches) while theirs are on" "$(cat "$EAU/load.nft")" 'tcp dport { 18080, 4247 } counter comment "choice"'
assert_not_contains "a switch that is off labels nothing" "$(cat "$EAU/load.nft")" "18189"
rm -f "$EAU/load.nft" "$EAU_BOOT/state"
eau_boot "$EAU_BOOT/env-off" >/dev/null
assert_not_contains "with every switch off the boot-loaded table has no choice class" "$(cat "$EAU/load.nft")" 'comment "choice"'
rm -f "$EAU/load.nft" "$EAU_BOOT/state"
eau_boot "$EAU_BOOT/absent" >/dev/null
assert_eq "an absent env file is no choice, and still prints nothing on stderr" "$(cat "$EAU_BOOT/stderr")" ""
eau_cli_choices() {
    local k out=""
    for k in monero tari p2pool xvb donation; do
        case $k in
        monero) [ "$(env_get MONERO_CLEARNET_SYNC)" = true ] && out="$out $k" ;;
        tari) [ "$(env_get TARI_CLEARNET_SYNC)" = true ] && out="$out $k" ;;
        *) tor_egress_choice_active "$k" && out="$out $k" ;;
        esac
    done
    echo $out
}
for eau_case in MONERO_CLEARNET_SYNC=true TARI_CLEARNET_SYNC=true P2POOL_CLEARNET=true XVB_ENABLED=true+XVB_TOR_ENABLED=false DONATION_ENABLED=true+DONATION_TOR_ENABLED=false XVB_ENABLED=true DONATION_ENABLED=true+XVB_TOR_ENABLED=false 'P2POOL_CLEARNET="true"' "P2POOL_CLEARNET='true'" 'P2POOL_CLEARNET="true'; do
    printf '%s\n' "${eau_case//+/$'\n'}" >"$EAU/.env"
    assert_eq "the slice's own choice reader agrees with the CLI's for: $eau_case" \
        "$(ENV_FILE="$EAU/.env" bash -c ". '$ROOT/lib/pithead/02f-host-egress-audit.sh'; host_egress_audit_choices" | xargs)" \
        "$(run_sourced "$EAU" eau_cli_choices)"
done
rm -f "$EAU/.env"

echo "== noise class: the traffic an idle appliance sends by itself never reads as a leak (#4385) =="
assert_contains "link-local, multicast and broadcast destinations get their own non-alerting noise class (v4)" "$EAU_R" \
    'ip daddr { 224.0.0.0/4, 169.254.0.0/16, 255.255.255.255 } counter comment "noise"'
assert_contains "and IPv6 link-local and multicast destinations their own (v6)" "$EAU_R" \
    'meta nfproto ipv6 oifname != "lo" ct state != { established, related } ip6 daddr { fe80::/10, ff00::/8 } counter comment "noise"'
assert_contains "IPv6 neighbour discovery and MLD to a non-link-local peer is noise by ICMPv6 type, outside the two destination ranges so a packet is subtracted once" "$EAU_R" \
    'ip6 daddr != { fe80::/10, ff00::/8 } icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-query, mld-listener-report, mld-listener-done, mld2-listener-report } counter comment "noise"'
assert_contains "the ICMPv6 noise class ships with the table whether or not it has lan rows" "$EAU_NOLAN" 'icmpv6 type { nd-router-solicit'
assert_contains "the noise classes ship with the table whether or not it has lan rows" "$EAU_NOLAN" 'counter comment "noise"'
assert_contains "a class rule never counts a noise destination, so one packet is never subtracted from outside twice" "$EAU_CLS" \
    'ip daddr != { 224.0.0.0/4, 169.254.0.0/16, 255.255.255.255 } tcp dport { 443, 80 }'
assert_contains "and the IPv6 class rule excludes IPv6 noise destinations the same way" "$EAU_REPO" \
    'ip6 daddr != { fe80::/10, ff00::/8 } udp dport { 123, 53 }'
printf 'appliance\tntp\tallow\tallow\thost\tnone\tnone\tallowlisted udp 123\n' >>"$EAU/map-nolan.tsv"
EAU_UDP=$(run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-nolan.tsv" "" "")
assert_contains "an audit cell naming udp renders a udp dport class, so NTP time sync is countable" "$EAU_UDP" \
    'udp dport { 123 } counter comment "allowlisted"'
assert_not_contains "a udp cell never rides the tcp class" "$EAU_UDP" 'tcp dport { 123 }'
assert_contains "the committed map labels the appliance's NTP flow, so time sync never reads as a leak" "$EAU_REPO" \
    'udp dport { 123, 53 } counter comment "allowlisted"'
assert_contains "the committed map renders the non-alerting noise classes an idle appliance sends by itself" "$EAU_REPO" \
    'ip daddr { 224.0.0.0/4, 169.254.0.0/16, 255.255.255.255 } counter comment "noise"'
assert_contains "including the IPv6 link-local and multicast class" "$EAU_REPO" \
    'ip6 daddr { fe80::/10, ff00::/8 } counter comment "noise"'
cp "$EAU/json" "$EAU/json.plain"
jq '.nftables += [{"rule":{"comment":"noise","expr":[{"counter":{"packets":9,"bytes":900}}]}}]' "$EAU/json.plain" >"$EAU/json"
EAU_N=$(eau_run host_egress_audit_counters)
assert_eq "link-local, multicast and broadcast packets get a noise class and stay out of outside" "$EAU_N" \
    '{"counters":[{"packets":7,"bytes":700},{"packets":42,"bytes":3780},{"packets":13,"bytes":1170},{"packets":9,"bytes":900}],"would_drop":55,"allowlisted":0,"choice":0,"noise":9,"outside":46}'
cp "$EAU/json.plain" "$EAU/json"

eau_set() {
    jq -n --argjson w "$1" --argjson a "$2" --argjson c "$3" --argjson n "${4:-null}" \
        '[{rule: {comment: "would_drop", expr: [{counter: {packets: $w, bytes: 0}}]}},
        {rule: {comment: "allowlisted", expr: [{counter: {packets: $a, bytes: 0}}]}},
        {rule: {comment: "choice", expr: [{counter: {packets: $c, bytes: 0}}]}}]
        + (if $n == null then [] else [{rule: {comment: "noise", expr: [{counter: {packets: $n, bytes: 0}}]}}] end)
        | {nftables: .}' >"$EAU/json"
}
echo "== egress-status: the watchdog compares would_drop across consecutive checks (#4385) =="
eau_wd() { jq -c "$1" "$EAU/ctl/results/egress-status.json"; }
rm -f "$EAU/ctl/results/.egress-audit-prev"
SUDO_DENY=1 PATH="$EAU/root-bin:$PATH" eau_status egress_status >/dev/null
assert_eq "root: the watchdog baseline is saved although sudo refuses" "$(cat "$EAU/ctl/results/.egress-audit-prev" 2>&1)" "55 - 0 0"
rm -f "$EAU/ctl/results/.egress-audit-prev"
cp "$EAU/json" "$EAU/json.base"
eau_status egress_status >/dev/null
assert_eq "a first check has no baseline, so it is clean, never a leak" "$(eau_wd .host_audit.watchdog)" '"clean"'
assert_eq "and it records the counter as the baseline" "$(cat "$EAU/ctl/results/.egress-audit-prev")" "55 - 0 0"
out=$(eau_status egress_status)
assert_contains "an unchanged counter stays clean" "$out" "watchdog=clean (rise 0 since the last check)"
cp "$EAU/counter-rising.json" "$EAU/json"
out=$(eau_status egress_status)
assert_contains "a rising counter is non-Tor egress seen, with the rise" "$out" "watchdog=leaking (rise 25 since the last check)"
assert_eq "the status file carries the verdict, the rise, the count and the time first seen" \
    "$(eau_wd '[.host_audit.watchdog, .host_audit.watchdog_delta, .host_audit.would_drop, .host_audit.first_seen == .checked_at]')" \
    '["leaking",25,80,true]'
assert_contains "doctor shows the watchdog verdict" "$(eau_status check_host_egress_audit 2>&1)" "(watchdog leaking)"
printf '55 1000\n' >"$EAU/ctl/results/.egress-audit-prev"
eau_status egress_status >/dev/null
assert_eq "a leak that keeps rising keeps the time it was first seen" "$(eau_wd .host_audit.first_seen)" "1000"
out=$(eau_status egress_status)
assert_contains "a counter that stopped rising for a full interval clears" "$out" "watchdog=clean (rise 0"
assert_eq "and the first-seen time clears with it" "$(eau_wd .host_audit.first_seen)" "null"
cp "$EAU/json.base" "$EAU/json"
out=$(eau_status egress_status)
assert_contains "a counter that fell (the table was reloaded) is a new baseline, not a leak" "$out" "watchdog=clean"
assert_eq "and the lower count becomes the baseline" "$(cat "$EAU/ctl/results/.egress-audit-prev")" "55 - 0 0"
printf '08 0900\n' >"$EAU/ctl/results/.egress-audit-prev"
assert_contains "a zero-padded baseline is read as decimal, never as an octal error" \
    "$(eau_status egress_status)" "watchdog=leaking (rise 47 since the last check)"
assert_eq "and its zero-padded first-seen time stays valid JSON" "$(eau_wd .host_audit.first_seen)" "900"
eau_set 100 20 0
eau_status egress_status >/dev/null
eau_set 110 30 0
out=$(eau_status egress_status)
assert_contains "a rise only in allowlisted flows is allowlisted, never a leak" "$out" "watchdog=allowlisted (rise 0"
eau_set 120 30 10
assert_contains "a rise only in an operator's chosen clearnet path is operator-choice, never a leak" \
    "$(eau_status egress_status)" "watchdog=operator-choice (rise 0"
eau_set 140 34 10
assert_contains "a rise beyond the allowlisted and chosen flows is a leak, by the outside share only" \
    "$(eau_status egress_status)" "watchdog=leaking (rise 16 since the last check)"
assert_eq "the status file keeps the allowlisted, choice and outside counts" \
    "$(eau_wd '[.host_audit.allowlisted, .host_audit.choice, .host_audit.outside]')" '[34,10,96]'
eau_set 100 20 0 10
eau_status egress_status >/dev/null
eau_set 110 20 0 20
assert_contains "a rise only in the noise class stays quiet: an idle appliance sends link-local and multicast traffic itself" \
    "$(eau_status egress_status)" "watchdog=clean (rise 0 since the last check)"
eau_set 120 20 0 20
assert_contains "a rise beyond the noise class is still a leak, by the outside share only" \
    "$(eau_status egress_status)" "watchdog=leaking (rise 10 since the last check)"
EAU_NFT_TABLE_RC=1 eau_status egress_status >/dev/null
assert_eq "an absent audit table is not-observed, never clean" "$(eau_wd .host_audit.watchdog)" '"not-observed"'
SUDO_DENY=1 eau_status egress_status >/dev/null
assert_eq "an unreadable audit table is not-observed too" "$(eau_wd .host_audit.watchdog)" '"not-observed"'
eau_set 0 0 0
eau_status egress_status >/dev/null
eau_set 4 0 0
assert_contains "a rise from a genuine zero is a leak" "$(eau_status egress_status)" "watchdog=leaking (rise 4 since the last check)"
EAU_LEAK_BASE=$(cat "$EAU/ctl/results/.egress-audit-prev")
for eau_case in '{nftables: [{table: {}}, {chain: {}}]}' \
    '{nftables: [{rule: {comment: "allowlisted", expr: [{counter: {packets: 9, bytes: 0}}]}}]}' \
    '{nftables: [{rule: {comment: "would_drop", expr: [{counter: {packets: null, bytes: 0}}]}}]}'; do
    jq -n "$eau_case" >"$EAU/json"
    eau_status egress_status >/dev/null
    assert_eq "a table without a usable would_drop counter is not-observed, never clean: $eau_case" \
        "$(eau_wd '[.host_audit.verdict, .host_audit.watchdog]')" '["unreadable","not-observed"]'
    assert_eq "and it keeps the baseline and the time first seen: $eau_case" \
        "$(cat "$EAU/ctl/results/.egress-audit-prev")" "$EAU_LEAK_BASE"
done
eau_set 4 0 0
assert_contains "the leak clears only when a valid check shows no further rise" "$(eau_status egress_status)" "watchdog=clean (rise 0"
eau_set 0 0 0
assert_contains "a genuine zero is a valid count" "$(eau_status egress_status)" "watchdog=clean"
assert_eq "and it becomes the baseline" "$(cat "$EAU/ctl/results/.egress-audit-prev")" "0 - 0 0"
printf 'appliance\tdonation\tallow\tallow\thost\tnone\tnone\tchoice:donation tcp 4247\n' >>"$EAU/map-nolan.tsv"
assert_contains "the donation clearnet choice renders its own choice class on the port XvB shares" \
    "$(run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-nolan.tsv" "" "donation")" 'tcp dport { 4247 } counter comment "choice"'
assert_eq "donation and XvB both chosen render one choice rule, so no packet is counted in two classes" \
    "$(run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-nolan.tsv" "" "xvb donation" | grep -c '^    oifname .*comment "choice"')" "1"
assert_contains "the committed map labels the chosen donation path, so a donation the operator opted into never reads as a leak" \
    "$(run_sourced "$ROOT" render_host_egress_audit_nft appliance data/egress-map.tsv "" "donation")" 'tcp dport { 4247 } counter comment "choice"'
printf 'XVB_ENABLED=true\nXVB_TOR_ENABLED=false\nDONATION_ENABLED=true\nDONATION_TOR_ENABLED=false\n' >"$EAU/.env"
assert_eq "the audit names a class per chosen clearnet path, donation beside XvB" \
    "$(run_sourced "$EAU" host_egress_audit_choices)" " xvb donation"
printf 'DONATION_ENABLED=true\nDONATION_TOR_ENABLED=false\n' >"$EAU/.env"
assert_eq "donation chosen while XvB stays off renders donation alone" \
    "$(run_sourced "$EAU" host_egress_audit_choices)" " donation"
printf 'DONATION_ENABLED=true\nDONATION_TOR_ENABLED=true\n' >"$EAU/.env"
assert_eq "a donation that stays on Tor is no choice" "$(run_sourced "$EAU" host_egress_audit_choices)" ""
rm -f "$EAU/.env"
assert_not_contains "a malformed port cell renders nothing, never raw text into the nft ruleset" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\tx\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443;flush\n' >"$EAU/map-bad.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-bad.tsv" "" ""
)" "flush"
assert_not_contains "a choice cell with an empty key renders nothing, so a crafted row never relabels traffic as operator-chosen" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\tx\tallow\tallow\thost\tnone\tnone\tchoice: tcp 4247\n' >"$EAU/map-emptykey.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-emptykey.tsv" "" "donation"
)" "4247"
assert_eq "a port both allowlisted and chosen renders in one class only, so outside is never double-subtracted" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 443,9001\n' >"$EAU/map-both.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-both.tsv" "" "xvb" | grep -c '^    oifname .*dport { 443 }'
)" "1"
assert_contains "an allowlisted single port inside a choice range leaves the choice only the uncovered remainder, so one packet is counted once" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 443-445\n' >"$EAU/map-range-overlap.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-overlap.tsv" "" "xvb"
)" 'tcp dport { 444-445 } counter comment "choice"'
assert_eq "the overlapping single port and the choice remainder each render their full set, once per address family" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 443-445\n' >"$EAU/map-range-overlap.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-overlap.tsv" "" "xvb" | grep -cE 'tcp dport \{ 443 \} counter comment "allowlisted"|tcp dport \{ 444-445 \} counter comment "choice"'
)" "4"
assert_contains "a kept port strictly inside a later range leaves both sides of the range to the later class" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 444\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 443-445\n' >"$EAU/map-range-mid.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-mid.tsv" "" "xvb"
)" 'tcp dport { 443, 445 } counter comment "choice"'
assert_contains "a kept port at the top end of a wider later range leaves the range below it and above it" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 440-445\n' >"$EAU/map-range-wide.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-wide.tsv" "" "xvb"
)" 'tcp dport { 440-442, 444-445 } counter comment "choice"'
assert_contains "two kept ports inside one later range split it into the three uncovered gaps" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ta\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 50,10\nappliance\tb\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 1-100\n' >"$EAU/map-range-two.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-two.tsv" "" ""
)" 'tcp dport { 50, 10, 1-9, 11-49, 51-100 } counter comment "allowlisted"'
assert_eq "the earlier class wins a port fully inside a later range: a choice range first leaves no allowlisted rule for 443" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\txvb\tallow\tallow\thost\tnone\tnone\tchoice:xvb tcp 443-445\nappliance\ttls\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\n' >"$EAU/map-range-first.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-first.tsv" "" "xvb" | grep -c 'counter comment "allowlisted"'
)" "0"
assert_contains "an overlapping range inside one class splits into the uncovered remainder of that class" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\ta\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443\nappliance\tb\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 443-445\n' >"$EAU/map-range-same.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-same.tsv" "" ""
)" 'tcp dport { 443, 444-445 } counter comment "allowlisted"'
assert_not_contains "a reversed port range renders nothing, never raw text into the nft ruleset" "$(
    printf 'role\tdestination\ttoday\ttarget\troute\tenforcer\ttest\taudit\nappliance\tx\tallow\tallow\thost\tnone\tnone\tallowlisted tcp 445-443\n' >"$EAU/map-range-bad.tsv"
    run_sourced "$EAU" render_host_egress_audit_nft appliance "$EAU/map-range-bad.tsv" "" ""
)" "445-443"
out=$(EAU_NFT_CAPTURE=1 eau_run eval 'set -x; apply_host_egress_audit' 2>&1)
assert_contains "with no repo map the loader tries the baked map, the same fallback the boot unit uses" \
    "$out" "map=/usr/share/pithead/egress-map.tsv"
eau_set 160 34 10
eau_status egress_status >/dev/null
jq '.checked_at -= 400' "$EAU/ctl/results/egress-status.json" >"$EAU/ctl/results/egress-status.stale" &&
    mv "$EAU/ctl/results/egress-status.stale" "$EAU/ctl/results/egress-status.json"
assert_contains "a verdict file past the dashboard's freshness window reads not-observed to doctor too" \
    "$(eau_status check_host_egress_audit 2>&1)" "(watchdog not-observed)"
assert_not_contains "a stale leaking verdict never warns from doctor" \
    "$(eau_status check_host_egress_audit 2>&1)" "watchdog leaking"
EAU_CANARY="$EAU/canary-created"
jq --arg w "dr_ok touch $EAU_CANARY" '.checked_at = now | .host_audit.watchdog = $w' \
    "$EAU/ctl/results/egress-status.json" >"$EAU/ctl/results/egress-status.poison" &&
    mv "$EAU/ctl/results/egress-status.poison" "$EAU/ctl/results/egress-status.json"
assert_contains "a verdict word outside the five known ones reads not-observed to doctor" \
    "$(eau_status check_host_egress_audit 2>&1)" "(watchdog not-observed)"
assert_eq "and doctor never runs a word taken from the verdict file" \
    "$([ -e "$EAU_CANARY" ] && echo executed || echo never)" "never"
jq '.checked_at += 7200' "$EAU/ctl/results/egress-status.json" >"$EAU/ctl/results/egress-status.future" &&
    mv "$EAU/ctl/results/egress-status.future" "$EAU/ctl/results/egress-status.json"
assert_contains "a checked_at in the future is not fresh either" \
    "$(eau_status check_host_egress_audit 2>&1)" "(watchdog not-observed)"

echo "== boot verdict: the KVM leg's watchdog judgement, fixture-tested so the boot phase cannot pass on noise (#4385) =="
# shellcheck source=tests/os/host-egress-watchdog-boot-verdict.sh
. "$ROOT/tests/os/host-egress-watchdog-boot-verdict.sh"
EW_ALLOW_OK='host-audit: present (outside the allowlist 55 packets) watchdog=allowlisted (rise 0 since the last check)'
EW_PROBE_OK='host-audit: present (outside the allowlist 80 packets) watchdog=leaking (rise 3 since the last check)'
EW_QUIET_CLEAN='host-audit: present (outside the allowlist 55 packets) watchdog=clean (rise 0 since the last check)'
EW_QUIET_AL='host-audit: present (outside the allowlist 55 packets) watchdog=allowlisted (rise 0 since the last check)'
assert_eq "the watchdog token is read out of the check's line" "$(
    host_egress_watchdog_state 'absent
host-audit: present (outside the allowlist 55 packets) watchdog=leaking (rise 25 since the last check)'
)" "leaking"
assert_eq "the rise is read out of the same line" \
    "$(host_egress_watchdog_rise 'host-audit: present (outside the allowlist 55 packets) watchdog=leaking (rise 25 since the last check)')" "25"
assert_eq "a check that never saw the table has no rise to read" \
    "$(host_egress_watchdog_rise 'host-audit: absent watchdog=not-observed')" ""
assert_contains "allowlisted flow quiet across the idle window and probe leaking passes the boot leg" \
    "$(host_egress_watchdog_boot_verdict "$EW_ALLOW_OK" "$EW_QUIET_CLEAN" "$EW_QUIET_AL" "$EW_PROBE_OK")" "read leaking on a deliberate clearnet probe"
assert_contains "quiet only because the allowlisted flow was never counted is a boot failure" \
    "$(host_egress_watchdog_boot_verdict 'host-audit: present (outside the allowlist 55 packets) watchdog=clean (rise 0 since the last check)' "$EW_QUIET_CLEAN" "$EW_QUIET_AL" "$EW_PROBE_OK")" \
    "never counted"
assert_contains "the alert staying silent on the probe is a boot failure" \
    "$(host_egress_watchdog_boot_verdict "$EW_ALLOW_OK" "$EW_QUIET_CLEAN" "$EW_QUIET_AL" 'host-audit: present (outside the allowlist 55 packets) watchdog=clean (rise 0 since the last check)')" \
    "left watchdog=clean"
assert_contains "the allowlisted flow alerting is a boot failure" \
    "$(host_egress_watchdog_boot_verdict 'host-audit: present (outside the allowlist 56 packets) watchdog=leaking (rise 1 since the last check)' "$EW_QUIET_CLEAN" "$EW_QUIET_AL" "$EW_PROBE_OK")" \
    "allowlisted TLS flow alerted"
assert_contains "the idle appliance alerting inside the quiet window is a boot failure" \
    "$(host_egress_watchdog_boot_verdict "$EW_ALLOW_OK" "$EW_QUIET_CLEAN" 'host-audit: present (outside the allowlist 56 packets) watchdog=leaking (rise 1 since the last check)' "$EW_PROBE_OK")" \
    "idle appliance alerted during the quiet window"
assert_contains "a quiet window that carried no verdict is a boot failure" \
    "$(host_egress_watchdog_boot_verdict "$EW_ALLOW_OK" 'absent' 'host-audit: absent watchdog=not-observed' "$EW_PROBE_OK")" \
    "quiet window carried no verdict"
assert_contains "a leaking verdict with no counted rise is a boot failure" \
    "$(host_egress_watchdog_boot_verdict "$EW_ALLOW_OK" "$EW_QUIET_CLEAN" "$EW_QUIET_AL" 'host-audit: present watchdog=leaking (rise 0 since the last check)')" "no packet rise"
assert_contains "no verdict at all on a booted appliance is a boot failure" \
    "$(host_egress_watchdog_boot_verdict 'absent' "$EW_QUIET_CLEAN" "$EW_QUIET_AL" "$EW_PROBE_OK")" "printed no watchdog verdict"

echo "== no .env: the check runs where setup never ran — a booting appliance, a DIY tree before setup (#4385) =="
EW_NOENV="$EAU/noenv"
mkdir -p "$EW_NOENV"
ew_noenv=$(
    cd "$EW_NOENV" || exit
    export PATH="$EAU/bin:$PATH"
    export PITHEAD_EGRESS_AUDIT_PREV="$EAU/ctl/results/.egress-audit-prev"
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    tor_egress_enforced() { return 1; }
    egress_status 2>&1
)
assert_contains "the watchdog verdict prints without a .env — the boot phase drives the shipped verb" \
    "$ew_noenv" "watchdog=clean"
assert_eq "with no CONTROL_DIR the status file lands under PWD, writable on a booting appliance" \
    "$([ -f "$EW_NOENV/data/control/results/egress-status.json" ] && echo written)" "written"
assert_contains "and the same file the check just wrote reads back with the verdict" \
    "$(jq -r '.host_audit.watchdog' "$EW_NOENV/data/control/results/egress-status.json")" "clean"
vfixture "a unit that logged shell errors at boot" active "$EAU_OK_TABLE" 10 42 0 3 5 210 3
vfixture "an uncounted unit journal" active "$EAU_OK_TABLE" 10 42 0 3 5 210
