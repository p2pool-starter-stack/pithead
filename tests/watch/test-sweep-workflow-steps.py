#!/usr/bin/env python3
import json
import subprocess
import sys

from workflow_steps import FAILED, GIT, ISSUES, check, fake_gh, run, step, workspace


def shipped_render():
    ws = workspace()
    stub = ws / "scripts/watch/shipped-image-sweep-report.sh"
    stub.write_text(
        "[ \"$1\" != --title ] || { echo 'Shipped-image CVE sweep (weekly report)'; exit 0; }\n"
        "echo '| tor | **UNCHECKED** |'\nexit 1\n"
    )
    rc, out, _ = run(ws, step("security-sweep.yml", "sweep-shipped-report", "Render the report"))
    check("the shipped render step survives a missing leg", rc, 0)
    check("the shipped render step records the failure", out.strip(), "rc=1")
    check(
        "the shipped render step keeps the incomplete report",
        "UNCHECKED" in (ws / "report.md").read_text(),
        True,
    )
    fake_gh(ws, ISSUES)
    title = "Shipped-image CVE sweep (weekly report)"
    lst = [
        {"number": 3, "title": title, "user": {"login": "someone-else"}},
        {"number": 4, "title": title, "user": {"login": "github-actions[bot]"}},
    ]
    rc, _, log = run(
        ws,
        step("security-sweep.yml", "sweep-shipped-report", "Publish it to the tracking issue"),
        {"RC": "1", "GH_TOKEN": "x", "GH_LIST": json.dumps(lst)},
    )
    check("the incomplete shipped report is published", rc, 0)
    check("the shipped report edits the bot's tracker", "issue edit 4" in log, True)
    check(
        "the shipped report never touches another author's same-titled issue",
        "issue edit 3" in log or "issue view 3" in log,
        False,
    )
    edits = [line for line in log.splitlines() if line.startswith("gh issue edit 4")]
    check(
        "the shipped report never renames its tracker",
        [("--title" in line) for line in edits],
        [False],
    )


def ref_dir(ws, i, ref, zizmor):
    d = ws / "sweep" / f"sweep-ref-{i}"
    d.mkdir(parents=True)
    (d / "ref.txt").write_text(ref + "\n")
    (d / "osv.json").write_text(
        json.dumps(
            {
                "results": [
                    {
                        "packages": [
                            {
                                "package": {"name": "lodash", "version": "1"},
                                "vulnerabilities": [
                                    {
                                        "id": "GHSA-a",
                                        "database_specific": {"severity": "HIGH"},
                                        "affected": [{"ranges": [{"events": [{"fixed": "2"}]}]}],
                                    }
                                ],
                            }
                        ]
                    }
                ]
            }
        )
    )
    (d / "zizmor.json").write_text(zizmor)


def report_loop():
    ws = workspace()
    fake_gh(ws, ISSUES)
    good = json.dumps({"fingerprint": "f", "findings": []})
    ref_dir(ws, 0, "develop", "{}")
    ref_dir(ws, 1, "main", good)
    ref_dir(ws, 2, "develop-v9.9.9", good)
    lst = [
        {
            "number": 11,
            "title": "Security sweep: vulnerable dependencies or workflows on main",
            "user": {"login": "github-actions[bot]"},
        }
    ]
    rc, _, log = run(
        ws,
        step("security-sweep.yml", "report-ref", "Upsert one issue per swept ref"),
        {"GH_LIST": json.dumps(lst), "GH_REFUSE": "11", "GH_TOKEN": "x", "RUN_URL": "u"},
    )
    check("a malformed ref and a refused update fail the per-ref step", rc, 1)
    check("a malformed ref writes no issue", "on develop\n" in log or "on develop " in log, False)
    check("a refused update is attempted", "issue edit 11" in log, True)
    check(
        "a later ref is still reported",
        "issue create --title Security sweep: vulnerable dependencies or workflows on develop-v9.9.9"
        in log,
        True,
    )


def scan_inputs():
    ws = workspace()
    src = ws / "src"
    for f in [
        "dashboard/uv.lock",
        ".config/package-lock.json",
        "dashboard/tests/browser/package-lock.json",
        "os/rootfs/tools/compose/go.mod",
        "os/rootfs/tools/cosign/go.mod",
        "Cargo.lock",
    ]:
        (src / f).parent.mkdir(parents=True, exist_ok=True)
        (src / f).write_text("x\n")
    subprocess.run([GIT, "init", "-q", str(src)], check=True)  # noqa: S603
    subprocess.run([GIT, "-C", str(src), "add", "."], check=True)  # noqa: S603
    (src / "untracked").mkdir()
    (src / "untracked/go.mod").write_text("x\n")
    scanner = ws / "runner/osv-scanner"
    scanner.write_text(
        '#!/usr/bin/env bash\nprintf "%s\\n" "$@" >"$RUNNER_TEMP/args"\nwhile [ $# -gt 0 ]; do [ "$1" = --output-file ] && echo \'{"results":[]}\' >"$2"; shift; done\n'
    )
    scanner.chmod(0o755)
    rc, _, _ = run(
        ws,
        step("security-sweep.yml", "scan-ref", "Scan the lockfiles at this ref (osv-scanner)"),
        {"REF": "develop"},
    )
    args = (ws / "runner/args").read_text().split("\n")
    picked = sorted(args[i + 1] for i, a in enumerate(args) if a == "-L")
    check("the lockfile scan step succeeds", rc, 0)
    check(
        "the lockfile scan selects every tracked lockfile and go.mod",
        picked,
        [
            "src/.config/package-lock.json",
            "src/Cargo.lock",
            "src/dashboard/tests/browser/package-lock.json",
            "src/dashboard/uv.lock",
            "src/os/rootfs/tools/compose/go.mod",
            "src/os/rootfs/tools/cosign/go.mod",
        ],
    )


def built_modules():
    s = step(
        "security-sweep.yml",
        "scan-ref",
        "List the modules built into this ref's compose and cosign",
    )
    ws = workspace()
    rc, _, _ = run(ws, s)
    check("a ref without the build stage builds nothing", (rc, (ws / "built").exists()), (0, False))
    (ws / "src/os/rootfs").mkdir(parents=True)
    (ws / "src/os/rootfs/Dockerfile").write_text("FROM golang AS gobuild\n")
    docker = ws / "bin/docker"
    docker.write_text(
        '#!/usr/bin/env bash\n[ "$1" = run ] || exit 0\n'
        'printf "%s: go1.2.3\\n\\tpath\\tp\\n\\tmod\\tm\\t(devel)\\t\\n" "${@: -1}"\n'
        'printf "\\tdep\\ta.test/only-built\\tv1.0.0\\th1:x\\n\\tdep\\ta.test/old\\tv1.0.0\\n"\n'
        'printf "\\t=>\\ta.test/new\\tv2.0.0\\th1:y\\n\\tdep\\ta.test/forked\\tv1.0.0\\n\\t=>\\t./local\\t(devel)\\t\\n"\n'
        'printf "\\tbuild\\t-trimpath=true\\n"\n'
    )
    docker.chmod(0o755)
    rc, _, _ = run(ws, s)
    want = (
        "module built\n\ngo 1.2.3\n\nrequire a.test/only-built v1.0.0\nrequire a.test/new v2.0.0\n"
    )
    check("the build step succeeds", rc, 0)
    for tool in ["compose", "cosign"]:
        check(
            f"the {tool} list is the built graph, replacements applied",
            (ws / f"built/{tool}/go.mod").read_text(),
            want,
        )
    scanner = ws / "runner/osv-scanner"
    scanner.write_text(
        '#!/usr/bin/env bash\nprintf "%s\\n" "$@" >"$RUNNER_TEMP/args"\n'
        'while [ $# -gt 0 ]; do [ "$1" = --output-file ] && echo \'{}\' >"$2"; shift; done\n'
    )
    scanner.chmod(0o755)
    (ws / "src/uv.lock").write_text("x\n")
    subprocess.run([GIT, "-C", str(ws / "src"), "init", "-q"], check=True)  # noqa: S603
    subprocess.run([GIT, "-C", str(ws / "src"), "add", "."], check=True)  # noqa: S603
    run(
        ws,
        step("security-sweep.yml", "scan-ref", "Scan the lockfiles at this ref (osv-scanner)"),
        {"REF": "develop"},
    )
    args = (ws / "runner/args").read_text().split("\n")
    check(
        "a ref with the stage and no tools go.mod still has its built lists scanned",
        sorted(args[i + 1] for i, a in enumerate(args) if a == "-L"),
        ["built/compose/go.mod", "built/cosign/go.mod", "src/uv.lock"],
    )
    docker.write_text("#!/usr/bin/env bash\n")
    rc, _, _ = run(ws, s)
    check("a binary that lists no modules fails the step", rc, 1)


def audit_reduction():
    s = step("security-sweep.yml", "scan-ref", "Audit the workflows at this ref (zizmor, online)")
    prints = []
    for ident in ["template-injection", "excessive-permissions"]:
        ws = workspace()
        (ws / "out").mkdir()
        finding = [
            {
                "ident": ident,
                "desc": "secret text",
                "determinations": {"severity": "High"},
                "locations": [
                    {
                        "symbolic": {
                            "key": {"Local": {"given_path": "src/.github/workflows/a.yml"}}
                        },
                        "concrete": {"location": {"start_point": {"row": 6, "column": 2}}},
                    }
                ],
            }
        ]
        z = ws / "runner/zizmor"
        z.write_text("#!/usr/bin/env bash\ncat <<'J'\n" + json.dumps(finding) + "\nJ\n")
        z.chmod(0o755)
        rc, _, _ = run(ws, s, {"GH_TOKEN": "x"})
        out = (ws / "out/zizmor.json").read_text()
        check(f"the audit step succeeds ({ident})", rc, 0)
        check(
            f"the uploaded audit carries no identity or text ({ident})",
            any(x in out for x in [ident, "a.yml", "secret text"]),
            False,
        )
        doc = json.loads(out)
        check(
            f"the uploaded audit keeps the severity ({ident})",
            doc["findings"],
            [{"severity": "High"}],
        )
        prints.append(doc["fingerprint"])
    check(
        "a replaced finding of the same severity changes the fingerprint",
        prints[0] != prints[1],
        True,
    )


for case in [shipped_render, report_loop, scan_inputs, built_modules, audit_reduction]:
    case()
sys.exit(1 if FAILED else 0)
