# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== control channel: worker upgrade ceiling and updater-absent (#5134) =="
WU2="$SANDBOX/ctrl5134"
mkdir -p "$WU2/staged" "$WU2/results" "$WU2/audit" "$WU2/bin"
cat >"$WU2/config.json" <<'JSON'
{ "workers": { "list": [
    { "name": "rig1", "host": "10.0.0.9", "control_port": 8082, "token": "tok-rig1" }
] } }
JSON
ceiling_dir="$SANDBOX/ctrl5134-ceiling"
mkdir -p "$ceiling_dir/staged" "$ceiling_dir/results" "$ceiling_dir/audit" "$ceiling_dir/bin"
cp "$WU2/config.json" "$ceiling_dir/config.json"
printf '#!/usr/bin/env bash\necho "dialed $*" >>"%s/dials.log"\nexit 7\n' "$ceiling_dir" >"$ceiling_dir/bin/curl"
chmod +x "$ceiling_dir/bin/curl"
wc1="e1e1e1e1-e1e1-4e1e-9e1e-e1e1e1e1e1e1"
printf '{"id":"%s","action":"worker-upgrade","actor":"admin","worker":"rig1","version":"v9.9.9"}\n' "$wc1" >"$ceiling_dir/req.json"
PATH="$ceiling_dir/bin:$PATH" PITHEAD_VERSION=1.20.0 CONTROL_WU_BUDGET=1 PITHEAD_CONFIG_FILE="$ceiling_dir/config.json" \
    run_sourced_e "$SANDBOX" control_process_request "$ceiling_dir/req.json" "$ceiling_dir" >/dev/null 2>&1
assert_contains "a target above the coordinator version is refused before dialing" \
    "$(jq -r '.status + "|" + (.error // "")' "$ceiling_dir/results/$wc1.json")" "rejected|requested version v9.9.9 is above the coordinator's own version v1.20.0"
assert_eq "the above-ceiling refusal made NO network dial" "$(cat "$ceiling_dir/dials.log" 2>/dev/null)" ""
wu_absent_case() {
    local dir="$SANDBOX/ctrl5134-absent-$1"
    mkdir -p "$dir/staged" "$dir/results" "$dir/audit" "$dir/bin"
    cp "$WU2/config.json" "$dir/config.json"
    printf '%s' "v9.9.9" >"$dir/staged/.rigforge-latest-tag"
    cat >"$dir/bin/curl" <<CURLSTUB
#!/usr/bin/env bash
out="\$(cat >/dev/null)" url=""
while [ \$# -gt 0 ]; do
    case "\$1" in
    -o) out="\$2"; shift 2 ;;
    *) url="\$1"; shift ;;
    esac
done
case "\$url" in
*/update) printf '{"error":"not found"}' >"\$out"; printf '%s' "$2" ;;
*) printf '000' ;;
esac
exit 0
CURLSTUB
    chmod +x "$dir/bin/curl"
    printf '{"id":"%s","action":"worker-upgrade","actor":"admin","worker":"rig1","version":"v9.9.9"}\n' "$1" >"$dir/req.json"
    PATH="$dir/bin:$PATH" PITHEAD_VERSION=9.9.9 CONTROL_WU_BUDGET=1 PITHEAD_CONFIG_FILE="$dir/config.json" \
        run_sourced_e "$SANDBOX" control_process_request "$dir/req.json" "$dir" >/dev/null 2>&1
    assert_eq "$3: status is updater-absent, not failed/rejected" \
        "$(jq -r '.status' "$dir/results/$1.json" 2>/dev/null)" "updater-absent"
    assert_contains "$3: advises re-flash or Keep-everything" \
        "$(jq -r '.error // ""' "$dir/results/$1.json" 2>/dev/null)" "re-flash"
    assert_contains "$3: names Keep-everything" \
        "$(jq -r '.error // ""' "$dir/results/$1.json" 2>/dev/null)" "Keep-everything"
    assert_contains "$3: audited as updater-absent" \
        "$(cat "$dir/audit/control.log")" '"action":"worker-upgrade","status":"updater-absent"'
}
wa404="f404f404-4044-44f4-94f4-f404f4044044"
wu_absent_case "$wa404" 404 "a 404 on /update"
wa403="f403f403-4034-43f4-93f4-f403f4034034"
wu_absent_case "$wa403" 403 "a 403 on /update"
