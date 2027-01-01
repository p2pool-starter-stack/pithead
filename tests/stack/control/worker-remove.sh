# shellcheck shell=bash
# shellcheck disable=SC2030,SC2031
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== control channel: remove rig releases, records each outcome and forgets the record (#5124) =="
WR="$SANDBOX/ctrl5124"
mkdir -p "$WR/bin"
cat >"$WR/bin/curl" <<'EOS'
#!/usr/bin/env bash
cat >/dev/null
out="" url="" method=GET
while [ $# -gt 0 ]; do
    case "$1" in
    -o) out="$2"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    --data | --config | --max-time | --max-filesize | --resolve | -w) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
    esac
done
printf '%s %s\n' "$method" "$url" >>"$WR_DIR/calls"
[[ "$WR_MODE" != unreachable* ]] || exit 7
code=404 body='{}'
case "$url" in
*:8080/1/summary) code=200; [ ! -e "$WR_DIR/released" ] || code=401 ;;
*/update/status)
    [ "$WR_MODE" != updating ] || { code=200 body='{"status":"started","age_seconds":5}'; }
    [ "$WR_MODE" != rebooting ] || { code=200 body='{"status":"applied","update":{"state":"pending"}}'; }
    [ "$WR_MODE" != limited ] || code=429
    [ "$WR_MODE" != broken ] || code=500
    [ "$WR_MODE" != slow-status ] || code=000
    [ "$WR_MODE" != garbled ] || { code=200 body='<html>'; } ;;
*/status\?change_id=1111111111111111)
    code=200 body='{"change_id":"1111111111111111","status":"pending"}'
    [ "$WR_MODE" != superseded-queued ] || body='{"change_id":"1111111111111111","status":"superseded"}'
    [ "$WR_MODE" != stale-queued ] || body='{"change_id":"2222222222222222","status":"applied"}' ;;
*/status\?change_id=*)
    case "$WR_MODE" in
    release-failed) code=200 body='{"change_id":"0123456789abcdef","status":"failed"}' ;;
    applied) code=200 body='{"change_id":"0123456789abcdef","status":"applied"}' ;;
    *) code=000 ;;
    esac ;;
*/status) [ "$WR_MODE" != upgrading ] || { code=200 body='{"status":"started"}'; } ;;
*/release)
    case "$WR_MODE" in
    old-rig) ;;
    refused) code=403 ;;
    *)
        code=202 body='{"change_id":"0123456789abcdef"}'
        case "$WR_MODE" in
        release-failed | unconfirmed | applied) ;;
        edited)
            jq '.workers.list[0].label = "edited"' "$WR_DIR/config.json" >"$WR_DIR/edit.json"
            mv "$WR_DIR/edit.json" "$WR_DIR/config.json" ;;
        *) touch "$WR_DIR/released" ;;
        esac ;;
    esac ;;
esac
[ -z "$out" ] || printf '%s' "$body" >"$out"
printf '%s' "$code"
[ "$code" != 000 ] || exit 7
EOS
chmod +x "$WR/bin/curl"

wr_run() {
    WR_CASE="$WR/$1"
    WR_ID="aaaaaaaa-5124-4124-9124-aaaaaaaaaaaa"
    mkdir -p "$WR_CASE/staged" "$WR_CASE/results" "$WR_CASE/audit"
    jq -n --argjson d "${3:-{\"name\":\"rig1\",\"host\":\"10.0.0.9\",\"token\":\"tok-rig1\"\}}" \
        '{workers:{list:[$d,{name:"rig2",host:"10.0.0.8",token:"tok-rig2"}]}}' >"$WR_CASE/config.json"
    [[ "$1" != *-queued ]] ||
        printf '{"status":"accepted","worker":"rig1","version":"v1.20.0","change_id":"%s"}' \
            "$([ "$1" = unnamed-queued ] || printf 1111111111111111)" >"$WR_CASE/results/prior.json"
    jq -n --arg i "$WR_ID" --argjson x "${2:-{\}}" '{id:$i,action:"worker-remove",actor:"admin",worker:"rig1"} + $x' >"$WR_CASE/req.json"
    (
        export PATH="$WR/bin:$PATH" WR_MODE="$1" WR_DIR="$WR_CASE"
        CONTROL_WA_BUDGET="${WR_BUDGET:-1}" CONTROL_WR_POLL_CAP=3 PITHEAD_CONFIG_FILE="$WR_CASE/config.json" \
            run_sourced_e "$SANDBOX" control_process_request "$WR_CASE/req.json" "$WR_CASE" >/dev/null 2>&1
    )
}
wr_result() { jq -r "$1" "$WR_CASE/results/$WR_ID.json" 2>/dev/null; }
wr_names() { jq -r '[.workers.list[].name] | join(",")' "$WR_CASE/config.json"; }
wr_audit() { jq -r 'select(.action | startswith("remove-") or . == "worker-remove") | .action + "=" + .status' "$WR_CASE/audit/control.log" | tr '\n' ' '; }
wr_audit_rigs() { jq -r '.keys' "$WR_CASE/audit/control.log" | sort -u | tr '\n' ' '; }
wr_removed() {
    wr_run "$1" "${4:-}" "${5:-}"
    assert_eq "$1: outcome returned to the caller" "$(wr_result '[.status,.release,.log_pull,(.revoked|tostring)]|join("|")')" \
        "$3|$2|not available|$([ "$3" = removed ] && echo true || echo false)"
    assert_eq "$1: record forgotten, other rigs kept" "$(wr_names)" "rig2"
    assert_eq "$1: one audit entry per outcome" "$(wr_audit)" \
        "worker-remove=started remove-log-pull=not-available remove-release=$2 remove-forget=forgotten worker-remove=$3 "
    assert_eq "$1: every audit entry names the rig" "$(wr_audit_rigs)" "rig1 "
    assert_not_contains "$1: no token in result or audit" "$(cat "$WR_CASE/results/$WR_ID.json" "$WR_CASE/audit/control.log")" "tok-rig"
}
wr_removed success released removed
assert_contains "success: the release endpoint was called" "$(cat "$WR_CASE/calls")" "POST http://10.0.0.9:8082/release"
wr_removed old-rig unsupported removed-not-revoked
wr_removed unreachable unreachable removed-not-revoked
wr_removed refused refused removed-not-revoked
wr_removed release-failed failed removed-not-revoked
wr_removed unconfirmed unconfirmed removed-not-revoked
wr_removed slow-status unreachable removed-not-revoked
assert_not_contains "slow-status: release never sent when the update state is unread" "$(cat "$WR_CASE/calls")" "/release"
wr_removed applied released removed
wr_removed superseded-queued released removed
wr_removed unresolved-name unreachable removed-not-revoked '' '{"name":"rig1","host":"rig1.invalid","token":"tok-rig1"}'
wr_removed local-address not-attempted removed-not-revoked '' '{"name":"rig1","host":"127.0.0.1","token":"tok-rig1"}'
wr_removed cloned released-one-copy removed-not-revoked '{"duplicate_identity":true}'
wr_removed tokenless not-attempted removed-not-revoked '' '{"name":"rig1","host":"10.0.0.9"}'

for wr_mode in updating rebooting upgrading upgrading-queued unreachable-queued stale-queued unnamed-queued limited broken garbled; do
    wr_run "$wr_mode"
    assert_eq "$wr_mode: removal refused" "$(wr_result '.status')" "rejected"
    assert_eq "$wr_mode: record kept" "$(wr_names)" "rig1,rig2"
    assert_not_contains "$wr_mode: release never called" "$(cat "$WR_CASE/calls")" "/release"
done

for wr_entry in '{"name":"rig1","host":"rig1.invalid","token":"tok-rig1"}' '{"name":"rig1","host":"10.0.0.9"}'; do
    wr_run undialled-queued '' "$wr_entry"
    assert_eq "queued upgrade, rig not dialled ($wr_entry): removal refused" "$(wr_result '.status')" "rejected"
    assert_eq "queued upgrade, rig not dialled ($wr_entry): record kept" "$(wr_names)" "rig1,rig2"
done

wr_run edited
assert_eq "edited: a record that could not be forgotten is a failure" "$(wr_result '.status')" "failed"
assert_eq "edited: record kept" "$(wr_names)" "rig1,rig2"
assert_contains "edited: the failed forget is audited" "$(wr_audit)" "remove-forget=failed worker-remove=failed"

if command -v flock >/dev/null 2>&1; then
    : >"$WR/lock"
    exec 8>>"$WR/lock"
    flock -n 8
    PITHEAD_LOCK_FILE="$WR/lock" PITHEAD_LOCK_TIMEOUT=1 wr_run locked
    exec 8>&-
    assert_eq "locked: removal fails while another operation holds the lock" "$(wr_result '.status')" "failed"
    assert_eq "locked: record kept" "$(wr_names)" "rig1,rig2"
    assert_eq "locked: no rig dialled" "$(cat "$WR_CASE/calls" 2>/dev/null)" ""
fi

WR_BUDGET=0 wr_run over-budget
assert_eq "over-budget: removal refused" "$(wr_result '.status')" "rejected"
assert_eq "over-budget: record kept" "$(wr_names)" "rig1,rig2"
assert_eq "over-budget: no rig dialled" "$(cat "$WR_CASE/calls" 2>/dev/null)" ""

assert_eq "the temporary config copy is ignored by git" \
    "$(git -C "$HERE/../.." check-ignore --no-index config.json.remove.AbCdEf0123)" "config.json.remove.AbCdEf0123"

wr_run long-name "$(jq -n '{worker:("x" * 4000)}')"
assert_eq "long-name: removal refused" "$(wr_result '.status')" "rejected"
assert_eq "long-name: the audit entry is bounded" "$(jq -r '.keys | length' "$WR_CASE/audit/control.log" | sort -u | tr '\n' ' ')" "128 "

wr_run no-record '{"worker":"ghost"}'
assert_eq "no-record: removal refused" "$(wr_result '.status')" "rejected"
assert_eq "no-record: config untouched" "$(wr_names)" "rig1,rig2"

wr_run twins '' '{"name":"rig2","host":"10.0.0.7","token":"tok-twin"}'
printf '%s' '{"id":"aaaaaaaa-5124-4124-9124-aaaaaaaaaaaa","action":"worker-remove","actor":"admin","worker":"rig2"}' >"$WR_CASE/req.json"
: >"$WR_CASE/calls"
(
    export PATH="$WR/bin:$PATH" WR_MODE=success WR_DIR="$WR_CASE"
    CONTROL_WA_BUDGET=1 PITHEAD_CONFIG_FILE="$WR_CASE/config.json" \
        run_sourced_e "$SANDBOX" control_process_request "$WR_CASE/req.json" "$WR_CASE" >/dev/null 2>&1
)
assert_eq "twins: a name with two records is refused" "$(wr_result '.status')" "rejected"
assert_eq "twins: both records kept" "$(wr_names)" "rig2,rig2"
assert_eq "twins: no rig dialled" "$(cat "$WR_CASE/calls")" ""
