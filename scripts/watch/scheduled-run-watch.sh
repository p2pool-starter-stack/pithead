#!/usr/bin/env bash
# Usage:
#   scripts/watch/scheduled-run-watch.sh <dir>    Render <dir>/cadence.json, runs.json and jobs.json; rc 1 if unchecked.
set -Eeuo pipefail

WATCH_ISSUE_TITLE="Scheduled CI run watch (weekly report)"

HISTORY_ROWS=6

usage() {
    sed -n '/^# Usage:/,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

list_schedules() {
    local file line cron
    for file in "$1"/*.yml "$1"/*.yaml; do
        [ -f "$file" ] || continue
        while IFS= read -r line; do
            cron="$(printf '%s\n' "$line" | sed -E "s/^[[:space:]]*- cron: [\"']([^\"']+)[\"'].*/\1/")"
            printf '%s\t%s\n' "$file" "$cron"
        done < <(awk '$0 == "  schedule:" { inside=1; next } inside && /^[^ ]/ { inside=0 } inside && /^    - cron:/ { print }' "$file")
    done
}

conclusion_cell() {
    case "$1" in
    success) printf 'ok' ;;
    "") printf '**UNCHECKED**' ;;
    *) printf '**%s**' "$1" ;;
    esac
}

render_cadence() {
    local file="$1/cadence.json" rows unchecked
    if [ ! -s "$file" ]; then
        printf '## Declared schedule cadence\n\nUNCHECKED: no declared-schedule history was collected.\n\n'
        return 1
    fi
    if jq -e '.workflows | group_by(.path) | any(length != 1)' "$file" >/dev/null 2>&1; then
        printf '## Declared schedule cadence\n\nUNCHECKED: a workflow declares more than one cron slot; Actions history does not identify which slot fired.\n\n'
        return 1
    fi
    rows="$(jq -c '
        def parts:
            if .cron | test("^[0-9]{1,2} \\* \\* \\* \\*$") then
                (.cron | split(" ") | {minute: (.[0] | tonumber), period: 3600, kind: "hourly"})
            elif .cron | test("^[0-9]{1,2} [0-9]{1,2} \\* \\* [0-6]$") then
                (.cron | split(" ") | {minute: (.[0] | tonumber), hour: (.[1] | tonumber), weekday: (.[4] | tonumber), period: 604800, kind: "weekly"})
            elif .cron | test("^[0-9]{1,2} [0-9]{1,2} \\* \\* \\*$") then
                (.cron | split(" ") | {minute: (.[0] | tonumber), hour: (.[1] | tonumber), period: 86400, kind: "daily"})
            else null end;
        def slot($now; $p):
            if $p.kind == "hourly" then
                ((($now - ($p.minute * 60)) / 3600 | floor) * 3600) + ($p.minute * 60)
            else
                ((($now / 86400 | floor) * 86400) + ($p.hour * 3600) + ($p.minute * 60)
                 | if $p.kind == "weekly"
                   then . - (((((($now / 86400 | floor) + 4) % 7) - $p.weekday + 7) % 7) * 86400)
                   else . end)
                | if . > $now then . - $p.period else . end
            end;
        def interior_gap($runs; $p): reduce $runs[] as $after
            ({previous: null, gaps: []}; if .previous == null or $after.slot - .previous.slot <= $p.period then . + {previous: $after} else .previous as $before | . + {gaps: (.gaps + [range($before.slot + $p.period; $after.slot; $p.period) | {slot: ., before: $before, after: $after}]), previous: $after} end) | .gaps;
        (.checkedAt | fromdateiso8601) as $now
        | [.workflows[] | . as $w | ($w | parts) as $p
            | [.runs[]? | . + {epoch: (try (.createdAt | fromdateiso8601) catch null)} | select(.epoch != null)] as $valid
            | if $p == null or $p.minute > 59 or ($p.hour // 0) > 23 or (.runs | type) != "array"
                 or ($valid | length) != ($w.runs | length)
                 or ($valid | any((.databaseId | type) != "number" or (.url | type) != "string" or (.url | length) == 0))
                 or (.path | type) != "string" or (.path | length) == 0
                 or (.declaredAt | type) != "number" then
                {workflow: .path, cron: .cron, last: "unknown", state: {kind: "unchecked"}}
              else (slot($now; $p)) as $latest
                | (if ($w.totalCount | type) == "number" and $w.totalCount > ($valid | length) and ($valid | length) > 0 then ([$w.declaredAt, ($valid | map(.epoch) | min)] | max) else $w.declaredAt end) as $declared | (slot(($declared // $now); $p)) as $before_declared
                | (if $before_declared <= ($declared // $now) then $before_declared + $p.period else $before_declared end) as $first
                | ([$valid[] | . + {slot: slot(.epoch; $p)} | select(.slot >= $first)] | sort_by(.slot) | group_by(.slot) | map(last)) as $observed
                | ($observed | first) as $old | ($observed | last) as $new
                | ((if $old != null and $old.slot > $first then [range($first; $old.slot; $p.period) | {slot: ., before: null, after: $old}] else [] end) + interior_gap($observed; $p)) as $gaps
                | {workflow: .path, cron: .cron, last: ($new.createdAt // "none"), state:
                   (if .path == ".github/workflows/scheduled-run-watch.yml" then {kind: "external"}
                    elif ($gaps | length) > 0 then {kind: "missed", gaps: $gaps}
                    elif $new == null and $now >= ($first + $p.period) then {kind: "missed", gaps: [range($first; $latest; $p.period) | {slot: ., before: null, after: null}]}
                    elif $new == null and $now >= ($first + 43200) then {kind: "late"}
                    elif $new == null then {kind: "grace"}
                    elif $new.slot < ($latest - $p.period) then {kind: "missed", gaps: [range($new.slot + $p.period; $latest; $p.period) | {slot: ., before: $new, after: null}]}
                    elif $new.slot < $latest and $now >= ($latest + 43200) then {kind: "late"}
                    elif $new.slot < $latest then {kind: "grace"} else {kind: "ok"} end)}
              end]
    ' "$file" 2>/dev/null || true)"
    if [ -z "$rows" ] || [ "$rows" = "[]" ]; then
        printf '## Declared schedule cadence\n\nUNCHECKED: the declared-schedule history could not be parsed.\n\n'
        return 1
    fi
    printf '## Declared schedule cadence\n\n'
    printf '| Workflow | Cron | Last observed run | Cadence |\n|---|---|---|---|\n'
    printf '%s' "$rows" | jq -r '
        def bound($run; $empty): if $run == null then $empty else "[\($run.databaseId)](\($run.url))" end;
        def state: if .kind == "missed" then .gaps[] | "**MISSED** `\(.slot | todateiso8601)` between \(bound(.before; "the declaration boundary")) and \(bound(.after; "no observed run"))" elif .kind == "unchecked" then "**UNCHECKED**" elif .kind == "external" then "external stamp only" elif .kind == "late" then "LATE" elif .kind == "grace" then "within 12h grace" else "ok" end;
        .[] | "| `\(.workflow)` | `\(.cron)` | \(.last) | \(.state | state) |"'
    printf '\nMISSED means no run appeared for a full period after an expected slot. LATE is informational\n'
    printf 'after 12 hours; neither finding fails this report. UNCHECKED means the watch itself failed.\n\n'
    printf 'This scheduled watcher cannot announce its own absence or a GitHub-wide schedule shutdown.\n'
    printf 'The carried-forward successful-check stamp is the external observer signal for that gap.\n\n'
    unchecked="$(printf '%s' "$rows" | jq '[.[] | select(.state.kind == "unchecked")] | length')"
    [ "$unchecked" = 0 ]
}
render_report() {
    local dir="$1" runs newest id url created status conclusion rc=0

    printf 'Every workflow schedule declared on the default branch is compared with its run history.\n'
    printf 'The Monday run of `ci.yml` is also a CVE sweep — `build-images` scans a rebuild of this\n'
    printf 'branch (#833) — and `security-sweep.yml` scans the published digests daily (#1313). A scheduled run\n'
    printf 'has no pull request, so nothing draws anyone to its red tick. This issue is its reader\n'
    printf '(#1377); it is rewritten in place every day.\n\n'

    render_cadence "$dir" || rc=$?

    if [ ! -d "$dir" ] || [ ! -s "$dir/runs.json" ]; then
        printf 'UNCHECKED: no run history was collected, so this report cannot say whether the\n'
        printf 'scheduled sweep ran, passed, or failed. See the run log.\n'
        return 1
    fi

    runs="$(jq -c 'sort_by(.createdAt) | reverse' "$dir/runs.json" 2>/dev/null || true)"
    if [ -z "$runs" ] || [ "$runs" = "null" ] || [ "$(printf '%s' "$runs" | jq -r 'length')" = "0" ]; then
        printf 'UNCHECKED: the run history could not be parsed, or lists no scheduled run at all.\n'
        printf 'A watcher that cannot see the runs it watches has not checked anything.\n'
        return 1
    fi

    newest="$(printf '%s' "$runs" | jq -c '.[0]')"
    id="$(printf '%s' "$newest" | jq -r '.databaseId // empty')"
    url="$(printf '%s' "$newest" | jq -r '.url // empty')"
    created="$(printf '%s' "$newest" | jq -r '.createdAt // empty')"
    status="$(printf '%s' "$newest" | jq -r '.status // empty')"
    conclusion="$(printf '%s' "$newest" | jq -r '.conclusion // empty')"

    printf '## The most recent scheduled run\n\n'
    printf '| Run | Started | Result |\n|---|---|---|\n'
    printf '| [%s](%s) | %s | %s |\n\n' "$id" "$url" "$created" "$(conclusion_cell "$conclusion")"

    if [ "$status" != "completed" ]; then
        printf 'UNCHECKED: that run has not finished (`status: %s`), so nothing here says whether\n' "${status:-unknown}"
        printf 'the sweep passed. An unfinished run is not a passing one.\n\n'
        rc=1
    elif [ "$conclusion" = "success" ]; then
        printf 'The sweep completed and found nothing it had to report.\n\n'
    else
        render_failed_jobs "$dir" || rc=$?
    fi

    render_history "$runs"
    return "$rc"
}

render_failed_jobs() {
    local dir="$1" failed count
    if [ ! -s "$dir/jobs.json" ]; then
        printf 'UNCHECKED: the run failed, but its job list was not collected — this report cannot\n'
        printf 'name which job failed. See the run log.\n\n'
        return 1
    fi
    failed="$(jq -r '[.jobs[]? | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != null)]' "$dir/jobs.json" 2>/dev/null || true)"
    if [ -z "$failed" ] || [ "$failed" = "null" ]; then
        printf 'UNCHECKED: the run failed, but its job list could not be parsed.\n\n'
        return 1
    fi
    count="$(printf '%s' "$failed" | jq -r 'length')"
    if [ "$count" = "0" ]; then
        printf 'UNCHECKED: the run failed, but no failing job could be identified in its job list.\n'
        printf 'The failure is real — something outside the jobs, or a job list read too early.\n\n'
        return 1
    fi
    printf '## Jobs that did not pass\n\n'
    printf '| Job | Result |\n|---|---|\n'
    printf '%s' "$failed" | jq -r '.[] | "| `\(.name)` | \(.conclusion) |"'
    printf '\n'
    return 0
}

render_history() {
    printf '## Recent scheduled runs\n\n'
    printf '| Run | Started | Result |\n|---|---|---|\n'
    printf '%s' "$1" | jq -r --argjson n "$HISTORY_ROWS" \
        '.[:$n][] | "| [\(.databaseId)](\(.url)) | \(.createdAt) | \(if .conclusion == "success" then "ok" elif .conclusion == null or .conclusion == "" then "**UNCHECKED**" else "**" + .conclusion + "**" end) |"'
    printf '\n'
}

if [ "${1:-}" = "--title" ]; then
    printf '%s\n' "$WATCH_ISSUE_TITLE"
    exit 0
fi

if [ "${1:-}" = "--schedules" ] && [ $# -eq 2 ]; then
    list_schedules "$2"
    exit 0
fi

if [ "${1:-}" = "--self-test" ]; then
    st_fail=0
    st() { # <label> <got> <want>
        if [ "$2" = "$3" ]; then
            echo "  self-test ok: $1"
        else
            echo "  self-test FAIL: $1 (got [$2], want [$3])"
            st_fail=1
        fi
    }

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    runs_fixture() {
        local dir="$1" i=0 c
        shift
        mkdir -p "$dir"
        cadence_fixture "$dir"
        for c in "$@"; do
            printf '{"databaseId":%d,"url":"https://x/%d","createdAt":"2026-08-%02dT05:00:00Z","status":"completed","conclusion":"%s"}\n' \
                $((100 + i)) $((100 + i)) $((28 - i)) "$c"
            i=$((i + 1))
        done | jq -s '.' >"$dir/runs.json"
    }
    jobs_fixture() { # <dir> <name:conclusion>...
        local dir="$1" spec
        shift
        for spec in "$@"; do
            printf '{"name":"%s","conclusion":"%s"}\n' "${spec%%:*}" "${spec##*:}"
        done | jq -s '{jobs: .}' >"$dir/jobs.json"
    }
    cadence_fixture() { # <dir> [checked-at] [cron] [runs-json]
        local dir="$1" checked="${2:-2026-09-14T08:00:00Z}" cron="${3:-0 5 * * 1}"
        local runs="${4:-}"
        [ -n "$runs" ] || runs='[{"createdAt":"2026-09-14T06:00:00Z"}]'
        mkdir -p "$dir"
        jq -n --arg checkedAt "$checked" --arg cron "$cron" --argjson runs "$runs" \
            '{checkedAt: $checkedAt, workflows: [{path: ".github/workflows/ci.yml", cron: $cron, declaredAt: ("2026-08-01T00:00:00Z" | fromdateiso8601), runs: ($runs | to_entries | map(.value + {databaseId: (.value.databaseId // .key), url: (.value.url // "https://x/\(.key)")}))}]}' >"$dir/cadence.json"
    }
    workflows="$tmp/workflows"
    mkdir -p "$workflows"
    printf 'on:\n  schedule:\n    - cron: "0 5 * * 1"\njobs: {}\n' >"$workflows/a.yml"
    printf 'on:\n  push:\njobs: {}\n' >"$workflows/b.yml"
    printf 'on:\n  schedule:\n    - cron: "30 6 * * 1" # comment\njobs: {}\n' >"$workflows/c.yaml"
    out="$(list_schedules "$workflows")"
    st "every workflow carrying schedule is enumerated" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "2"
    st "an unscheduled workflow is omitted" "$(printf '%s\n' "$out" | grep -cF 'b.yml')" "0"
    st "cron comments and .yaml workflows are handled" "$(printf '%s\n' "$out" | grep -cF $'c.yaml\t30 6 * * 1')" "1"
    ok="$tmp/ok"
    runs_fixture "$ok" success success success success success success success success
    out="$(render_report "$ok")" && rc=0 || rc=$?
    hist() { printf '%s' "$1" | sed -n '/## Recent scheduled runs/,$p' | grep -c '^| \['; }
    st "a passing newest run exits 0" "$rc" "0"
    st "a passing run says so" "$(printf '%s' "$out" | grep -c 'found nothing it had to report')" "1"
    st "the history table is capped at HISTORY_ROWS" "$(hist "$out")" "$HISTORY_ROWS"
    st "a clean report names no failing job" "$(printf '%s' "$out" | grep -c 'did not pass')" "0"
    gap="$tmp/gap"
    cadence_fixture "$gap" "2026-09-04T04:40:00Z" "23 * * * *" '[]'
    jq '.workflows[0].declaredAt = ("2026-09-04T00:00:00Z" | fromdateiso8601)' "$gap/cadence.json" >"$gap/next" && mv "$gap/next" "$gap/cadence.json"
    out="$(render_cadence "$gap")" && rc=0 || rc=$?
    st "an actual elapsed hourly gap retains every missed slot" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "4"
    st "a missed run is a report finding, not a broken watcher" "$rc" "0"
    daily="$tmp/daily"
    cadence_fixture "$daily" "2026-09-14T08:00:00Z" "17 5 * * *" '[{"databaseId":940,"url":"https://x/940","createdAt":"2026-09-14T05:17:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-14T02:00:00Z" | fromdateiso8601)' "$daily/cadence.json" >"$daily/next" && mv "$daily/next" "$daily/cadence.json"
    out="$(render_cadence "$daily")" && rc=0 || rc=$?
    st "a daily schedule classifies its slot as ok" "$(printf '%s' "$out" | grep -cF '| ok |')" "1"
    st "a daily schedule is never reported unchecked" "$(printf '%s' "$out" | grep -cF '**UNCHECKED**')" "0"
    st "a daily run on its slot exits 0" "$rc" "0"
    daily_late="$tmp/daily-late"
    cadence_fixture "$daily_late" "2026-09-14T18:00:00Z" "17 5 * * *" '[{"databaseId":939,"url":"https://x/939","createdAt":"2026-09-13T05:17:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-13T02:00:00Z" | fromdateiso8601)' "$daily_late/cadence.json" >"$daily_late/next" && mv "$daily_late/next" "$daily_late/cadence.json"
    out="$(render_cadence "$daily_late")"
    st "a daily run absent twelve hours after its slot is LATE" "$(printf '%s' "$out" | grep -cF '| LATE |')" "1"
    interior="$tmp/interior"
    cadence_fixture "$interior" "2026-09-21T08:00:00Z" "0 5 * * 1" '[{"databaseId":907,"url":"https://x/907","createdAt":"2026-09-07T07:00:00Z"},{"databaseId":921,"url":"https://x/921","createdAt":"2026-09-21T07:00:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-06T00:00:00Z" | fromdateiso8601)' "$interior/cadence.json" >"$interior/next" && mv "$interior/next" "$interior/cadence.json"
    out="$(render_cadence "$interior")"
    st "a recovered weekly run does not erase the missed interior slot" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "1"
    st "an interior gap names its slot and bounding runs" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-14T05:00:00Z` between [907](https://x/907) and [921](https://x/921)')" "1"
    interior_many="$tmp/interior-many"
    cadence_fixture "$interior_many" "2026-09-28T08:00:00Z" "0 5 * * 1" '[{"databaseId":907,"url":"https://x/907","createdAt":"2026-09-07T07:00:00Z"},{"databaseId":928,"url":"https://x/928","createdAt":"2026-09-28T07:00:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-06T00:00:00Z" | fromdateiso8601)' "$interior_many/cadence.json" >"$interior_many/next" && mv "$interior_many/next" "$interior_many/cadence.json"
    out="$(render_cadence "$interior_many")"
    st "an interior recovery retains every missed slot" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "2"
    st "an interior recovery names the later missed slot" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-21T05:00:00Z` between [907](https://x/907) and [928](https://x/928)')" "1"
    recovered="$tmp/recovered"
    cadence_fixture "$recovered" "2026-10-06T08:00:00Z" "0 5 * * 1" '[{"databaseId":929,"url":"https://x/929","createdAt":"2026-10-06T07:00:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-09T00:00:00Z" | fromdateiso8601)' "$recovered/cadence.json" >"$recovered/next" && mv "$recovered/next" "$recovered/cadence.json"
    out="$(render_cadence "$recovered")"
    st "a recovered first run retains every missed declaration-boundary slot" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "3"
    st "a declaration boundary names the first missed slot and run" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-14T05:00:00Z` between the declaration boundary and [929](https://x/929)')" "1"
    st "a declaration boundary includes later missed slots" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-21T05:00:00Z` between the declaration boundary and [929](https://x/929)')" "1"
    st "a declaration boundary includes the third missed slot" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-28T05:00:00Z` between the declaration boundary and [929](https://x/929)')" "1"
    jq '.workflows[0].declaredAt = ("2026-09-14T05:00:00Z" | fromdateiso8601)' "$recovered/cadence.json" >"$recovered/next" && mv "$recovered/next" "$recovered/cadence.json"
    out="$(render_cadence "$recovered")"
    st "a declaration exactly on a slot starts with the next slot" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-21T05:00:00Z` between the declaration boundary and [929](https://x/929)')" "1"
    st "a declaration exactly on a slot excludes that slot" "$(printf '%s' "$out" | grep -cF '2026-09-14T05:00:00Z')" "0"
    boundary_interior="$tmp/boundary-interior"
    cadence_fixture "$boundary_interior" "2026-10-05T08:00:00Z" "0 5 * * 1" '[{"databaseId":921,"url":"https://x/921","createdAt":"2026-09-21T07:00:00Z"},{"databaseId":1005,"url":"https://x/1005","createdAt":"2026-10-05T07:00:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-09T00:00:00Z" | fromdateiso8601)' "$boundary_interior/cadence.json" >"$boundary_interior/next" && mv "$boundary_interior/next" "$boundary_interior/cadence.json"
    out="$(render_cadence "$boundary_interior")"
    st "a recovered declaration boundary retains later interior gaps" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "2"
    st "a recovered declaration boundary names the later interior gap" "$(printf '%s' "$out" | grep -cF '**MISSED** `2026-09-28T05:00:00Z` between [921](https://x/921) and [1005](https://x/1005)')" "1"
    fresh="$tmp/fresh"
    cadence_fixture "$fresh" "2026-09-14T08:00:00Z" "0 5 * * 1" '[]'
    jq '.workflows[0].declaredAt = ("2026-09-11T00:00:00Z" | fromdateiso8601)' "$fresh/cadence.json" >"$fresh/next" && mv "$fresh/next" "$fresh/cadence.json"
    out="$(render_cadence "$fresh")"
    st "a new schedule gets its first full period of grace" "$(printf '%s' "$out" | grep -cF 'within 12h grace')" "1"
    jq '.workflows[0].path = ".github/workflows/scheduled-run-watch.yml"' "$fresh/cadence.json" >"$fresh/next" && mv "$fresh/next" "$fresh/cadence.json"
    out="$(render_cadence "$fresh")"
    st "the scheduled watcher does not claim to observe itself" "$(printf '%s' "$out" | grep -cF 'external stamp only')" "1"
    late="$tmp/late"
    cadence_fixture "$late" "2026-09-14T18:00:00Z" "0 5 * * 1" '[{"createdAt":"2026-09-07T06:00:00Z"}]'
    jq '.workflows[0].declaredAt = ("2026-09-06T00:00:00Z" | fromdateiso8601)' "$late/cadence.json" >"$late/next" && mv "$late/next" "$late/cadence.json"
    out="$(render_cadence "$late")" && rc=0 || rc=$?
    st "a run absent twelve hours after its slot is LATE" "$(printf '%s' "$out" | grep -c '| LATE |')" "1"
    st "late is informational" "$rc" "0"
    jq '.checkedAt = "2026-10-06T08:00:00Z"' "$late/cadence.json" >"$late/next" && mv "$late/next" "$late/cadence.json"
    out="$(render_cadence "$late")"
    st "a trailing gap retains every fully elapsed slot" "$(printf '%s' "$out" | grep -cF '**MISSED**')" "3"
    unknown="$tmp/unknown"
    cadence_fixture "$unknown"
    jq '.workflows[0].runs = null' "$unknown/cadence.json" >"$unknown/next" && mv "$unknown/next" "$unknown/cadence.json"
    out="$(render_cadence "$unknown")" && rc=0 || rc=$?
    st "unreadable history is UNCHECKED" "$(printf '%s' "$out" | grep -cF '**UNCHECKED**')" "1"
    st "unchecked history fails the watcher" "$rc" "1"
    cadence_fixture "$unknown" "2026-09-14T08:00:00Z" "0 5 * * 1" '[{"createdAt":"not-a-time"}]'
    out="$(render_cadence "$unknown")" && rc=0 || rc=$?
    st "a malformed run timestamp is UNCHECKED" "$rc" "1"
    cadence_fixture "$unknown" "2026-09-14T08:00:00Z" "0 5 * * 1"
    jq '.workflows[0].runs[0].databaseId = null' "$unknown/cadence.json" >"$unknown/next" && mv "$unknown/next" "$unknown/cadence.json"
    out="$(render_cadence "$unknown")" && rc=0 || rc=$?
    st "run evidence without an ID fails closed" "$rc" "1"
    cadence_fixture "$unknown" "2026-09-14T08:00:00Z" "0 5 * * 1"
    jq '.workflows[0].runs[0].url = null' "$unknown/cadence.json" >"$unknown/next" && mv "$unknown/next" "$unknown/cadence.json"
    out="$(render_cadence "$unknown")" && rc=0 || rc=$?
    st "run evidence without a URL fails closed" "$rc" "1"
    cadence_fixture "$unknown"
    jq '.workflows[0].path = null' "$unknown/cadence.json" >"$unknown/next" && mv "$unknown/next" "$unknown/cadence.json"
    out="$(render_cadence "$unknown")" && rc=0 || rc=$?
    st "a missing workflow path fails closed" "$rc" "1"
    short="$tmp/short"
    runs_fixture "$short" success success
    out="$(render_report "$short")" && rc=0 || rc=$?
    st "a history shorter than the cap prints only the runs it has" "$(hist "$out")" "2"
    red="$tmp/red"
    runs_fixture "$red" failure success success
    jobs_fixture "$red" "Build image (dashboard):failure" "Shell tests:success" "Lint:skipped"
    out="$(render_report "$red")" && rc=0 || rc=$?
    st "a FAILED newest run still exits 0 — it is a finding, not a broken watcher" "$rc" "0"
    st "the failing job is named" "$(printf '%s' "$out" | grep -cF 'Build image (dashboard)')" "1"
    st "a passing job is not listed as failing" "$(printf '%s' "$out" | grep -cF '| `Shell tests` |')" "0"
    st "a SKIPPED job is not listed as failing" "$(printf '%s' "$out" | grep -cF '| `Lint` |')" "0"
    st "the failed run is marked in both tables, identically" \
        "$(printf '%s' "$out" | grep -c '| \*\*failure\*\* |')" "2"
    miss="$tmp/missing"
    out="$(render_report "$miss")" && rc=0 || rc=$?
    st "a missing directory fails" "$rc" "1"
    st "a missing directory says both inputs are UNCHECKED" "$(printf '%s' "$out" | grep -c UNCHECKED)" "2"

    empty="$tmp/empty"
    mkdir -p "$empty"
    printf '[]\n' >"$empty/runs.json"
    out="$(render_report "$empty")" && rc=0 || rc=$?
    st "an empty run list fails" "$rc" "1"

    bad="$tmp/bad"
    mkdir -p "$bad"
    printf 'not json at all\n' >"$bad/runs.json"
    out="$(render_report "$bad")" && rc=0 || rc=$?
    st "an unparseable run list fails" "$rc" "1"

    running="$tmp/running"
    mkdir -p "$running"
    printf '[{"databaseId":1,"url":"https://x/1","createdAt":"2026-08-31T05:00:00Z","status":"in_progress","conclusion":null}]\n' >"$running/runs.json"
    out="$(render_report "$running")" && rc=0 || rc=$?
    st "an unfinished newest run fails rather than reading as passing" "$rc" "1"
    st "an unfinished run is not called a success" "$(printf '%s' "$out" | grep -c 'found nothing')" "0"

    nojobs="$tmp/nojobs"
    runs_fixture "$nojobs" failure success
    out="$(render_report "$nojobs")" && rc=0 || rc=$?
    st "a failed run with no jobs file fails" "$rc" "1"

    badjobs="$tmp/badjobs"
    runs_fixture "$badjobs" failure success
    printf 'nope\n' >"$badjobs/jobs.json"
    out="$(render_report "$badjobs")" && rc=0 || rc=$?
    st "a failed run with an unparseable jobs file fails" "$rc" "1"

    nofail="$tmp/nofail"
    runs_fixture "$nofail" failure success
    jobs_fixture "$nofail" "Shell tests:success"
    out="$(render_report "$nofail")" && rc=0 || rc=$?
    st "a failed run whose jobs all passed fails rather than reporting nothing" "$rc" "1"

    out="$(bash "${BASH_SOURCE[0]}" "$ok")" && rc=0 || rc=$?
    st "the clean path survives a real subprocess invocation" "$rc" "0"
    out="$(bash "${BASH_SOURCE[0]}" "$red")" && rc=0 || rc=$?
    st "a reported failure survives a real subprocess invocation, still 0" "$rc" "0"
    out="$(bash "${BASH_SOURCE[0]}" "$empty")" && rc=0 || rc=$?
    st "a refusal still exits 1 from a real subprocess" "$rc" "1"

    st "--title prints the constant and nothing else" \
        "$(bash "${BASH_SOURCE[0]}" --title)" "$WATCH_ISSUE_TITLE"

    [ "$st_fail" = 0 ] && echo "scheduled-run-watch self-test OK"
    exit "$st_fail"
fi

if [ $# -ne 1 ] || [ "${1:0:2}" = "--" ]; then
    usage >&2
    exit 2
fi

render_report "$1"
