import os
import shutil
import subprocess
import tempfile
from pathlib import Path

import yaml

BASH = shutil.which("bash")
GIT = shutil.which("git")

ROOT = Path(__file__).resolve().parents[2]
FAILED = []


def check(label, got, want):
    if got == want:
        print(f"ok: {label}")
    else:
        print(f"FAIL: {label} (got {got!r}, want {want!r})")
        FAILED.append(label)


def step(workflow, job, name):
    doc = yaml.safe_load((ROOT / ".github/workflows" / workflow).read_text())
    for s in doc["jobs"][job]["steps"]:
        if s.get("name") == name:
            return s
    raise SystemExit(f"no step {name!r} in {workflow} {job}")


def workspace():
    ws = Path(tempfile.mkdtemp())
    shutil.copytree(ROOT / "scripts/watch", ws / "scripts/watch")
    (ws / "bin").mkdir()
    (ws / "runner").mkdir()
    return ws


def fake_gh(ws, script):
    gh = ws / "bin/gh"
    gh.write_text('#!/usr/bin/env bash\necho "gh $*" >>"$GH_LOG"\n' + script)
    gh.chmod(0o755)


def run(ws, s, env=None):
    out = ws / "github_output"
    out.write_text("")
    body = ws / "step.sh"
    body.write_text(s["run"])
    e = dict(os.environ)
    e.update(
        PATH=f"{ws / 'bin'}:{e['PATH']}",
        GITHUB_OUTPUT=str(out),
        RUNNER_TEMP=str(ws / "runner"),
        GH_LOG=str(ws / "gh.log"),
        GITHUB_REPOSITORY="o/r",
    )
    e.update(env or {})
    p = subprocess.run([BASH, "-e", str(body)], cwd=ws, env=e, capture_output=True, text=True)  # noqa: S603
    log = (ws / "gh.log").read_text() if (ws / "gh.log").exists() else ""
    return p.returncode, out.read_text(), log


ISSUES = (
    'case "$1 $2" in\n'
    '"api --paginate") printf \'%s\' "${GH_LIST:-[]}" | jq -r \'.[] | "\\(.number)\\t\\(.title)\\t\\(.user.login)"\' ;;\n'
    '"issue view") echo "" ;;\n'
    '"issue edit") [ "$3" != "${GH_REFUSE:-none}" ] || exit 1 ;;\n'
    "esac\n"
)
