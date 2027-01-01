# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== control channel: worker-upgrade-all rolls the fleet one rig at a time (#3823) =="
WUA="$SANDBOX/ctrl3823"
mkdir -p "$WUA/staged" "$WUA/results" "$WUA/audit" "$WUA/bin"
printf 'v9.9.9' >"$WUA/staged/.rigforge-latest-tag"
cat >"$WUA/config.json" <<'EOF2'
{ "workers": { "list": [
    { "name": "rig-a", "host": "192.0.2.1", "control_port": 8082, "token": "tok-a" },
    { "name": "rig-b", "host": "192.0.2.2", "control_port": 8082, "token": "tok-b" },
    { "name": "rig-c", "host": "192.0.2.3", "control_port": 8082, "token": "tok-c" },
    { "name": "rig-d", "host": "192.0.2.4" }
] } }
EOF2
cat >"$WUA/bin/curl" <<EOF2
#!/usr/bin/env bash
cat >/dev/null
out="" url=""
while [ \$# -gt 0 ]; do
    case "\$1" in
    -o) out="\$2"; shift 2 ;;
    *) url="\$1"; shift ;;
    esac
done
echo "\$url" >>"$WUA/dials.log"
case "\$url" in
*/upgrade) printf '{"change_id":"chg-9"}' >"\$out"; printf '202' ;;
http://192.0.2.2:*/status) printf '{"change_id":"chg-9","status":"failed","reason":"build broke"}' >"\$out"; printf '200' ;;
http://192.0.2.3:*/status) printf '{"change_id":"chg-9","status":"noop","reason":"already on v9.9.9"}' >"\$out"; printf '200' ;;
*/status) printf '{"change_id":"chg-9","status":"applied"}' >"\$out"; printf '200' ;;
*) printf '000' ;;
esac
exit 0
EOF2
printf '#!/usr/bin/env bash\n:\n' >"$WUA/bin/sleep"
chmod +x "$WUA/bin/curl" "$WUA/bin/sleep"
wua_run() { # <uuid> <intent-json> [budget]
    printf '%s\n' "$2" >"$WUA/req.json"
    PATH="$WUA/bin:$PATH" CONTROL_WU_BUDGET="${3:-1}" PITHEAD_CONFIG_FILE="$WUA/config.json" \
        run_sourced_e "$SANDBOX" control_process_request "$WUA/req.json" "$WUA" >/dev/null 2>&1
}
wua1="45454545-4545-4545-9545-454545454545"
wua_run "$wua1" "{\"id\":\"$wua1\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"rig-a\",\"rig-b\",\"ghost\",\"rig-d\",\"rig-c\"]}"
assert_eq "the run settles as completed" "$(jq -r '.status' "$WUA/results/$wua1.json")" "completed"
assert_eq "each rig lands in request order with its own settled outcome" \
    "$(jq -r '[.rigs[] | .name + ":" + .status] | join(",")' "$WUA/results/$wua1.json")" \
    "rig-a:applied,rig-b:failed,ghost:rejected,rig-d:rejected,rig-c:noop"
assert_eq "a mid-run failure does not stop the later rigs" \
    "$(jq -r '.counts | [.applied, .failed, .noop, .rejected] | join(",")' "$WUA/results/$wua1.json")" "1,1,1,2"
assert_contains "a rig that cannot take the upgrade carries its reason" \
    "$(jq -r '.rigs[3].reason' "$WUA/results/$wua1.json")" "no token"
assert_contains "a failed rig carries the rig's reason" \
    "$(jq -r '.rigs[1].reason' "$WUA/results/$wua1.json")" "build broke"
assert_eq "the rigs are dialed strictly one after another" \
    "$(grep '/upgrade$' "$WUA/dials.log" | sed -E 's#http://([0-9.]+):.*#\1#' | tr '\n' ' ')" "192.0.2.1 192.0.2.2 192.0.2.3 "
assert_eq "no per-rig result files are left behind" "$(find "$WUA/results" -type f | wc -l | tr -d ' ')" "1"
assert_contains "the run is audited as completed" "$(cat "$WUA/audit/control.log")" '"action":"worker-upgrade-all","status":"completed"'
assert_contains "each rig upgrade is audited too" "$(cat "$WUA/audit/control.log")" '"action":"worker-upgrade","status":"applied"'
assert_eq "the run's audit lines match the dashboard's #3865 reader fixture" \
    "$(grep "\"id\":\"$wua1" "$WUA/audit/control.log" | sed -E 's/"ts":"[^"]*"/"ts":"2026-01-01T00:00:00Z"/')" \
    "$(cat "$ROOT/dashboard/tests/service/fixtures/worker-upgrade-all-control.jsonl")"
if grep -q 'tok-' "$WUA/audit/control.log" "$WUA"/results/*.json 2>/dev/null; then
    bad "worker-upgrade-all never leaks a token to results/audit" "token found"
else
    ok "worker-upgrade-all never leaks a token to results/audit"
fi
wua2="56565656-5656-4565-9565-565656565656"
wua_run "$wua2" "{\"id\":\"$wua2\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"rig-a\"]}" 0
assert_contains "a run over the per-drain budget is rejected" "$(jq -r '.error' "$WUA/results/$wua2.json")" "already in this cycle"
wua3="67676767-6767-4676-9676-676767676767"
wua_run "$wua3" "{\"id\":\"$wua3\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"9.9.9\",\"workers\":[\"rig-a\"]}"
assert_contains "a malformed version is rejected" "$(jq -r '.error' "$WUA/results/$wua3.json")" "version"
wua4="78787878-7878-4787-9787-787878787878"
wua_run "$wua4" "{\"id\":\"$wua4\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"rig-a\",\"rig-a\"]}"
assert_contains "duplicate rig names are rejected" "$(jq -r '.error' "$WUA/results/$wua4.json")" "distinct rig names"
wua6="9a9a9a9a-9a9a-4a9a-9a9a-9a9a9a9a9a9a"
wua_run "$wua6" "{\"id\":\"$wua6\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"rig-a\"]}"
assert_contains "a second run inside the cooldown is rejected" "$(jq -r '.error' "$WUA/results/$wua6.json")" "less than 5 minutes ago"
assert_eq "and the rejection names its action so the dashboard can show it" "$(jq -r '.action' "$WUA/results/$wua6.json")" "worker-upgrade-all"
wua7="abababab-abab-4bab-9bab-abababababab"
wua_run "$wua7" "{\"id\":\"$wua7\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"bad name\"]}"
assert_contains "a rig name outside the printable charset is rejected" "$(jq -r '.error' "$WUA/results/$wua7.json")" "distinct rig names"
rm -f "$WUA/staged/.worker-upgrade-all-stamp"
jq -n '{workers: {list: [range(0;22) | {name: ("big-" + tostring), host: "192.0.2.50", control_port: 8082, token: "tok-big"}]}}' >"$WUA/config.json"
: >"$WUA/dials.log"
wua5="89898989-8989-4898-9898-898989898989"
wua_names=$(jq -nc '[range(0;22) | "big-" + tostring]')
wua_run "$wua5" "{\"id\":\"$wua5\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":$wua_names}"
assert_eq "a run past the per-run limit upgrades 20 rigs and reports the rest as not started" \
    "$(jq -r '[.counts.applied, .counts.not_started] | join(",")' "$WUA/results/$wua5.json")" "20,2"
assert_eq "the runner dials no rig past the per-run limit" "$(grep -c '/upgrade$' "$WUA/dials.log")" "20"
rm -f "$WUA/staged/.worker-upgrade-all-stamp"
cat >"$WUA/bin/curl" <<EOF2
#!/usr/bin/env bash
cat >/dev/null
out=""
while [ \$# -gt 0 ]; do
    case "\$1" in
    -o) out="\$2"; shift 2 ;;
    *) shift ;;
    esac
done
printf 'not json' >"\$out"
printf '202'
EOF2
wua8="bcbcbcbc-bcbc-4cbc-9cbc-bcbcbcbcbcbc"
(export CONTROL_WU_POLL_CAP=1 && wua_run "$wua8" "{\"id\":\"$wua8\",\"action\":\"worker-upgrade-all\",\"actor\":\"admin\",\"version\":\"v9.9.9\",\"workers\":[\"big-0\",\"big-1\"]}")
assert_eq "a rig answering 202 with a non-JSON body does not abort the run" \
    "$(jq -r '.status + ":" + (.rigs | length | tostring)' "$WUA/results/$wua8.json")" "completed:2"
echo "== control channel: worker-restart drives the rig's restart verb to a settled outcome (#3825) =="
WR="$SANDBOX/ctrl3825"
mkdir -p "$WR/bin"
cat >"$WR/config.json" <<'EOF2'
{ "workers": { "list": [
    { "name": "rig-a", "host": "192.0.2.1", "control_port": 8082, "token": "tok-a" },
    { "name": "rig-nohost", "control_port": 8082, "token": "tok-n" },
    { "name": "rig-notoken", "host": "192.0.2.2" }
] } }
EOF2
cat >"$WR/bin/curl" <<EOF2
#!/usr/bin/env bash
stdin=\$(cat)
args="\$*" out="" url="" method=""
while [ \$# -gt 0 ]; do
    case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -X) method="\$2"; shift 2 ;;
    *) url="\$1"; shift ;;
    esac
done
printf '%s %s CONFIG=%s ARGS=%s\\n' "\$method" "\$url" "\$stdin" "\$args" >>"\$WR_DIR/dials.log"
case "\$url" in
*/restart) printf '%s' "\$WR_POST_BODY" >"\$out"; printf '%s' "\${WR_POST_CODE:-202}" ;;
*/status*) printf '%s' "\$WR_STATUS_BODY" >"\$out"; printf '200' ;;
*) printf '000' ;;
esac
exit \${WR_CURL_EXIT:-0}
EOF2
printf '#!/usr/bin/env bash\n:\n' >"$WR/bin/sleep"
chmod +x "$WR/bin/curl" "$WR/bin/sleep"
wr_run() {
    local dir="$WR/$1"
    mkdir -p "$dir/staged" "$dir/results" "$dir/audit"
    printf '{"id":"%s","action":"worker-restart","actor":"admin","worker":"%s"}\n' "$1" "$2" >"$dir/req.json"
    WR_DIR="$dir" PATH="$WR/bin:$PATH" CONTROL_WR_BUDGET="${3:-1}" CONTROL_WR_POLL_CAP="${WR_CAP:-5}" \
        PITHEAD_CONFIG_FILE="$WR/config.json" \
        run_sourced_e "$SANDBOX" control_process_request "$dir/req.json" "$dir" >/dev/null 2>&1
    WR_LAST="$dir"
}
wr_status() { jq -r '.status' "$WR_LAST/results/$1.json" 2>/dev/null; }
export WR_POST_BODY='{"change_id":"0123456789abcdef"}' WR_STATUS_BODY='{"change_id":"0123456789abcdef","status":"applied","verb":"restart"}'

wr1="a1a1a1a1-0001-4001-9001-a1a1a1a1a1a1"
wr_run "$wr1" rig-a
assert_eq "a restart the rig confirms live settles as applied" "$(wr_status "$wr1")" "applied"
assert_eq "the settled result carries the rig's change_id" "$(jq -r '.change_id' "$WR_LAST/results/$wr1.json")" "0123456789abcdef"
assert_contains "the rig is dialed with a POST to /restart" "$(cat "$WR_LAST/dials.log")" "POST http://192.0.2.1:8082/restart"
assert_contains "the status poll names the change_id" "$(cat "$WR_LAST/dials.log")" "/status?change_id=0123456789abcdef"
assert_contains "the bearer rides curl's stdin config" "$(grep '/restart' "$WR_LAST/dials.log")" "Authorization: Bearer tok-a"
assert_contains "the fake curl records its argv" "$(grep -o 'ARGS=.*' "$WR_LAST/dials.log")" "--config -"
assert_not_contains "the bearer stays out of curl argv" "$(grep -o 'ARGS=.*' "$WR_LAST/dials.log")" "tok-a"
assert_not_contains "the token never reaches results or audit" "$(cat "$WR_LAST"/results/*.json "$WR_LAST/audit/control.log")" "tok-a"
assert_contains "the settled restart is audited" "$(cat "$WR_LAST/audit/control.log")" '"action":"worker-restart","status":"applied"'

wr2="a1a1a1a1-0002-4002-9002-a1a1a1a1a1a1"
WR_STATUS_BODY='{"change_id":"0123456789abcdef","status":"failed","reason":"miner never reported a hashrate"}' wr_run "$wr2" rig-a
assert_eq "a restart that never went live settles as failed" "$(wr_status "$wr2")" "failed"
assert_contains "the failure carries the rig's reason" "$(jq -r '.reason' "$WR_LAST/results/$wr2.json")" "never reported a hashrate"

wr3="a1a1a1a1-0003-4003-9003-a1a1a1a1a1a1"
WR_STATUS_BODY='{"change_id":"0123456789abcdef","status":"rejected","reason":"thermal hold"}' wr_run "$wr3" rig-a
assert_eq "a restart the rig's oneshot refuses settles as rejected" "$(wr_status "$wr3")" "rejected"
wr4="a1a1a1a1-0004-4004-9004-a1a1a1a1a1a1"
WR_STATUS_BODY='{"change_id":"0123456789abcdef","status":"throttled"}' wr_run "$wr4" rig-a
assert_eq "a restart inside the rig's cooldown settles as throttled" "$(wr_status "$wr4")" "throttled"

wr5="a1a1a1a1-0005-4005-9005-a1a1a1a1a1a1"
WR_STATUS_BODY='{"change_id":"0123456789abcdef","status":"pending"}' WR_CAP=0 wr_run "$wr5" rig-a
assert_eq "a restart still pending at the poll cap is accepted, not applied" "$(wr_status "$wr5")" "accepted"
wr6="a1a1a1a1-0006-4006-9006-a1a1a1a1a1a1"
WR_STATUS_BODY='{"change_id":"ffffffffffffffff","status":"applied"}' WR_CAP=1 wr_run "$wr6" rig-a
assert_eq "a terminal status of another change is never taken as this restart's outcome" "$(wr_status "$wr6")" "accepted"

wr7="a1a1a1a1-0007-4007-9007-a1a1a1a1a1a1"
WR_POST_CODE=409 WR_POST_BODY='{"error":"an upgrade is in flight"}' wr_run "$wr7" rig-a
assert_eq "a restart the rig refuses with 409 settles as rejected" "$(wr_status "$wr7")" "rejected"
assert_contains "the rejection carries the rig's reason" "$(jq -r '.error' "$WR_LAST/results/$wr7.json")" "an upgrade is in flight"
assert_not_contains "a refused restart is never polled" "$(cat "$WR_LAST/dials.log")" "/status"
wr15="a1a1a1a1-0015-4015-9015-a1a1a1a1a1a1"
WR_POST_CODE=429 WR_POST_BODY='{"error":"restart rate limited; retry in 40 seconds"}' wr_run "$wr15" rig-a
assert_eq "a second restart inside the rig's window settles as throttled" "$(wr_status "$wr15")" "throttled"
assert_contains "the throttle carries the rig's wait" "$(jq -r '.reason' "$WR_LAST/results/$wr15.json")" "retry in 40 seconds"
assert_not_contains "a throttled restart is never polled" "$(cat "$WR_LAST/dials.log")" "/status"
wr8="a1a1a1a1-0008-4008-9008-a1a1a1a1a1a1"
WR_POST_CODE=404 WR_POST_BODY='' wr_run "$wr8" rig-a
assert_contains "a rig without the verb says its release predates it" "$(jq -r '.error' "$WR_LAST/results/$wr8.json")" "predates the restart verb"
wr9="a1a1a1a1-0009-4009-9009-a1a1a1a1a1a1"
WR_POST_BODY='{"change_id":"not-an-id"}' wr_run "$wr9" rig-a
assert_eq "a malformed change id from the rig settles as failed" "$(wr_status "$wr9")" "failed"
wr10="a1a1a1a1-0010-4010-9010-a1a1a1a1a1a1"
WR_CURL_EXIT=7 wr_run "$wr10" rig-a
assert_eq "an unreachable rig settles as failed" "$(wr_status "$wr10")" "failed"

wr11="a1a1a1a1-0011-4011-9011-a1a1a1a1a1a1"
wr_run "$wr11" ghost
assert_contains "an unknown rig is rejected before any dial" "$(jq -r '.error' "$WR_LAST/results/$wr11.json")" "no configured host"
wr12="a1a1a1a1-0012-4012-9012-a1a1a1a1a1a1"
wr_run "$wr12" rig-notoken
assert_contains "a rig without a token is rejected" "$(jq -r '.error' "$WR_LAST/results/$wr12.json")" "no token"
wr13="a1a1a1a1-0013-4013-9013-a1a1a1a1a1a1"
wr_run "$wr13" rig-a 0
assert_contains "a restart over the per-drain budget is rejected" "$(jq -r '.error' "$WR_LAST/results/$wr13.json")" "already in this cycle"
assert_eq "none of the refused restarts dialed" "$(cat "$WR/$wr11/dials.log" "$WR/$wr12/dials.log" "$WR/$wr13/dials.log" 2>/dev/null)" ""
wr14="a1a1a1a1-0014-4014-9014-a1a1a1a1a1a1"
mkdir -p "$WR/$wr14/staged" "$WR/$wr14/results" "$WR/$wr14/audit"
printf '{"id":"%s","action":"worker-restart","actor":"admin","worker":"rig-a","duplicate_identity":true}\n' "$wr14" >"$WR/$wr14/req.json"
WR_DIR="$WR/$wr14" PATH="$WR/bin:$PATH" CONTROL_WR_BUDGET=1 PITHEAD_CONFIG_FILE="$WR/config.json" \
    run_sourced_e "$SANDBOX" control_process_request "$WR/$wr14/req.json" "$WR/$wr14" >/dev/null 2>&1
assert_contains "a restart of a duplicate-identity rig is refused with the cure" "$(jq -r '.error' "$WR/$wr14/results/$wr14.json")" "its own worker name, rig id and access token"
assert_eq "the duplicate-identity restart never dialed" "$(cat "$WR/$wr14/dials.log" 2>/dev/null)" ""
WRD="$WR/drain"
mkdir -p "$WRD/requests" "$WRD/staged" "$WRD/results" "$WRD/audit"
wrd1="a1a1a1a1-0016-4016-9016-a1a1a1a1a1a1"
wrd2="a1a1a1a1-0017-4017-9017-a1a1a1a1a1a1"
for id in "$wrd1" "$wrd2"; do
    printf '{"id":"%s","action":"worker-restart","actor":"admin","worker":"rig-a"}\n' "$id" >"$WRD/requests/$id.json"
done
touch -d "-1 minute" "$WRD/requests/$wrd1.json"
(
    export PITHEAD_CONFIG_FILE="$WR/config.json"
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    env_get() { [ "$1" = DASHBOARD_CONTROL_ENABLED ] && printf true || printf '%s' "$WRD"; }
    render_masked_config() { :; }
    control_redact_stale_kits() { :; }
    WR_DIR="$WRD" PATH="$WR/bin:$PATH" control_run_pending >/dev/null 2>&1
)
assert_eq "one drain runs the first restart" "$(jq -r '.status' "$WRD/results/$wrd1.json")" "applied"
assert_contains "the same drain refuses a second" "$(jq -r '.error' "$WRD/results/$wrd2.json")" "already in this cycle"
unset WR_POST_BODY WR_STATUS_BODY
