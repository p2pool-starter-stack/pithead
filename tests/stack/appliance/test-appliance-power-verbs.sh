# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${SANDBOX:?}"
: "${STACK:?}"

echo "== black-box: control power-reboot and power-shutdown (appliance only, host-side confirm) =="
PWC="$SANDBOX/power-control"
PWREQS="$PWC/data/control/requests"
PWRES="$PWC/data/control/results"
PWAUDIT="$PWC/data/control/audit/control.log"
PWOS="$PWC/osdir"
mkdir -p "$PWREQS" "$PWRES" "$PWC/data/control/staged" "$PWC/data/control/audit" "$PWOS"
cp "$STACK" "$PWC/pithead"
make_stubs "$PWC/bin"
printf '1.3.1' >"$PWC/VERSION"
printf '{}' >"$PWC/config.json"
cat >"$PWC/.env" <<EOT
DEPLOYMENT_COMPLETED=true
DASHBOARD_CONTROL_ENABLED=true
CONTROL_DIR=$PWC/data/control
NETWORK_PREFIX=10.9.0
EOT
cat >"$PWC/bin/systemctl" <<'EOT'
#!/usr/bin/env bash
echo "[systemctl] $*" >>"${PW_ORDER_LOG:?}"
find "${PW_REQS:?}" -name '*.json' | wc -l >"${PW_ORDER_LOG:?}.left"
[ "${PW_SYSTEMCTL_FAIL:-}" != 1 ]
EOT
cat >"$PWC/bin/docker" <<'EOT'
#!/usr/bin/env bash
echo "[docker] $*" >>"${PW_ORDER_LOG:?}"
case "$*" in
"compose stop")
    [ -z "${PW_STOP_ADD:-}" ] || cp $PW_STOP_ADD "${PW_REQS:?}/"
    [ -z "${PW_STOP_BREAK_AUDIT:-}" ] || { rm -f "$PW_STOP_BREAK_AUDIT" && mkdir "$PW_STOP_BREAK_AUDIT"; }
    /bin/sleep "${PW_STOP_SLEEP:-0}"
    [ "${PW_STOP_FAIL:-}" != 1 ]
    ;;
"compose start") [ "${PW_START_FAIL:-}" != 1 ] ;;
esac
EOT
chmod +x "$PWC/bin/systemctl" "$PWC/bin/docker"
pwrun() {
    (cd "$PWC" && PATH="$PWC/bin:$PATH" PW_ORDER_LOG="$PWC/order.log" PW_REQS="$PWREQS" PITHEAD_APPLIANCE=1 \
        PITHEAD_OS_UPDATE_DIR="$PWOS" PITHEAD_RAUC_SYSTEM_CONF="$PWC/system.conf" \
        env "$@" ./pithead control-run-pending 2>&1)
}
pwintent() {
    if [ "$#" -ge 3 ]; then
        printf '{"id":"%s","action":"%s","actor":"admin","confirm":"%s"}\n' "$1" "$2" "$3" >"$PWREQS/$1.json"
    else
        printf '{"id":"%s","action":"%s","actor":"admin"}\n' "$1" "$2" >"$PWREQS/$1.json"
    fi
}
pwstatus() { jq -r '.status' "$PWRES/$1.json" 2>/dev/null; }
pwerror() { jq -r '.error' "$PWRES/$1.json" 2>/dev/null; }
pwpower() { grep -c '^\[systemctl\]' "$PWC/order.log" || true; }
pwreset() {
    rm -f "$PWRES"/*.json "$PWC/data/control/power-cooldown" "$PWOS/in-flight.json" "$PWAUDIT"
    : >"$PWC/order.log"
}
UP1="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
UP2="bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
UP3="dddddddd-dddd-4ddd-8ddd-dddddddddddd"
pwreset

pwintent "$UP1" power-reboot REBOOT
pwrun PITHEAD_APPLIANCE=0 >/dev/null
assert_eq "power-reboot off the appliance is rejected" "$(pwstatus "$UP1")" "rejected"
assert_contains "the DIY refusal uses the os-* wording" "$(pwerror "$UP1")" "Pithead OS appliance"
assert_eq "no power command off the appliance" "$(pwpower)" "0"
pwreset

for bad_confirm in "" "reboot" "SHUTDOWN"; do
    printf '{"id":"%s","action":"power-reboot","actor":"admin","confirm":"%s"}\n' "$UP1" "$bad_confirm" >"$PWREQS/$UP1.json"
    pwrun >/dev/null
    assert_eq "power-reboot with a missing, lowercase or wrong confirm word is rejected" "$(pwstatus "$UP1")" "rejected"
    assert_contains "the refusal names the word" "$(pwerror "$UP1")" "REBOOT"
    rm -f "$PWRES/$UP1.json"
done
pwintent "$UP1" power-reboot
pwrun >/dev/null
assert_eq "power-reboot without a confirm key is rejected" "$(pwstatus "$UP1")" "rejected"
pwintent "$UP1" power-shutdown REBOOT
pwrun >/dev/null
assert_eq "power-shutdown with the reboot word is rejected" "$(pwstatus "$UP1")" "rejected"
printf '{"id":"%s","action":"power-reboot","actor":"admin","confirm":"REBOOT","version":"1.0.0"}\n' "$UP1" >"$PWREQS/$UP1.json"
rm -f "$PWRES/$UP1.json"
pwrun >/dev/null
assert_eq "an extra request key is rejected" "$(pwstatus "$UP1")" "rejected"
assert_eq "no power command after a rejected word or shape" "$(pwpower)" "0"
assert_contains "the rejection is audited" "$(cat "$PWAUDIT")" '"action":"power-reboot","status":"rejected"'
assert_eq "no stack stop after a rejected word or shape" "$(grep -c 'compose stop' "$PWC/order.log" || true)" "0"
pwreset

pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "power-reboot reports rebooting" "$(pwstatus "$UP1")" "rebooting"
assert_eq "the stack is stopped first, then systemctl reboot" "$(tr '\n' '|' <"$PWC/order.log")" "[docker] compose stop|[systemctl] reboot|"
assert_contains "the audit line carries the actor and action" "$(cat "$PWAUDIT")" '"actor":"admin","action":"power-reboot","status":"rebooting"'
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_eq "power-shutdown reports shutting-down" "$(pwstatus "$UP1")" "shutting-down"
assert_eq "the stack is stopped first, then systemctl poweroff" "$(tr '\n' '|' <"$PWC/order.log")" "[docker] compose stop|[systemctl] poweroff|"
assert_contains "the shutdown audit line is lowercase-dashed" "$(cat "$PWAUDIT")" '"action":"power-shutdown","status":"shutting-down"'
printf '{"id":"%s","action":"power-reboot","actor":"admin","confirm":"REBOOT"}\n' "$UP2" >"$PWREQS/$UP2.json"
pwrun >/dev/null
assert_eq "a second power verb while the first is in flight is rejected" "$(pwstatus "$UP2")" "rejected"
assert_contains "the in-flight refusal carries a retry hint" "$(pwerror "$UP2")" "retry"
assert_eq "the in-flight refusal ordered no second power command" "$(pwpower)" "1"
printf '%s\n' "$(($(date +%s) - 400))" >"$PWC/data/control/power-cooldown"
rm -f "$PWRES/$UP1.json" "$PWRES/$UP2.json"
pwintent "$UP2" power-reboot REBOOT
pwrun >/dev/null
assert_eq "an expired cooldown lets the next verb run" "$(pwstatus "$UP2")" "rebooting"
pwreset

printf '{"step":"downloading"}\n' >"$PWRES/os-update-state.json"
pwintent "$UP1" power-reboot REBOOT
sleep 1
pwintent "$UP2" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_contains "the first power verb in a drain gets its own verdict" "$(pwerror "$UP1")" "update"
assert_eq "the second power verb in the same drain is rejected" "$(pwstatus "$UP2")" "rejected"
assert_contains "the budget refusal says retry" "$(pwerror "$UP2")" "retry"
assert_contains "the budget refusal names a power step" "$(pwerror "$UP2")" "power step"
rm -f "$PWRES/os-update-state.json"
pwreset

for step in downloading installing verifying reboot-pending; do
    printf '{"step":"%s"}\n' "$step" >"$PWRES/os-update-state.json"
    pwintent "$UP1" power-shutdown SHUTDOWN
    pwrun >/dev/null
    assert_eq "power-shutdown during an in-progress OS update step is rejected" "$(pwstatus "$UP1")" "rejected"
    assert_contains "the in-progress step refusal names the update" "$(pwerror "$UP1")" "update"
    assert_eq "no power command during an in-progress OS update step" "$(pwpower)" "0"
    rm -f "$PWRES/$UP1.json" "$PWC/data/control/power-cooldown"
done
printf '{"step":"idle"}\n' >"$PWRES/os-update-state.json"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "an idle OS update state allows the verb" "$(pwstatus "$UP1")" "rebooting"
pwreset

printf '{"id":"%s","status":"rebooting","ts":1}\n' "cccccccc-cccc-4ccc-8ccc-cccccccccccc" >"$PWRES/cccccccc-cccc-4ccc-8ccc-cccccccccccc.json"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "a reboot result already in flight rejects the verb" "$(pwstatus "$UP1")" "rejected"
assert_contains "the in-flight refusal says so" "$(pwerror "$UP1")" "in flight"
assert_eq "no power command with a result in flight" "$(pwpower)" "0"
pwreset

printf '{"id":"%s","status":"rebooting","ts":1}\n' "cccccccc-cccc-4ccc-8ccc-cccccccccccc" >"$PWRES/cccccccc-cccc-4ccc-8ccc-cccccccccccc.json"
touch -d '+1 day' "$PWRES/cccccccc-cccc-4ccc-8ccc-cccccccccccc.json"
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_eq "a power result dated in the future is not read as in flight" "$(pwstatus "$UP1")" "shutting-down"
pwreset

printf '%s\n' "$(date +%s)" >"$PWC/data/control/power-cooldown"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "a power verb inside the cooldown with no result in flight is rejected" "$(pwstatus "$UP1")" "rejected"
assert_contains "the cooldown refusal names the cooldown" "$(pwerror "$UP1")" "requested less than 5 minutes ago"
assert_eq "the cooldown ordered no power command" "$(pwpower)" "0"
pwreset

printf '{"to":"1.3.1","ts":%s}\n' "$(date +%s)" >"$PWOS/in-flight.json"
printf '{"step":"idle"}\n' >"$PWRES/os-update-state.json"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "the uncommitted-slot window rejects the verb" "$(pwstatus "$UP1")" "rejected"
assert_contains "the slot refusal explains the rollback" "$(pwerror "$UP1")" "previous version"
assert_eq "no power command in the uncommitted-slot window" "$(pwpower)" "0"
pwreset

printf '{"to":"9.9.9","ts":%s}\n' "$(date +%s)" >"$PWOS/in-flight.json"
printf '{"step":"idle"}\n' >"$PWRES/os-update-state.json"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "an armed update for a different version does not block the verb" "$(pwstatus "$UP1")" "rebooting"
pwreset

(
    flock 9
    exec sleep 20
) 9>>"$PWC/.pithead.lock" &
PWHOLDER=$!
sleep 1
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
kill "$PWHOLDER" 2>/dev/null || true
wait "$PWHOLDER" 2>/dev/null || true
assert_eq "a held mutation lock rejects the verb" "$(pwstatus "$UP1")" "rejected"
assert_contains "the lock refusal says so" "$(pwerror "$UP1")" "lock"
assert_eq "no power command while the lock is held" "$(pwpower)" "0"
pwreset

pwintent "$UP1" power-reboot REBOOT
sleep 1
pwintent "$UP2" restart
sleep 1
pwintent "$UP3" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_eq "no request is left queued after an ordered power command" "$(find "$PWREQS" -name '*.json' | wc -l)" "0"
assert_eq "a queued verb after an ordered power command is rejected" "$(pwstatus "$UP2")" "rejected"
assert_contains "the queued verb refusal says a power action is under way" "$(pwerror "$UP2")" "under way"
assert_eq "a queued power verb after an ordered one is rejected" "$(pwstatus "$UP3")" "rejected"
assert_contains "the queued power refusal says a power action is under way" "$(pwerror "$UP3")" "under way"
assert_eq "the queue was already empty when the power command was ordered" "$(tr -d ' ' <"$PWC/order.log.left")" "0"
assert_eq "no other verb ran after the ordered power command" "$(tr '\n' '|' <"$PWC/order.log")" "[docker] compose stop|[systemctl] reboot|"
pwreset

for old_verb in sys-reboot sys-poweroff; do
    pwintent "$UP1" "$old_verb"
    pwrun >/dev/null
    assert_contains "the removed $old_verb verb is unknown" "$(pwerror "$UP1")" "unknown action"
    assert_eq "the removed $old_verb verb orders nothing" "$(pwpower)" "0"
    pwreset
done

mkdir "$PWAUDIT"
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_eq "no stack stop or power command when the audit line cannot be written" "$(cat "$PWC/order.log")" ""
rmdir "$PWAUDIT"
pwreset

sed -i.bak 's/^DASHBOARD_CONTROL_ENABLED=true$/DASHBOARD_CONTROL_ENABLED=false/' "$PWC/.env"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_contains "the export-only channel refuses power-reboot" "$(pwerror "$UP1")" "control channel is off"
assert_eq "no power command from the export-only channel" "$(pwpower)" "0"
mv "$PWC/.env.bak" "$PWC/.env"
pwreset

pwintent "$UP2" power-shutdown SHUTDOWN
mv "$PWREQS/$UP2.json" "$PWC/$UP2.json"
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun PW_STOP_ADD="$PWC/$UP2.json" >/dev/null
assert_eq "a duplicate shutdown that arrives during the stack stop is gone before the power command" "$(tr -d ' ' <"$PWC/order.log.left")" "0"
assert_eq "the duplicate shutdown is rejected with a result" "$(pwstatus "$UP2")" "rejected"
assert_eq "the duplicate shutdown ordered no second power command" "$(pwpower)" "1"
rm -f "$PWC/$UP2.json"
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
sleep 1
pwintent "$UP2" power-shutdown SHUTDOWN
pwrun CONTROL_DRAIN_BUDGET_S=3 PW_STOP_SLEEP=4 >/dev/null
assert_eq "a stop longer than the drain budget still orders the power command" "$(pwstatus "$UP1")" "shutting-down"
assert_eq "a stop longer than the drain budget leaves no request queued" "$(find "$PWREQS" -name '*.json' | wc -l | tr -d ' ')" "0"
assert_eq "the request queued behind the long stop is rejected" "$(pwstatus "$UP2")" "rejected"
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
sleep 1
pwintent "$UP2" restart
pwrun PW_STOP_BREAK_AUDIT="$PWAUDIT" >/dev/null
assert_eq "a queued verb does not run when its refusal cannot be audited" "$(tr '\n' '|' <"$PWC/order.log")" "[docker] compose stop|[systemctl] poweroff|"
rmdir "$PWAUDIT"
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
ln -s /etc/hostname "$PWC/link.json"
pwrun PW_STOP_ADD="-P $PWC/link.json" >/dev/null
assert_contains "a non-regular request cleared before the power command is audited" "$(cat "$PWAUDIT")" '"action":"invalid","status":"refused-power"'
rm -f "$PWC/link.json"
pwreset

mkdir "$PWC/flood"
for n in $(seq 60); do ln -s /etc/hostname "$PWC/flood/$n.json"; done
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun PW_STOP_ADD="-P $PWC/flood/*.json" >/dev/null
assert_eq "a flood of junk requests adds at most 50 audit lines" "$(grep -c '"status":"refused-power"' "$PWAUDIT")" "50"
assert_eq "the whole flood is gone before the power command" "$(tr -d ' ' <"$PWC/order.log.left")" "0"
pwreset

rm -f "$PWC/flood"/*.json
for n in $(seq 60); do printf '{"id":"%08x-0000-4aaa-8aaa-%012x","action":"restart","actor":"admin"}\n' "$n" "$n" >"$PWC/flood/$n.json"; done
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun PW_STOP_ADD="-P $PWC/flood/*.json" >/dev/null
assert_eq "a flood of valid requests gets at most 50 rejected results" "$(find "$PWRES" -maxdepth 1 -name '*.json' ! -name "$UP1.json" | wc -l | tr -d ' ')" "50"
assert_eq "a flood of valid requests adds at most 50 rejected audit lines" "$(grep -c '"status":"rejected"' "$PWAUDIT" || true)" "50"
assert_eq "a flood of valid requests leaves the queue empty before the power command" "$(tr -d ' ' <"$PWC/order.log.left")" "0"
assert_eq "a flood of valid requests leaves nothing queued after the power command" "$(find "$PWREQS" -name '*.json' | wc -l | tr -d ' ')" "0"
rm -f "$PWC/flood"/*.json
pwreset

mkdir "$PWRES/.$UP1.tmp"
pwintent "$UP1" power-shutdown SHUTDOWN
pwrun >/dev/null
assert_eq "no stack stop or power command when the result cannot be written" "$(cat "$PWC/order.log")" ""
assert_eq "the cooldown stamp is removed when the result cannot be written" "$([ -e "$PWC/data/control/power-cooldown" ] && echo present || echo absent)" "absent"
rmdir "$PWRES/.$UP1.tmp"
pwreset

printf '%s\n' "$(($(date +%s) + 86400))" >"$PWC/data/control/power-cooldown"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "a cooldown stamp from the future does not lock the verb out" "$(pwstatus "$UP1")" "rebooting"
pwreset

printf '{"to":"9.9.9","ts":%s}\n' "$(date +%s)" >"$PWOS/in-flight.json"
printf 'not json' >"$PWRES/os-update-state.json"
pwintent "$UP1" power-reboot REBOOT
pwrun >/dev/null
assert_eq "an unreadable update state with an armed update rejects the verb" "$(pwstatus "$UP1")" "rejected"
assert_contains "the refusal names the unreadable state" "$(pwerror "$UP1")" "unreadable"
rm -f "$PWRES/os-update-state.json"
pwreset

pwintent "$UP1" power-reboot REBOOT
pwrun PW_SYSTEMCTL_FAIL=1 >/dev/null
assert_eq "a failed systemctl writes a failed result" "$(pwstatus "$UP1")" "failed"
assert_contains "the failed audit line is written" "$(cat "$PWAUDIT")" '"action":"power-reboot","status":"failed"'
assert_eq "the stack is started again after a failed systemctl" "$(tr '\n' '|' <"$PWC/order.log")" "[docker] compose stop|[systemctl] reboot|[docker] compose start|"
assert_contains "the failed result says the stack was not left stopped" "$(pwerror "$UP1")" "not left stopped"
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
pwrun PW_SYSTEMCTL_FAIL=1 PW_START_FAIL=1 >/dev/null
assert_eq "a failed systemctl and a failed restart write a failed result" "$(pwstatus "$UP1")" "failed"
assert_contains "the failed result says the stack did not start again" "$(pwerror "$UP1")" "did not start again"
pwreset

pwintent "$UP1" power-shutdown SHUTDOWN
pwrun PW_STOP_FAIL=1 >/dev/null
assert_eq "a stop error does not block the power-off" "$(pwstatus "$UP1")" "shutting-down"
assert_eq "the stop was retried once" "$(grep -c '^\[docker\] compose stop' "$PWC/order.log" || true)" "2"
assert_eq "the power command was ordered after the stop error" "$(pwpower)" "1"

PW_HOST_ACTIONS=$(sed -n 's/^[[:space:]]*\(power-[a-z |-]*\)).*/\1/p' "$ROOT/lib/pithead/49-control-request-loop.sh" |
    tr '|' '\n' | sed 's/ //g;s/^power-//' | sort | tr '\n' ' ')
PW_ROUTE_ACTIONS=$(sed -n 's/^POWER_ACTIONS = frozenset({\(.*\)})$/\1/p' "$ROOT/dashboard/mining_dashboard/web/views/power_views.py" |
    tr -d '"' | tr ',' '\n' | sed 's/ //g' | grep . | sort | tr '\n' ' ')
assert_eq "the host case names the two power verbs" "$PW_HOST_ACTIONS" "reboot shutdown "
assert_eq "the route's actions match the host case exactly, both ways" "$PW_ROUTE_ACTIONS" "$PW_HOST_ACTIONS"

unset PW_HOST_ACTIONS PW_ROUTE_ACTIONS old_verb
unset -f pwrun pwintent pwstatus pwerror pwpower pwreset
rm -rf "$PWC"
unset PWC PWREQS PWRES PWAUDIT PWOS UP1 UP2 UP3 PWHOLDER bad_confirm step n
