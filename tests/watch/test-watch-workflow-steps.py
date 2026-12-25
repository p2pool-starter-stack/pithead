#!/usr/bin/env python3
import json
import subprocess
import sys
from datetime import UTC, datetime

from workflow_steps import BASH, FAILED, ISSUES, check, fake_gh, run, step, workspace


def watch_render():
    ws = workspace()
    stub = ws / "scripts/watch/scheduled-run-watch.sh"
    stub.write_text(
        "echo '## Declared schedule cadence'\necho 'UNCHECKED: pin-watch history'\nexit 1\n"
    )
    rc, out, _ = run(
        ws, step("scheduled-run-watch.yml", "scheduled-run-watch", "Render the report")
    )
    check("the watch render step survives a failed render", rc, 0)
    check("the watch render step records the failure", out.strip(), "rc=1")
    check(
        "the watch render step keeps the partial report",
        "UNCHECKED" in (ws / "report.md").read_text(),
        True,
    )


def watch_alert():
    alert = step(
        "scheduled-run-watch.yml",
        "scheduled-run-watch",
        "Report red scheduled runs in a security issue",
    )
    check("the red-run alert runs whatever the earlier steps returned", alert.get("if"), "always()")
    ws = workspace()
    fake_gh(ws, ISSUES)
    (ws / "watch").mkdir()
    (ws / "watch/cadence.json").write_text(
        json.dumps(
            {
                "workflows": [
                    {"path": ".github/workflows/pin-watch.yml", "runs": None},
                    {
                        "path": ".github/workflows/lychee.yml",
                        "runs": [
                            {
                                "status": "completed",
                                "conclusion": "failure",
                                "createdAt": "2026-12-15T00:00:00Z",
                                "url": "u1",
                            }
                        ],
                    },
                ]
            }
        )
    )
    rc, _, log = run(ws, alert)
    check("a partial history still raises the red-run alert", rc, 0)
    check(
        "the alert opens its tracker",
        "issue create --title Security: a scheduled scan or watch run is red --label security"
        in log,
        True,
    )
    ws = workspace()
    fake_gh(ws, ISSUES)
    (ws / "watch").mkdir()
    (ws / "watch/cadence.json").write_text(
        json.dumps({"workflows": [{"path": ".github/workflows/a.yml", "runs": None}]})
    )
    rc, _, log = run(
        ws,
        alert,
        {
            "GH_LIST": json.dumps(
                [
                    {
                        "number": 9,
                        "title": "Security: a scheduled scan or watch run is red",
                        "user": {"login": "github-actions[bot]"},
                    }
                ]
            )
        },
    )
    check("an all-unreadable history fails the alert step", rc != 0, True)
    check(
        "an all-unreadable history leaves the tracker untouched",
        "issue close" in log or "issue edit" in log,
        False,
    )


def history(total, drop=None):
    ws = workspace()
    d = ws / "watch"
    d.mkdir()
    start = 1797744660
    runs = [
        {
            "databaseId": 5000 + i,
            "url": f"https://x/{5000 + i}",
            "status": "completed",
            "conclusion": "success",
            "createdAt": datetime.fromtimestamp(start - i * 86400, tz=UTC).strftime(
                "%Y-%m-%dT%H:%M:%SZ"
            ),
        }
        for i in range(100)
        if 5000 + i != drop
    ]
    (d / "cadence.json").write_text(
        json.dumps(
            {
                "checkedAt": "2026-12-20T08:00:00Z",
                "workflows": [
                    {
                        "path": ".github/workflows/x.yml",
                        "cron": "30 5 * * *",
                        "declaredAt": 1767225600,
                        "totalCount": total,
                        "runs": runs,
                    }
                ],
            }
        )
    )
    (d / "runs.json").write_text("[]")
    p = subprocess.run(  # noqa: S603
        [BASH, str(ws / "scripts/watch/scheduled-run-watch.sh"), str(d)],
        capture_output=True,
        text=True,
    )
    return [
        line
        for line in p.stdout.splitlines()
        if "x.yml" in line or line.startswith("**MISSED**") or "MISSED** `" in line
    ]


def history_truncation():
    rows = history(354)
    check(
        "a daily history truncated at 100 runs reads ok",
        rows,
        ["| `.github/workflows/x.yml` | `30 5 * * *` | 2026-12-20T05:31:00Z | ok |"],
    )
    check(
        "a complete history still reports the genuine initial gap",
        sum(r.count("**MISSED**") for r in history(100)),
        254,
    )
    gap = history(354, drop=5010)
    check(
        "a truncated history still reports a gap inside the fetched window",
        sum("**MISSED** `2026-12-10T05:30:00Z`" in r for r in gap),
        1,
    )


for case in [watch_render, watch_alert, history_truncation]:
    case()
sys.exit(1 if FAILED else 0)
