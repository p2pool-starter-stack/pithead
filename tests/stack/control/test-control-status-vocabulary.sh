# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# The two poll loops keep polling on a word they do not know, so together they must name every final word of the fixture (#1422).
echo "== unit: the control-status vocabulary is guarded at its third site too — the pithead script's two control_worker_* poll loops (#1422) =="

_CSV_FIXTURE="$ROOT/tests/integration/fakes/contract/v1/control-status.json"
_CSV_NON_TERMINAL='^(pending|started)$'

_csv_fixture_terminal=$(jq -r '.statuses[]' "$_CSV_FIXTURE" 2>/dev/null | grep -vE "$_CSV_NON_TERMINAL" | sort -u)
assert_contains "the vendored fixture actually lists terminal words to check against" "$_csv_fixture_terminal" "applied"

# Each function's `case "$status" in` arm list sits on the line right after the line that opens
# it — pull it from the function's own byte range so a `case` added to a LATER function (there is
# none today) can never be mistaken for either poll loop's.
_csv_arms_between() { # <start-pattern> <end-pattern>
    awk "/$1/,/$2/" "$STACK" | grep -A1 'case "\$status" in' | tail -1 | tr -d ' \t)' | tr '|' '\n' | sort -u
}

_csv_apply_arms=$(_csv_arms_between '^control_worker_apply\(\)' '^control_worker_upgrade\(\)')
_csv_upgrade_arms=$(_csv_arms_between '^control_worker_upgrade\(\)' '^os_update_staging_dir\(\)')
_csv_union_arms=$(printf '%s\n%s\n' "$_csv_apply_arms" "$_csv_upgrade_arms" | sort -u)

assert_contains "control_worker_apply's terminal case arm was actually found" "$_csv_apply_arms" "applied"
assert_contains "control_worker_upgrade's terminal case arm was actually found" "$_csv_upgrade_arms" "applied"
assert_eq "control_worker_apply + control_worker_upgrade terminal arms cover every terminal word of the fixture" \
    "$(comm -13 <(printf '%s\n' "$_csv_union_arms") <(printf '%s\n' "$_csv_fixture_terminal"))" ""

echo "== control channel: a duplicate-identity rig is refused before any dial (#4182) =="
DI="$SANDBOX/ctrl4182"
mkdir -p "$DI/staged" "$DI/results" "$DI/audit" "$DI/bin"
cat >"$DI/config.json" <<'JSON'
{ "workers": { "list": [
    { "name": "rig1", "host": "10.0.0.9", "control_port": 8082, "token": "tok-rig1" }
] } }
JSON
cat >"$DI/bin/curl" <<STUB
#!/usr/bin/env bash
echo "dialed \$*" >>"$DI/dials.log"
exit 7
STUB
chmod +x "$DI/bin/curl"
di_run() {
    printf '%s\n' "$1" >"$DI/req.json"
    PATH="$DI/bin:$PATH" PITHEAD_CONFIG_FILE="$DI/config.json" \
        run_sourced_e "$SANDBOX" control_process_request "$DI/req.json" "$DI" >/dev/null 2>&1
}
di_err() { jq -r '.error // ""' "$DI/results/$1.json"; }
da1="41820000-0001-4001-8001-000000000001"
da2="41820000-0002-4002-8002-000000000002"
du1="41820000-0003-4003-8003-000000000003"
du2="41820000-0004-4004-8004-000000000004"
export CONTROL_WA_BUDGET=5 CONTROL_WU_BUDGET=1
di_run "{\"id\":\"$da1\",\"action\":\"worker-apply\",\"actor\":\"admin\",\"worker\":\"rig1\",\"changes\":{\"DONATION\":2},\"duplicate_identity\":true}"
di_run "{\"id\":\"$du1\",\"action\":\"worker-upgrade\",\"actor\":\"admin\",\"worker\":\"rig1\",\"version\":\"v1.11.2\",\"duplicate_identity\":true}"
assert_eq "worker-apply of a duplicate-identity rig is rejected" "$(jq -r '.status' "$DI/results/$da1.json")" "rejected"
assert_contains "the apply refusal names the duplicate identity" "$(di_err "$da1")" "shares its rig id"
assert_contains "the apply refusal gives the cure" "$(di_err "$da1")" "its own worker name, rig id and access token"
assert_contains "worker-upgrade of a duplicate-identity rig is refused with the cure" "$(di_err "$du1")" "its own worker name, rig id and access token"
assert_eq "neither refusal dialed the rig, with the dial budget open" "$(cat "$DI/dials.log" 2>/dev/null)" ""
di_run "{\"id\":\"$da2\",\"action\":\"worker-apply\",\"actor\":\"admin\",\"worker\":\"rig1\",\"changes\":{\"DONATION\":2}}"
assert_not_contains "the same apply without the fault is not refused for identity" "$(di_err "$da2")" "shares its rig id"
assert_contains "the same apply without the fault dials the rig" "$(cat "$DI/dials.log" 2>/dev/null)" "dialed"
CONTROL_WU_BUDGET=0 di_run "{\"id\":\"$du2\",\"action\":\"worker-upgrade\",\"actor\":\"admin\",\"worker\":\"rig1\",\"version\":\"v1.11.2\"}"
assert_contains "the same upgrade without the fault gets past the identity gate" "$(di_err "$du2")" "already in this cycle"
unset CONTROL_WA_BUDGET CONTROL_WU_BUDGET
