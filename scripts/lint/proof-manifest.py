#!/usr/bin/env python3
import argparse
import glob
import json
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "tests" / "proof-manifest.json"
VERSION = 1
FILE_RE = re.compile(r"(?<![\w./$-])((?:\./)?[A-Za-z0-9_][\w./*-]*\.(?:sh|py|mjs))\b")
DIR_RE = re.compile(r"(?<![\w./$-])((?:tests|dashboard/tests|scripts)/[\w./-]*[\w-])(?![\w./*-])")
MAKE_RE = re.compile(r"\bmake\s+((?:-s\s+)?[a-z][\w-]*(?:\s+[a-z][\w-]*)*)")
TEST_SUFFIXES = (".sh", ".py", ".mjs")
EXTRA_ROOTS = {
    "test-dashboard": ["dashboard/tests"],
    "test-frontend": ["dashboard/tests/frontend"],
    "test-browser": ["dashboard/tests/browser"],
}
UNKNOWN_CHANGE_POLICY = (
    "A change that no entry maps to, or that touches shared inputs (workflows, Makefile, "
    "tests/proof-manifest.json, lib/pithead, compose, build), keeps every gate in this "
    "manifest required."
)


def rel(path):
    return str(Path(path).relative_to(ROOT))


def load_makefile():
    targets = {}
    current = None
    for line in (ROOT / "Makefile").read_text().splitlines():
        match = re.match(r"^([a-z][\w-]*):([^=]*?)(?:\s+##.*)?$", line)
        if match and not line.startswith("\t"):
            current = match.group(1)
            targets[current] = {"deps": match.group(2).split(), "recipe": []}
        elif line.startswith("\t") and current:
            targets[current]["recipe"].append(line.strip())
        elif line.strip() and not line.startswith("#"):
            current = None
    return targets


def expand_token(token):
    token = token.removeprefix("./")
    if "*" in token:
        return sorted(rel(p) for p in glob.glob(str(ROOT / token)) if Path(p).is_file())
    path = ROOT / token
    if path.is_file():
        return [token]
    return []


def files_under(directory):
    base = ROOT / directory
    if not base.is_dir():
        return []
    found = []
    for path in sorted(base.rglob("*")):
        if not path.is_file() or "node_modules" in path.parts or "fixtures" in path.parts:
            continue
        name = path.name
        if name.startswith("test_") and name.endswith(".py"):
            found.append(rel(path))
        elif name.endswith((".test.mjs", ".spec.mjs", ".spec.ts", ".spec.js")):
            found.append(rel(path))
        elif name.startswith(("test-", "test_", "selftest")) and name.endswith(".sh"):
            found.append(rel(path))
    return found


def files_in_command(command):
    found = []
    for token in FILE_RE.findall(command):
        found.extend(expand_token(token))
    for token in DIR_RE.findall(command):
        if (ROOT / token).is_dir():
            found.extend(files_under(token))
    return found


def make_closure(targets, names, seen=None):
    seen = set() if seen is None else seen
    order = []
    for name in names:
        if name in seen or name not in targets:
            continue
        seen.add(name)
        order.append(name)
        for dep in targets[name]["deps"]:
            order.extend(make_closure(targets, [dep], seen))
        for command in targets[name]["recipe"]:
            for group in MAKE_RE.findall(command):
                order.extend(make_closure(targets, group.replace("-s ", "").split(), seen))
    return order


def thresholds(commands):
    found = {}
    text = "\n".join(commands)
    match = re.search(r"--cov-fail-under=(\d+)", text)
    if match:
        found["total_coverage_percent"] = int(match.group(1))
    if "make test-patch-coverage" in text:
        script = (ROOT / "scripts/lint/patch-coverage.sh").read_text()
        match = re.search(r"--fail-under=(\d+)", script)
        if match:
            found["changed_line_coverage_percent"] = int(match.group(1))
    return found


def matrix_of(job):
    matrix = (job.get("strategy") or {}).get("matrix") or {}
    return {k: v for k, v in matrix.items() if isinstance(v, list)}


def matrix_files(matrix):
    found = []
    for values in matrix.values():
        for value in values:
            if not isinstance(value, str):
                continue
            for candidate in (value, f"tests/stack/{value}"):
                found.extend(expand_token(candidate))
    return found


def job_gate(workflow_file, workflow, job_id, job, targets):
    commands = []
    for step in job.get("steps") or []:
        if isinstance(step, dict) and "run" in step:
            commands.extend(c.strip() for c in step["run"].splitlines() if c.strip())
    make_names = []
    for command in commands:
        for group in MAKE_RE.findall(command):
            make_names.extend(group.replace("-s ", "").split())
    closure = make_closure(targets, make_names)
    tests = []
    for command in commands:
        tests.extend(files_in_command(command))
    for name in closure:
        if name.startswith("lint-"):
            continue
        for command in targets[name]["recipe"]:
            tests.extend(files_in_command(command))
        for root in EXTRA_ROOTS.get(name, []):
            tests.extend(files_under(root))
    matrix = matrix_of(job)
    tests.extend(matrix_files(matrix))
    all_commands = commands + [c for n in closure for c in targets[n]["recipe"]]
    runs_on = job.get("runs-on")
    gate = {
        "id": f"{Path(workflow_file).stem}/{job_id}",
        "workflow": workflow_file,
        "job": job_id,
        "name": job.get("name", job_id),
        "platforms": sorted(runs_on) if isinstance(runs_on, list) else [runs_on],
        "matrix": matrix,
        "make_targets": sorted(set(closure)),
        "tests": sorted(set(tests)),
    }
    gate.update(thresholds(all_commands))
    return gate


def triggers_of(workflow):
    on = workflow.get(True, workflow.get("on")) or {}
    if isinstance(on, str):
        on = {on: None}
    if isinstance(on, list):
        on = {name: None for name in on}
    pull = on.get("pull_request", "absent") if "pull_request" in on else "absent"
    paths = (
        "all"
        if pull in (None, "absent") or not isinstance(pull, dict)
        else pull.get("paths", "all")
    )
    return sorted(on), paths, "pull_request" in on


def ci_gates(targets):
    gates = []
    for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
        workflow = yaml.safe_load(path.read_text())
        events, paths, on_pr = triggers_of(workflow)
        if not on_pr:
            continue
        for job_id, job in workflow["jobs"].items():
            gate = job_gate(path.name, workflow, job_id, job, targets)
            gate["events"] = events
            gate["pull_request_paths"] = paths
            gates.append(gate)
    return gates


def kvm_phases():
    text = (ROOT / "tests/os/run.sh").read_text()
    match = re.search(r"--phase ([a-z0-9|-]+)\]", text)
    phases = []
    for name in match.group(1).split("|"):
        entry = {"phase": name, "tests": []}
        for candidate in (f"tests/os/phases/{name}.sh",):
            if (ROOT / candidate).is_file():
                entry["tests"].append(candidate)
        phases.append(entry)
    return {
        "driver": "tests/os/run.sh",
        "driver_tests": sorted(rel(p) for p in (ROOT / "tests/os").glob("selftest*.sh")),
        "phases": phases,
    }


def e2e_modes():
    text = (ROOT / "tests/integration/e2e.sh").read_text()
    modes = {}
    for name, body in re.findall(r"^\s+(check|targeted|matrix)\) phases=(.+?)(?:;;)?$", text, re.M):
        flags = sorted(set(re.findall(r"--[a-z][a-z0-9-]*", body)))
        modes[name] = flags
    return {
        "driver": "tests/integration/e2e.sh",
        "harness": "tests/integration/run.sh",
        "modes": modes,
    }


def build():
    targets = load_makefile()
    return {
        "version": VERSION,
        "generated_by": "scripts/lint/proof-manifest.py",
        "unknown_change_policy": UNKNOWN_CHANGE_POLICY,
        "github_gates": ci_gates(targets),
        "bench_tiers": {"tier4-kvm": kvm_phases(), "tier4-e2e": e2e_modes()},
    }


def render(manifest):
    return json.dumps(manifest, indent=2, sort_keys=True) + "\n"


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    fresh = render(build())
    if args.check:
        current = MANIFEST.read_text() if MANIFEST.is_file() else ""
        if current != fresh:
            print(
                "tests/proof-manifest.json differs from a fresh generation; run "
                "`python3 scripts/lint/proof-manifest.py` and review the diff",
                file=sys.stderr,
            )
            return 1
        print("proof manifest is current")
        return 0
    MANIFEST.write_text(fresh)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
