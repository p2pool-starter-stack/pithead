# shellcheck shell=bash
: "${STACK_SUITE:?source through tests/stack/run.sh}"
echo "== unit: 2.0.0 configuration migration (#3576) =="
MG_FX="$ROOT/tests/stack/fixtures/config-2.0.0"
MG_DATA="$ROOT/dashboard/tests/fixtures/config-2.0.0"
MG="$SANDBOX/config-migration"
mkdir -p "$MG"

mg_normalize() {
    local line
    while IFS= read -r line; do
        [ "$line" != DASHBOARD_PROXY_SECRET= ] || continue
        case "$line" in
        PITHEAD_PROFILE=* | COMPOSE_PROJECT_NAME=* | TELEGRAM_ENABLED=* | TELEGRAM_EVENT_*=* | TELEGRAM_LEVEL=* | NOTIFY_TOR=* | MONERO_VIEW_KEY_FILE=*) continue ;;
        P2POOL_FLAGS=*)
            line=${line% --no-clearnet-p2p}
            line=${line% --no-upnp}
            ;;
        XVB_POOL_URL=na.xmrvsbeast.com:*) line=XVB_POOL_URL=eu.${line#XVB_POOL_URL=na.} ;;
        MONERO_OUT_PEERS=48) line=MONERO_OUT_PEERS=24 ;;
        esac
        printf '%s\n' "$line"
    done
}

mg_render() {
    local dir="$1" input="$2" flag="$3" rendered="$1/.env"
    (cd "$dir" && bash "$MG_FX/render.sh" "$STACK" "$input" "$flag") >"$dir/render.log" 2>&1 || return 1
    {
        while IFS= read -r line; do printf '%s\n' "${line//$dir/@ROOT@}"; done <"$rendered"
        printf 'LOCAL_MINER=%s\nDASHBOARD_HOST=%s\n' "$(cat "$dir/local-miner.txt")" "$(cat "$dir/dashboard-host.txt")"
    }
}

mg_checked=0
for mg_input in "$MG_DATA"/inputs/*.json; do
    mg_name=$(basename "$mg_input" .json)
    for mg_platform in diy appliance; do
        mg_flag=0
        [ "$mg_platform" != appliance ] || mg_flag=1
        mg_dir="$MG/$mg_name-$mg_platform"
        mkdir -p "$mg_dir/render"
        cp "$mg_input" "$mg_dir/config.json"
        cp "$ROOT/VERSION" "$mg_dir/VERSION"
        PITHEAD_APPLIANCE="$mg_flag" run_sourced "$mg_dir" eval 'migrate_config_to_2_1; migrate_telegram_alert_level; migrate_removed_config_keys' >/dev/null 2>&1
        assert_rc "$mg_name $mg_platform migrates" "$?" 0
        assert_eq "$mg_name $mg_platform migrated settings" \
            "$(jq -S 'del(.config_version)' "$mg_dir/config.json")" "$(cat "$MG_DATA/migrated/$mg_name.$mg_platform.json")"
        cmp -s "$mg_input" "$mg_dir/config.json.bak-2.0" && ok "$mg_name $mg_platform keeps the 2.0.0 bytes" || bad "$mg_name $mg_platform keeps the 2.0.0 bytes" "backup differs"
        assert_eq "$mg_name $mg_platform migrated mode" "$(file_mode "$mg_dir/config.json")" 600
        assert_eq "$mg_name $mg_platform backup mode" "$(file_mode "$mg_dir/config.json.bak-2.0")" 600
        cp "$mg_dir/config.json" "$mg_dir/once"
        PITHEAD_APPLIANCE="$mg_flag" run_sourced "$mg_dir" eval 'migrate_config_to_2_1; migrate_telegram_alert_level; migrate_removed_config_keys' >/dev/null 2>&1
        cmp -s "$mg_dir/config.json" "$mg_dir/once" && ok "$mg_name $mg_platform second run changes nothing" || bad "$mg_name $mg_platform second run changes nothing" changed
        if mg_got=$(PITHEAD_APPLIANCE="$mg_flag" mg_render "$mg_dir/render" "$mg_input" "$mg_flag"); then
            assert_eq "$mg_name $mg_platform renders the v2.0.0 environment" "$(mg_normalize <<<"$mg_got")" \
                "$(mg_normalize <"$MG_FX/golden/$mg_name.$mg_platform.env")"
            case "$mg_got" in *$'\nTELEGRAM_LEVEL='"$(jq -r '.telegram.level // "off"' "$mg_dir/config.json")"$'\n'*) ok "$mg_name $mg_platform renders the migrated Telegram level" ;; *) bad "$mg_name $mg_platform renders the migrated Telegram level" "differs" ;; esac
            if [ "$(jq -r .profile "$mg_dir/config.json")" = privacy ]; then
                assert_contains "$mg_name $mg_platform privacy keeps inbound peering on Tor" "$mg_got" "--no-clearnet-p2p"
            else
                case "$mg_got" in *--no-clearnet-p2p*) bad "$mg_name $mg_platform keeps clearnet inbound peering" present ;; *) ok "$mg_name $mg_platform keeps clearnet inbound peering" ;; esac
            fi
        else
            bad "$mg_name $mg_platform renders" "$(tail -3 "$mg_dir/render/render.log")"
        fi
        mg_checked=$((mg_checked + 1))
    done
done
[ "$mg_checked" -ge 30 ] && ok "migration covered $mg_checked fixture and platform pairs" || bad "migration covered every fixture" "$mg_checked"

MG_NOTICE="$MG/editor-notice"
mkdir -p "$MG_NOTICE"
cp "$MG_DATA/inputs/diy-login.json" "$MG_NOTICE/config.json"
cp "$ROOT/VERSION" "$MG_NOTICE/VERSION"
mg_notice="$(PITHEAD_APPLIANCE=0 run_sourced "$MG_NOTICE" migrate_config_to_2_1 2>&1)"
assert_rc "a logged-in DIY config migrates" "$?" 0
assert_eq "the first apply prints one settings-editor notice (#3579)" \
    "$(printf '%s\n' "$mg_notice" | grep -c 'settings editor is now on')" "1"
assert_contains "the notice says how to turn it off (#3579)" "$mg_notice" "dashboard.control.enabled to false"
assert_eq "the migration writes no control key (#3579)" \
    "$(jq -r 'if (.dashboard.control // null) == null then "absent" else "present" end' "$MG_NOTICE/config.json")" absent
assert_eq "the migrated render turns the editor on (#3579)" \
    "$(PITHEAD_APPLIANCE=0 run_sourced "$MG_NOTICE" control_enabled_default)" "true"
mg_second="$(PITHEAD_APPLIANCE=0 run_sourced "$MG_NOTICE" migrate_config_to_2_1 2>&1)"
assert_eq "the notice is printed once, not every apply (#3579)" \
    "$(printf '%s\n' "$mg_second" | grep -c 'settings editor is now on')" "0"
MG_NOTICE_SET="$MG/editor-notice-set"
mkdir -p "$MG_NOTICE_SET"
cp "$MG_DATA/inputs/appliance-control.json" "$MG_NOTICE_SET/config.json"
cp "$ROOT/VERSION" "$MG_NOTICE_SET/VERSION"
mg_set_notice="$(PITHEAD_APPLIANCE=0 run_sourced "$MG_NOTICE_SET" migrate_config_to_2_1 2>&1)"
assert_eq "an explicit control value gets no notice (#3579)" \
    "$(printf '%s\n' "$mg_set_notice" | grep -c 'settings editor is now on')" "0"
MG_NOTICE_FALSE="$MG/editor-notice-explicit-false"
mkdir -p "$MG_NOTICE_FALSE"
jq '.dashboard.control={enabled:false}' "$MG_DATA/inputs/diy-login.json" >"$MG_NOTICE_FALSE/config.json"
cp "$ROOT/VERSION" "$MG_NOTICE_FALSE/VERSION"
mg_false_notice="$(PITHEAD_APPLIANCE=0 run_sourced "$MG_NOTICE_FALSE" migrate_config_to_2_1 2>&1)"
assert_eq "an explicit false gets no editor notice (#3579)" \
    "$(printf '%s\n' "$mg_false_notice" | grep -c 'settings editor is now on')" "0"
assert_eq "the explicit false survives migration (#3579)" \
    "$(jq -r '.dashboard.control.enabled' "$MG_NOTICE_FALSE/config.json")" "false"

MG_DRY="$MG/dry"
mkdir -p "$MG_DRY"
cp "$MG_DATA/inputs/diy-login.json" "$MG_DRY/config.json"
cp "$MG_DRY/config.json" "$MG_DRY/before"
PITHEAD_APPLIANCE=0 run_sourced "$MG_DRY" eval 'PITHEAD_DRY_RUN=1; migrate_config_to_2_1' >/dev/null 2>&1
assert_rc "dry migration succeeds" "$?" 0
cmp -s "$MG_DRY/config.json" "$MG_DRY/before" && ok "dry migration leaves the bytes unchanged" || bad "dry migration leaves the bytes unchanged" changed
[ ! -e "$MG_DRY/config.json.bak-2.0" ] && ok "dry migration writes no backup" || bad "dry migration writes no backup" present

MG_FUTURE="$MG/future"
mkdir -p "$MG_FUTURE"
jq '.config_version="9.9.9"' "$MG_DATA/inputs/workers-tokens.json" >"$MG_FUTURE/config.json"
cp "$ROOT/VERSION" "$MG_FUTURE/VERSION"
cp "$MG_FUTURE/config.json" "$MG_FUTURE/before"
mg_out=$(PITHEAD_APPLIANCE=0 run_sourced "$MG_FUTURE" parse_and_validate_config 2>&1)
cmp -s "$MG_FUTURE/config.json" "$MG_FUTURE/before" && ok "a future stamp is left alone" || bad "a future stamp is left alone" changed
assert_contains "a future stamp keeps the existing warning" "$mg_out" "written by pithead 9.9.9"

MG_INFER="$MG/infer"
mkdir -p "$MG_INFER"
for mg_case in 'clearnet-performance performance' 'privacy-shaped privacy' 'diy-login balance'; do
    read -r mg_fixture mg_expected <<<"$mg_case"
    cp "$MG_DATA/inputs/$mg_fixture.json" "$MG_INFER/config.json"
    PITHEAD_APPLIANCE=0 run_sourced "$MG_INFER" migrate_config_to_2_1 >/dev/null 2>&1
    assert_eq "$mg_fixture infers $mg_expected" "$(jq -r .profile "$MG_INFER/config.json")" "$mg_expected"
done
jq '.donation={"enabled":true,"percent":1}' "$MG_DATA/inputs/clearnet-performance.json" >"$MG_INFER/config.json"
PITHEAD_APPLIANCE=0 run_sourced "$MG_INFER" migrate_config_to_2_1 >/dev/null 2>&1
assert_eq "an enabled donation keeps its Tor route through the migration" "$(jq -r '"\(.profile) \(.donation.tor)"' "$MG_INFER/config.json")" "performance true"
for mg_case in 'true balance' 'false performance'; do
    read -r mg_tor mg_expected <<<"$mg_case"
    jq --argjson tor "$mg_tor" '.donation={"enabled":true,"percent":1,"tor":$tor}' "$MG_DATA/inputs/clearnet-performance.json" >"$MG_INFER/config.json"
    PITHEAD_APPLIANCE=0 run_sourced "$MG_INFER" migrate_config_to_2_1 >/dev/null 2>&1
    assert_eq "an explicit donation.tor $mg_tor counts toward the profile" "$(jq -r '"\(.profile) \(.donation.tor)"' "$MG_INFER/config.json")" "$mg_expected $mg_tor"
done
jq '.p2pool.clearnet=true | .tor.auto_heal=true' "$MG_DATA/inputs/diy-login.json" >"$MG_INFER/config.json"
PITHEAD_APPLIANCE=0 run_sourced "$MG_INFER" migrate_config_to_2_1 >/dev/null 2>&1
assert_eq "a mixed config migrates to balance" "$(jq -r .profile "$MG_INFER/config.json")" balance
assert_eq "a mixed config keeps its explicit override" "$(jq -r .p2pool.clearnet "$MG_INFER/config.json")" true

jq '.monero.clearnet_initial_sync=true | .tari.clearnet_initial_sync=true | .network.tor_egress_firewall=false' "$MG_DATA/inputs/diy-login.json" >"$MG_INFER/config.json"
PITHEAD_APPLIANCE=0 run_sourced "$MG_INFER" migrate_config_to_2_1 >/dev/null 2>&1
assert_eq "a partly Performance-shaped config stays balance" "$(jq -r .profile "$MG_INFER/config.json")" balance

MG_BAK="$MG/backup-failure"
mkdir -p "$MG_BAK"
cp "$MG_DATA/inputs/diy-login.json" "$MG_BAK/config.json"
PITHEAD_APPLIANCE=0 run_sourced "$MG_BAK" eval 'cp() { return 1; }; migrate_config_to_2_1' >/dev/null 2>&1
assert_rc "a failed backup refuses the migration" "$?" 1
cmp -s "$MG_BAK/config.json" "$MG_DATA/inputs/diy-login.json" && ok "a failed backup leaves the config untouched" || bad "a failed backup leaves the config untouched" changed

build_backup_sandbox
cp "$ROOT/VERSION" "$BK/VERSION"
MG_TREE="$MG/restore-tree"
mkdir -p "$MG_TREE/${BK#/}"
cp "$MG_DATA/inputs/workers-tokens.json" "$MG_TREE/${BK#/}/config.json"
cp "$BK/.env" "$MG_TREE/${BK#/}/.env"
tar -czf "$MG/v2.tar.gz" -C "$MG_TREE" "${BK#/}/config.json" "${BK#/}/.env"
run_sourced "$BK" restore_apply "$MG/v2.tar.gz" "" "$MG/restore-error" "$MG/restored" "" "$MG/restore-stage" >/dev/null 2>&1
assert_rc "a 2.0.0 backup restores" "$?" 0
cp "$MG/restored" "$BK/config.json"
PITHEAD_APPLIANCE=0 run_sourced "$BK" parse_and_validate_config >/dev/null 2>&1
assert_rc "a restored 2.0.0 backup applies" "$?" 0
assert_eq "a restored 2.0.0 backup ends migrated" "$(jq -r .profile "$BK/config.json")" balance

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
