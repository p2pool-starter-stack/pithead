# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

: "${ROOT:?}" "${SANDBOX:?}" "${STACK:?}"

echo "== unit: docker_boot_enabled (#137) =="
# A systemctl stub on PATH; FAKE_BOOT picks which unit reports "enabled". Docker counts as
# boot-enabled if EITHER docker.service or docker.socket is enabled.
BOOT="$SANDBOX/boot"
mkdir -p "$BOOT/bin"
cat >"$BOOT/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "is-enabled docker.service") [ "${FAKE_BOOT:-}" = "service" ] && exit 0 || exit 1 ;;
  "is-enabled docker.socket")  [ "${FAKE_BOOT:-}" = "socket"  ] && exit 0 || exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$BOOT/bin/systemctl"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=service run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "docker.service enabled -> 0" "$?" "0"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=socket run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "docker.socket enabled -> 0" "$?" "0"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=none run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "neither enabled -> 1" "$?" "1"

echo "== unit: config_bool honours an explicit false (jq // false-coercion guard, #294) =="
# Regression for #294: `.x // true` returns true even when x is explicitly false (jq treats false as
# empty), which silently broke the #270 firewall opt-out (config false → .env stayed true) and
# xvb.tor=false. config_bool null-checks instead. CONFIG_FILE is the relative "config.json", so a
# fixture in the cwd is what the sourced helper reads.
CB="$SANDBOX/cb"
mkdir -p "$CB"
printf '{"network":{"tor_egress_firewall":false},"xvb":{"tor":false}}' >"$CB/config.json"
assert_eq "explicit false honoured (firewall)" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "false"
assert_eq "explicit false honoured (xvb.tor)" "$(run_sourced "$CB" config_bool '.xvb.tor' true)" "false"
printf '{"network":{"tor_egress_firewall":true}}' >"$CB/config.json"
assert_eq "explicit true honoured" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "true"
printf '{}' >"$CB/config.json"
assert_eq "absent -> default true" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "true"
assert_eq "ungoverned absent -> supplied default false" "$(run_sourced "$CB" config_bool '.dashboard.control.enabled' false)" "false"

echo "== unit: migrate_legacy_workers drops v1.x xmrig_proxy defaults beside a customised xvb (#2690) =="
MX="$SANDBOX/mx"
mkdir -p "$MX"
printf '{"xvb":{"enabled":false,"url":"eu.xmrvsbeast.com:4247","donor_id":"mine"},"xmrig_proxy":{"enabled":true,"url":"na.xmrvsbeast.com:4247","donor_id":"auto"}}' >"$MX/config.json"
run_sourced "$MX" migrate_legacy_workers >/dev/null 2>&1
assert_rc "an editor-saved v1.x xmrig_proxy at its defaults is no conflict" "$?" "0"
assert_eq "the default block is dropped, the customised xvb kept" "$(jq -c '[has("xmrig_proxy"), .xvb]' "$MX/config.json")" '[false,{"enabled":false,"url":"eu.xmrvsbeast.com:4247","donor_id":"mine"}]'
printf '{"xvb":{"url":"eu.xmrvsbeast.com:4247"},"xmrig_proxy":{"url":"us.xmrvsbeast.com:4247"}}' >"$MX/config.json"
mx_out="$(run_sourced "$MX" migrate_legacy_workers 2>&1)"
assert_rc "a non-default xmrig_proxy.url that differs from xvb.url is refused" "$?" "1"
assert_contains "the refusal names the xvb pair" "$mx_out" "(xvb.url and xmrig_proxy.url)"

echo "== unit: migrate_telegram_alert_level maps 2.0.0 telegram.enabled and telegram.events to telegram.level (#3578) =="
TL="$SANDBOX/tl"
mkdir -p "$TL"
tl_run() {
    printf '%s' "$1" >"$TL/config.json"
    TL_OUT="$(run_sourced "$TL" migrate_telegram_alert_level 2>&1)"
}
tl_level() { jq -c '[.telegram.level, (.telegram | has("enabled")), (.telegram | has("events"))]' "$TL/config.json"; }
tl_off() {
    jq -nc --argjson drop "$1" '$drop | map({(.): false}) | add'
}
tl_all_only='["worker_joined","worker_left","stack_online","daily_summary","block_found","new_release"]'
tl_important_only='["worker_offline","worker_recovered","sync_finished","db_reset","xvb_no_share","xvb_registration","hashrate_low","high_reject_rate","hugepages","low_ram","payout_found","payout_confirmed","raffle_win"]'
tl_critical='["node_down","node_recovered","container_unhealthy","db_unhealthy","disk_space","hashrate_loss"]'
tl_cfg() { jq -nc --argjson ev "$1" '{telegram:{enabled:true,bot_token:"t",chat_id:"1",events:$ev}}'; }
tl_run '{"telegram":{"enabled":true,"bot_token":"t","chat_id":"1"}}'
assert_eq "every toggle on maps to all" "$(tl_level)" '["all",false,false]'
assert_eq "a config that already delivered everything warns of nothing" "$TL_OUT" ""
tl_run "$(tl_cfg "$(tl_off "$tl_all_only")")"
assert_eq "everything but the all-only alerts maps to important" "$(tl_level)" '["important",false,false]'
assert_eq "an exact level match warns of nothing" "$TL_OUT" ""
tl_run "$(tl_cfg "$(tl_off '["node_down"]')")"
assert_eq "one switch off still maps to all" "$(tl_level)" '["all",false,false]'
assert_contains "the alert that starts is named" "$TL_OUT" "Alerts that start: node_down"
tl_run "$(tl_cfg "$(tl_off "$(jq -nc --argjson a "$tl_all_only" --argjson b "$tl_important_only" '$a + $b')")")"
assert_eq "only the six critical alerts on maps to critical" "$(tl_level)" '["critical",false,false]'
tl_run "$(tl_cfg "$(tl_off "$(jq -nc --argjson a "$tl_all_only" --argjson b "$tl_important_only" --argjson c "$tl_critical" '$a + $b + $c')")")"
assert_eq "an empty set maps to off" "$(tl_level)" '["off",false,false]'
assert_eq "an empty set warns of nothing" "$TL_OUT" ""
tl_run "$(tl_cfg "$(tl_off "$(jq -nc --argjson a '["worker_left","stack_online","daily_summary","block_found","new_release"]' --argjson b "$tl_important_only" '$a + $b')")")"
assert_eq "critical plus one extra alert maps to critical" "$(tl_level)" '["critical",false,false]'
assert_contains "the extra alert that stops is named" "$TL_OUT" "Alerts that stop: worker_joined"
tl_run "$(tl_cfg "$(tl_off '["worker_left","stack_online","daily_summary"]')")"
assert_eq "a tie between two levels goes to the more verbose" "$(tl_level)" '["all",false,false]'
tl_run '{"telegram":{"bot_token":"t","chat_id":"1","events":{"node_down":false}}}'
assert_eq "credentials without enabled map to off" "$(tl_level)" '["off",false,false]'
assert_contains "the always-on alarms that start are named" "$TL_OUT" "wallet_changed, clearnet_exposed, payout_wallet_down"
tl_run '{"telegram":{"enabled":false,"bot_token":"t","chat_id":"1"}}'
assert_eq "credentials with enabled false map to off" "$(tl_level)" '["off",false,false]'
tl_run '{"telegram":{"enabled":true,"bot_token":"t","chat_id":"1","events":{"wallet_changed":false}}}'
assert_contains "a switched-off tamper alarm warns that the alarms are now always on" "$TL_OUT" "tamper alarms are now always on"
tl_run '{"telegram":{"enabled":true,"bot_token":"   ","chat_id":"1","events":{"node_down":false}}}'
assert_eq "a blank token counts as no credentials" "$(tl_level)|$TL_OUT" '["off",false,false]|'
tl_run '{"telegram":{"enabled":"true","bot_token":"t","chat_id":"1"}}'
assert_eq "a string true still counts as enabled" "$(tl_level)" '["all",false,false]'
tl_run '{"telegram":{"bot_token":"t","chat_id":"1","events":{"clearnet_exposed":false}}}'
assert_contains "a switched-off tamper alarm warns even when Telegram was disabled" "$TL_OUT" "tamper alarms are now always on"
tl_run '{"telegram":{"enabled":false,"bot_token":"t","chat_id":"1","commands":{"enabled":true}}}'
assert_eq "commands stay off when Telegram was disabled" "$(jq -c '.telegram.commands.enabled' "$TL/config.json")" "false"
assert_contains "the warning says the command bot was switched off" "$TL_OUT" "telegram.commands.enabled was set to false"
tl_run '{"telegram":{"enabled":true,"bot_token":"","chat_id":""}}'
assert_eq "no credentials map to off without a warning" "$(tl_level)|$TL_OUT" '["off",false,false]|'
tl_run '{"telegram":{"enabled":true,"bot_token":"t","chat_id":"1","events":{"worker_joined":false}}}'
tl_before="$(cat "$TL/config.json")"
TL_OUT="$(run_sourced "$TL" migrate_telegram_alert_level 2>&1)"
assert_eq "a second run changes nothing and says nothing" "$(cat "$TL/config.json")|$TL_OUT" "$tl_before|"
printf '%s' '{"telegram":{"enabled":true,"bot_token":"t","chat_id":"1"}}' >"$TL/config.json"
tl_before="$(cat "$TL/config.json")"
tl_out="$(run_sourced "$TL" eval 'PITHEAD_DRY_RUN=1; migrate_telegram_alert_level' 2>&1)"
assert_eq "a dry run writes nothing" "$(cat "$TL/config.json")|$tl_out" "$tl_before|"

echo "== unit: the Telegram level table agrees across the dashboard, the CLI and docs/telegram.md (#3578) =="
tl_table="$(PYTHONPATH="$ROOT/dashboard" python3 -c '
from mining_dashboard.service.notify.alert_levels import ALL_EVENTS, ALWAYS_ON_EVENTS, CRITICAL_EVENTS, IMPORTANT_EVENTS
for event in sorted(ALL_EVENTS | ALWAYS_ON_EVENTS):
    level = "always" if event in ALWAYS_ON_EVENTS else "critical" if event in CRITICAL_EVENTS else "important" if event in IMPORTANT_EVENTS else "all"
    print(event, level)
')"
tl_docs="$(awk -F'|' '$2 ~ /^ `[a-z_]+` $/ && $3 ~ /^ (always|critical|important|all) $/ { gsub(/[ `]/, "", $2); gsub(/ /, "", $3); print $2, $3 }' "$ROOT/docs/telegram.md" | sort)"
assert_eq "the dashboard level table has 28 alerts" "$(wc -l <<<"$tl_table" | tr -d ' ')" "28"
assert_eq "docs/telegram.md lists every alert with the dashboard's level" "$tl_docs" "$(sort <<<"$tl_table")"
tl_cli=""
for tl_level in critical important all; do
    for tl_event in $(run_sourced "$SANDBOX" telegram_level_events "$tl_level"); do
        tl_cli="$tl_cli$tl_event $tl_level"$'\n'
    done
done
tl_cli_first="$(awk 'NF && !seen[$1]++' <<<"$tl_cli" | sort)"
assert_eq "the CLI level table matches the dashboard's optional alerts" "$tl_cli_first" "$(grep -v ' always$' <<<"$tl_table" | sort)"

echo "== unit: telegram level descriptions (#3578) =="
assert_contains "raising the level names the alerts that start" "$(run_sourced "$SANDBOX" describe_change TELEGRAM_LEVEL off critical)" "Starts: node_down"
assert_contains "lowering the level names the alerts that stop" "$(run_sourced "$SANDBOX" describe_change TELEGRAM_LEVEL all critical)" "Stops: worker_offline"
assert_contains "a level change names the always-on alarms" "$(run_sourced "$SANDBOX" describe_change TELEGRAM_LEVEL all off)" "stay on at every level"
assert_not_contains "a level change is not a tamper-alarm switch-off" "$(run_sourced "$SANDBOX" describe_change TELEGRAM_LEVEL critical off)" "DEST"

echo "== unit: migrate_xvb_na_endpoint moves a saved NA host to EU and keeps the port (#4308) =="
XN="$SANDBOX/xn"
mkdir -p "$XN"
printf '{"xvb":{"enabled":false,"url":"na.xmrvsbeast.com:5555","donor_id":"mine"},"p2pool":{"pool":"nano"}}' >"$XN/config.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_rc "an NA xvb.url migrates" "$?" "0"
assert_eq "the host moves to EU, the port and every other key are kept" "$(jq -c . "$XN/config.json")" '{"xvb":{"enabled":false,"url":"eu.xmrvsbeast.com:5555","donor_id":"mine"},"p2pool":{"pool":"nano"}}'
assert_eq "the pre-migration file is kept" "$(jq -r '.xvb.url' "$XN/config.json.bak-xvb-na")" "na.xmrvsbeast.com:5555"
cp "$XN/config.json" "$XN/before.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a second run changes nothing" "$(cmp -s "$XN/before.json" "$XN/config.json" && echo same)" "same"
printf '{"xvb":{"url":"na.xmrvsbeast.com:5555"}}' >"$XN/config.json"
xn_out="$(run_sourced "$XN" eval 'PITHEAD_DRY_RUN=1; migrate_xvb_na_endpoint' 2>&1)"
assert_contains "a dry run says the url would move" "$xn_out" "would move"
assert_eq "a dry run leaves the file alone" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com:5555"
printf '{"xvb":{"url":"us.xmrvsbeast.com:4247"}}' >"$XN/config.json"
rm -f "$XN/config.json.bak-xvb-na"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a custom non-NA url is untouched" "$(jq -r '.xvb.url' "$XN/config.json")" "us.xmrvsbeast.com:4247"
assert_eq "an untouched config leaves no backup" "$(test -e "$XN/config.json.bak-xvb-na" && echo yes || echo no)" "no"
printf '{"xvb":{"url":"na.xmrvsbeast.com.example.net:4247"}}' >"$XN/config.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a host that only starts with the NA name is untouched" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com.example.net:4247"
printf '{"xmrig_proxy":{"enabled":true,"url":"na.xmrvsbeast.com:4247","donor_id":"auto"}}' >"$XN/config.json"
run_sourced "$XN" migrate_legacy_workers >/dev/null 2>&1
assert_eq "the 1.x alias is still moved to xvb.* with the NA value" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com:4247"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "and the moved value then lands on EU" "$(jq -r '.xvb.url' "$XN/config.json")" "eu.xmrvsbeast.com:4247"

echo "== unit: migrate_removed_config_keys drops a Tor-only key and refuses a clearnet one (#4708) =="
RK="$SANDBOX/rk"
mkdir -p "$RK"
printf '{"notifications":{"webhooks":["https://h.example/x"],"tor":true},"p2pool":{"pool":"nano"}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_DRY_RUN=1; migrate_removed_config_keys' 2>&1)"
assert_rc "a dry run accepts the Tor-only value" "$?" "0"
assert_eq "a dry run leaves the key" "$(jq -r '.notifications | has("tor")' "$RK/config.json")" "true"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_rc "notifications.tor=true migrates" "$?" "0"
assert_eq "the key is dropped, everything else kept" "$(jq -c . "$RK/config.json")" '{"notifications":{"webhooks":["https://h.example/x"]},"p2pool":{"pool":"nano"}}'
assert_eq "one log line names the key" "$(printf '%s\n' "$rk_out" | grep -c 'notifications.tor was removed')" "1"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_not_contains "a second run is silent" "$rk_out" "notifications.tor"
printf '{"notifications":{"tor":false}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; migrate_removed_config_keys' 2>&1)"
assert_rc "apply refuses notifications.tor=false" "$?" "1"
assert_contains "the refusal names the key" "$rk_out" "notifications.tor was removed"
assert_contains "the refusal says why" "$rk_out" "always ride Tor"
assert_contains "the refusal says what to do" "$rk_out" "IP address instead of a hostname"
assert_contains "the refusal says to delete the key" "$rk_out" "delete the key, and give a LAN"
assert_eq "a refusal leaves the file alone" "$(jq -r '.notifications.tor' "$RK/config.json")" "false"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; PITHEAD_DRY_RUN=1; migrate_removed_config_keys' 2>&1)"
assert_rc "an apply dry run refuses it too" "$?" "1"
printf '{"notifications":{"tor":null}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; migrate_removed_config_keys' 2>&1)"
assert_rc "apply refuses a non-boolean notifications.tor" "$?" "1"
assert_contains "the non-boolean refusal names the key" "$rk_out" "something other than true"
printf '{"notifications":{"tor":false},"p2pool":{"pool":"nano"}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_rc "outside apply, notifications.tor=false is dropped instead of refused" "$?" "0"
assert_eq "outside apply the key is dropped, everything else kept" "$(jq -c . "$RK/config.json")" '{"notifications":{},"p2pool":{"pool":"nano"}}'
assert_eq "outside apply one warning names the key and what to do" "$(printf '%s\n' "$rk_out" | grep -c 'WARNING.*notifications.tor was removed.*IP address instead of a hostname')" "1"
printf '{"notifications":{"tor":true}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'mv() { return 1; }; migrate_removed_config_keys' 2>&1)"
assert_rc "a config that cannot be rewritten does not fail the run" "$?" "0"
assert_contains "a failed rewrite warns to delete the key by hand" "$rk_out" "Could not drop the removed notifications.tor key"
assert_eq "a failed rewrite leaves the file and no temp copy" "$(jq -c . "$RK/config.json") $(find "$RK" -name 'config.json.*' | wc -l)" '{"notifications":{"tor":true}} 0'
printf '{"notifications":{"tor":false}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'mv() { return 1; }; migrate_removed_config_keys' 2>&1)"
assert_rc "outside apply a clearnet value that cannot be rewritten does not fail the run" "$?" "0"
assert_eq "it warns to delete it by hand and leaves the file" "$(printf '%s\n' "$rk_out" | grep -c 'Could not drop the removed notifications.tor key') $(jq -c . "$RK/config.json")" '1 {"notifications":{"tor":false}}'
printf '{"notifications":{"webhooks":[]}}' >"$RK/config.json"
run_sourced "$RK" migrate_removed_config_keys >/dev/null 2>&1
assert_rc "a config without the key is untouched" "$?" "0"

echo "== unit: boot render drops notifications.tor=false where apply refuses it (#4708) =="
RKS="$SANDBOX/rk-render"
mkdir -p "$RKS/bin"
cp "$STACK" "$RKS/pithead" && chmod +x "$RKS/pithead"
cp -R "$(dirname "$STACK")/build" "$RKS/build"
make_stubs "$RKS/bin"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false} }\n' "$VALID_PRIMARY" >"$RKS/config.json"
(cd "$RKS" && printf '\nn\n' | DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead setup --skip-deps --skip-optimize >/dev/null 2>&1)
jq '.notifications = {"webhooks":["http://192.168.1.5/hook"],"tor":false}' "$RKS/config.json" >"$RKS/c.json" && mv "$RKS/c.json" "$RKS/config.json"
rks_out=$(cd "$RKS" && DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)
assert_rc "apply --dry-run refuses notifications.tor=false" "$?" "1"
assert_contains "the apply refusal names the key" "$rks_out" "notifications.tor was removed"
rks_out=$(cd "$RKS" && DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead render 2>&1)
assert_rc "render (every appliance boot) accepts notifications.tor=false" "$?" "0"
assert_contains "render warns that it dropped the key" "$rks_out" "notifications.tor was removed"
assert_eq "render drops the key and keeps the webhook" "$(jq -c .notifications "$RKS/config.json")" '{"webhooks":["http://192.168.1.5/hook"]}'
unset RK RKS rk_out rks_out

# The XvB tier thresholds are hard-coded in config.py (TIER_DEFAULTS) and stated explicitly in
# docs/architecture.md. Drift guard: each config value must match the doc's human form, so the
# user-facing table can't silently fall out of sync if TIER_DEFAULTS ever changes.
tier_cfg="$ROOT/dashboard/mining_dashboard/config/config.py"
tier_doc="$ROOT/docs/architecture.md"
for tier in "donor:1_000:1 kH/s" "vip:10_000:10 kH/s" "whale:100_000:100 kH/s" "mega:1_000_000:1 MH/s"; do
    t_name="${tier%%:*}"
    t_rest="${tier#*:}"
    t_val="${t_rest%%:*}"
    t_human="${t_rest#*:}"
    if grep -qE ": ${t_val}[ ,]" "$tier_cfg" && grep -qF "$t_human" "$tier_doc"; then
        ok "XvB $t_name tier: config.py $t_val matches docs '$t_human'"
    else
        bad "XvB $t_name tier docs match TIER_DEFAULTS" "config $t_val / doc '$t_human' out of sync"
    fi
done

echo "== unit: env helpers =="
printf 'A=1\nB=two\nPROXY_AUTH_TOKEN=keep=me\n' >"$SANDBOX/old.env"
printf 'A=1\nB=three\nC=4\nPROXY_AUTH_TOKEN=keep=me\n' >"$SANDBOX/new.env"
assert_eq "env_get_file reads value" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/old.env" B)" "two"
assert_eq "env_get_file value with =" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/old.env" PROXY_AUTH_TOKEN)" "keep=me"
literal=$' single\'quote "double" \\path\\ $HOME\t# text\nnext '
rendered="$(run_sourced "$SANDBOX" dotenv_render_value "$literal")"
printf 'LITERAL=%s\nORDINARY=plain-value\n' "$rendered" >"$SANDBOX/literal.env"
assert_eq "dotenv literal round-trip" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/literal.env" LITERAL)" "$literal"
assert_eq "dotenv ordinary value stays unquoted" \
    "$(run_sourced "$SANDBOX" dotenv_render_value '--mini --flag')" "--mini --flag"
changed="$(run_sourced "$SANDBOX" env_changed_keys "$SANDBOX/old.env" "$SANDBOX/new.env" | sort | tr '\n' ' ')"
assert_eq "env_changed_keys finds B and C" "$changed" "B C "

echo "== unit: export_build_provenance (Issue #58) =="
# Exports the stack version (from the top-level VERSION file, whitespace-trimmed) plus git
# branch/commit for the dashboard build args — deliberately NOT written into .env, since the
# volatile commit would otherwise churn `apply`. The sandbox isn't a git repo, so branch/commit
# come back empty here; the release/dev split is unit-tested in dashboard/tests/test_version.py.
PROV="$SANDBOX/prov"
mkdir -p "$PROV"
printf '  9.9.9 \n' >"$PROV/VERSION"
# shellcheck disable=SC1090  # STACK path is dynamic by design
ver="$(cd "$PROV" && source "$STACK" && set +e && export_build_provenance && printf '%s' "$PITHEAD_VERSION")"
assert_eq "export_build_provenance reads VERSION (trimmed)" "$ver" "9.9.9"
NOVER="$SANDBOX/nover"
mkdir -p "$NOVER"
# shellcheck disable=SC1090  # STACK path is dynamic by design
ver="$(cd "$NOVER" && source "$STACK" && set +e && export_build_provenance && printf '%s' "$PITHEAD_VERSION")"
assert_eq "export_build_provenance empty when no VERSION" "$ver" ""

echo "== unit: support-bundle archive is never exposed while it is written (#3757) =="

bundle_case() {
    local mode="$1" preexisting="${2:-}" work
    mk_tmpdir work
    chmod 755 "$work"
    if [ -n "$preexisting" ]; then
        printf old >"$work/$preexisting"
        chmod 644 "$work/$preexisting"
    fi
    (
        cd "$work" || exit
        mkdir -p "$work/bin"
        printf '#!/bin/sh\nexit 1\n' >"$work/bin/docker"
        chmod +x "$work/bin/docker"
        PATH="$work/bin:$PATH"
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        umask 022
        log() { :; }
        bundle_support_collect() {
            printf 'DIR:%s\n' "$(ls -ld "$1" | cut -c1-10)" >&2
            printf 'TMP:%s\n' "$1" >&2
            printf 'WINDOW:%s %s\n' "$2" "$3" >&2
            printf 'zip' >"$1/support-bundle-FIXED.zip"
            chmod 600 "$1/support-bundle-FIXED.zip"
            printf 'VISIBLE:%s\n' "$(find "$work" -maxdepth 1 -name 'support-bundle-*.zip' | wc -l | tr -d ' ')" >&2
            case "$mode" in
            fail) return 1 ;;
            term) kill -TERM "$verb_pid" ;;
            esac
            printf '%s\n' "$1/support-bundle-FIXED.zip"
        }
        verb_pid=$BASHPID
        stack_support_bundle --since 2026-11-15T10:00:00Z --until 2026-11-15T11:00:00Z
        echo "RC:$?"
    ) 2>&1
    echo "FILES:$(find "$work" -maxdepth 1 -name 'support-bundle-*.zip' | wc -l | tr -d ' ')"
    if [ -n "$preexisting" ]; then
        echo "FINAL:$(ls -l "$work/$preexisting" | cut -c1-10)"
    fi
    rm -rf "$work"
}

bundle_tmp_gone() { [ ! -e "$(printf '%s\n' "$1" | sed -n 's/^TMP://p')" ]; }

ok_out="$(bundle_case ok)"
assert_contains "the archive is built in a private directory" "$ok_out" "DIR:drwx------"
assert_contains "no archive is visible in the output directory while it is built" "$ok_out" "VISIBLE:0"
assert_contains "the CLI window reaches the collector" "$ok_out" "WINDOW:2026-11-15T10:00:00Z 2026-11-15T11:00:00Z"
assert_contains "the verb succeeds" "$ok_out" "RC:0"
assert_contains "the finished archive is published" "$ok_out" "FILES:1"
bundle_tmp_gone "$ok_out" && ok "the scratch directory is removed after success" || bad "the scratch directory is removed after success" "$ok_out"

pre_out="$(bundle_case ok support-bundle-FIXED.zip)"
assert_contains "a permissive archive already at the output path is replaced owner-only" "$pre_out" "FINAL:-rw-------"

fail_out="$(bundle_case fail)"
assert_contains "a failed collection fails the verb" "$fail_out" "RC:1"
assert_contains "a failed collection leaves no archive" "$fail_out" "FILES:0"
bundle_tmp_gone "$fail_out" && ok "a failed collection removes the scratch directory" || bad "a failed collection removes the scratch directory" "$fail_out"

term_out="$(bundle_case term)"
assert_contains "an interrupted run leaves no archive" "$term_out" "FILES:0"
assert_not_contains "an interrupted run never reaches the end of the verb" "$term_out" "RC:"
bundle_tmp_gone "$term_out" && ok "an interrupted run removes the scratch directory" || bad "an interrupted run removes the scratch directory" "$term_out"

echo "== build provenance: git is only called for verbs that need it (#4456) =="

PG="$SANDBOX/provenance-git"
mkdir -p "$PG/bin" "$PG/dev/dashboard" "$PG/rel"
cp "$STACK" "$PG/dev/pithead"
cp "$STACK" "$PG/rel/pithead"
printf '9.9.9\n' >"$PG/dev/VERSION"
printf '9.9.9\n' >"$PG/rel/VERSION"
: >"$PG/dev/dashboard/Dockerfile"
cat >"$PG/bin/git" <<'GITEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$PG_GIT_LOG"
case "$*" in
"rev-parse --short HEAD") echo abc1234 ;;
"rev-parse --abbrev-ref HEAD") echo topic ;;
"diff --quiet HEAD") [ -z "${PG_DIRTY:-}" ] || exit 1 ;;
esac
exit 0
GITEOF
chmod +x "$PG/bin/git"

pg_calls() {
    local dir="$1"
    shift
    : >"$PG/git.log"
    (cd "$dir" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead "$@" >/dev/null 2>&1 || true)
    wc -l <"$PG/git.log" | tr -d ' '
}

assert_eq "provenance: egress-status makes no git call" "$(pg_calls "$PG/dev" egress-status)" "0"
assert_eq "provenance: lan-guard-check makes no git call" "$(pg_calls "$PG/dev" lan-guard-check)" "0"
assert_eq "provenance: version on a release bundle makes no git call" "$(pg_calls "$PG/rel" version)" "0"
assert_eq "provenance: version on a source checkout still calls git" "$(pg_calls "$PG/dev" version)" "4"
assert_eq "provenance: -V and --version on a release bundle make no git call" \
    "$(pg_calls "$PG/rel" -V)$(pg_calls "$PG/rel" --version)" "00"
assert_eq "provenance: version output is unchanged" \
    "$(cd "$PG/dev" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead dev (topic @ abc1234, VERSION 9.9.9)"
assert_contains "provenance: release version output is unchanged" \
    "$(cd "$PG/rel" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead v9.9.9 (release images v9.9.9)"
assert_eq "provenance: a dirty source checkout is still marked" \
    "$(cd "$PG/dev" && PG_DIRTY=1 PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead dev (topic @ abc1234-dirty, VERSION 9.9.9)"
assert_eq "provenance: doctor computes it once, not twice" "$(pg_calls "$PG/dev" doctor)" "4"
pg_exports() {
    # shellcheck disable=SC1090
    (cd "$PG/dev" && export PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" && source "$STACK" && set +e && export_build_provenance "$1" && printf '%s@%s' "$PITHEAD_GIT_BRANCH" "$PITHEAD_GIT_COMMIT")
}
assert_eq "provenance: up exports the branch and the commit" "$(pg_exports up)" "topic@abc1234"
assert_eq "provenance: a timer verb exports them empty" "$(pg_exports egress-status)" "@"
pg_missing=""
for verb in up apply upgrade restart setup render; do
    [ "$(pg_calls "$PG/dev" "$verb" --bogus)" -gt 0 ] || pg_missing="$pg_missing $verb"
done
assert_eq "provenance: up apply upgrade restart setup render still compute git provenance" "$pg_missing" ""
