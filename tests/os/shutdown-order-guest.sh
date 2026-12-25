#!/usr/bin/env bash
set -uo pipefail
STOP_UNIT=pithead-stack-stop.service

read_journal() {
    if [ -n "${PITHEAD_PREV_JOURNAL:-}" ]; then
        cat "$PITHEAD_PREV_JOURNAL"
    else
        journalctl -b -1 -o json --no-pager -q
    fi
}

verdict=$(read_journal | jq -rs --arg unit "$STOP_UNIT" '
    def text: if (.MESSAGE | type) == "string" then .MESSAGE else "" end;
    def unit: (.UNIT // .USER_UNIT // "");
    to_entries
    | map(.value + {i: .key})
    | . as $e
    | ([$e[] | select(
            ((.SYSLOG_IDENTIFIER // "") == "systemd-logind" and (text | test("^System is (rebooting|powering off|halting)")))
            or (unit == "multi-user.target" and (text | startswith("Stopped")))
        ) | .i] | first) as $start
    | ([$e[] | select(.i > $start and unit == $unit and (text | startswith("Stopped"))) | .i] | first) as $stopped
    | ([$e[] | select(.i > $start and (unit | test("^libpod-.*\\.scope$")) and (text | startswith("Stopping"))) | .i] | first) as $scope
    | ([$e[] | select(.i > $start and unit == $unit and (text | test("Stopping timed out|Failed with result .timeout"))) | .i] | first) as $timedout
    | [$e[] | select((.PODMAN_EVENT // "") == "restart" or (text | test(" container restart "))) | .i] as $restarts
    | if ($e | length) == 0 then "unreadable: the previous boot has no journal entries"
      elif $start == null then "unreadable: the previous boot journal has no shutdown start marker"
      elif ($restarts | map(select(. > $start)) | length) > 0 then
          "violation: podman restarted a container after the shutdown began (\($restarts | map(select(. > $start)) | length) restart event(s))"
      elif $timedout != null then "violation: \($unit) timed out while stopping the stack"
      elif $stopped == null then "violation: \($unit) never stopped before the shutdown ended"
      elif $scope != null and $scope < $stopped then "violation: systemd began stopping a container scope before \($unit) finished stopping"
      else "ok"
      end
' 2>&1) || verdict="unreadable: the previous boot journal could not be parsed"

case "$verdict" in
ok)
    printf 'shutdown-order: ok\n'
    exit 0
    ;;
violation:*)
    printf 'shutdown-order: %s\n' "$verdict"
    exit 1
    ;;
*)
    printf 'shutdown-order: %s\n' "$verdict"
    exit 2
    ;;
esac
