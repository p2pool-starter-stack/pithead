#!/usr/bin/env python3
import argparse
import fnmatch
import json
import re
import subprocess
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("proof-manifest.py needs PyYAML (python3-yaml)")

ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "tests" / "proof-manifest.json"
VERSION = 1
FILE_RE = re.compile(r"(?<![\w./$-])((?:\./)?[A-Za-z0-9_][\w./*-]*\.(?:sh|py|mjs))\b")
DIR_RE = re.compile(r"(?<![\w./$-])((?:tests|dashboard/tests|scripts)/[\w./-]*[\w-])(?![\w./*-])")
MAKE_RE = re.compile(r"\bmake\s+((?:-s\s+)?[a-z][\w-]*(?:\s+[a-z][\w-]*)*)")
NOT_RUN = re.compile(r"(?:[^\s()|]+(?:\s*\|\s*[^\s()|]+)*\))?").fullmatch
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


def tracked_files():
    command = ["git", "-C", str(ROOT), "ls-files", "-z"]  # noqa: S607
    out = subprocess.run(command, check=True, capture_output=True, text=True).stdout  # noqa: S603
    return sorted(name for name in out.split("\0") if name and (ROOT / name).is_file())


TRACKED = tracked_files()
TRACKED_SET = set(TRACKED)
CACHE = {}


def cached(key, compute):
    if key not in CACHE:
        CACHE[key] = compute()
    return CACHE[key]


def read(path):
    return cached(("read", path), lambda: (ROOT / path).read_text())


def is_helper_free(path):
    parts = Path(path).parts
    return not (Path(path).name.startswith("lib") or "lib" in parts or "fixtures" in parts)


def is_test_file(path):
    name = Path(path).name
    parts = Path(path).parts
    if name.startswith("lib") or "lib" in parts or "fixtures" in parts or "node_modules" in parts:
        return False
    if path.startswith("scripts/") and not name.startswith(("test", "selftest", "prove")):
        return False
    return path.endswith(TEST_SUFFIXES)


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


def expand_token(token, self_testing=False):
    token = token.removeprefix("./")
    if "*" in token:
        return [p for p in TRACKED if fnmatch.fnmatchcase(p, token) and is_test_file(p)]
    if token in TRACKED_SET and (
        is_test_file(token)
        or (self_testing and token.startswith("scripts/") and is_helper_free(token))
    ):
        return [token]
    return []


def files_under(directory):
    found = []
    for path in TRACKED:
        if not path.startswith(directory + "/") or not is_test_file(path):
            continue
        name = Path(path).name
        if name.startswith("test_") and name.endswith(".py"):
            found.append(path)
        elif name.endswith((".test.mjs", ".spec.mjs", ".spec.ts", ".spec.js")):
            found.append(path)
        elif name.startswith(("test-", "test_", "selftest")) and name.endswith(".sh"):
            found.append(path)
    return found


def files_in_command(command, directories=True):
    found = []
    self_testing = "--self-test" in command or "--check" in command
    for token in FILE_RE.findall(command):
        found.extend(expand_token(token, self_testing))
    if directories:
        for token in DIR_RE.findall(command):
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


def stack_blocks():
    text = (ROOT / "tests/stack/run.sh").read_text()
    blocks = {}
    for number, body in re.findall(r"^if in_block (\d+); then\n(.*?)^fi$", text, re.M | re.S):
        names = re.findall(r'(?:source|bash) "\$HERE/([\w./-]+\.sh)"', body)
        blocks[number] = sorted(
            {f"tests/stack/{n}" for n in names if f"tests/stack/{n}" in TRACKED_SET}
        )
    return blocks


FUNCTION_RE = re.compile(r"^(?:function\s+)?([A-Za-z_]\w*)\s*\(\)", re.M)


def script_closure(start, prefix, depth=None):
    return cached(("closure", start, prefix, depth), lambda: walk_names(start, prefix, depth))


def name_index(prefix):
    names = {}
    for path in TRACKED:
        if path.startswith(prefix) and path.endswith((".sh", ".py")):
            names.setdefault(Path(path).name, []).append(path)
    return names


SCRIPT_RE = re.compile(r"((?:\$\{?\w+\}?)?[\w./-]*[\w-]\.(?:sh|py))\b")


def resolve(token, names):
    bare = re.sub(r"^\$\{?\w+\}?", "", token)
    tail = re.sub(r"^(\.{0,2}/)+", "", bare)
    name = Path(tail).name
    if name.startswith("selftest"):
        return []
    if "/" not in tail:
        return names.get(name, [])
    found = [p for p in names.get(name, []) if ("/" + p).endswith("/" + tail.lstrip("/"))]
    return found or (names.get(name, []) if bare == token and token.startswith("/") else [])


def walk_names(start, prefix, depth):
    names = cached(("names", prefix), lambda: name_index(prefix))
    seen = []
    queue = [start]
    while queue:
        path = queue.pop()
        if path in seen:
            continue
        seen.append(path)
        if depth == 1 and path != start:
            continue
        for line in read(path).splitlines():
            if line.lstrip().startswith("#"):
                continue
            for token in re.findall(SCRIPT_RE, line):
                queue.extend(resolve(token, names))
    return sorted(p for p in seen if p != start)


def calls_in(path):
    lines = [line for line in read(path).splitlines() if not FUNCTION_RE.match(line)]
    return cached(("calls", path), lambda: body_refs(lines)[0])


def harness_calls(start, closure):
    defined = set()
    for path in (p for p in closure if p.endswith(".sh")):
        defined.update(FUNCTION_RE.findall((ROOT / path).read_text()))
    return sorted(calls_in(start) & defined)


def body_refs(lines):
    words, names, sources = set(), set(), set()
    for line in lines:
        stripped = re.sub(r"(^|\s)#.*$", "", line.strip())
        words.update(re.findall(r"[A-Za-z_]\w*", stripped))
        found = re.findall(SCRIPT_RE, stripped)
        names.update(found)
        if re.match(r"(source|\.)\s", stripped):
            sources.update(found)
    return words, names, sources


def parse_functions(path):
    functions, top, current, body, heredoc = {}, [], None, [], None
    for line in [*read(path).splitlines(), "}"]:
        if heredoc is not None and not FUNCTION_RE.match(line):
            heredoc = None if line.strip() == heredoc else heredoc
            (body if current is not None else top).append(line)
            continue
        opened = re.search(r"<<-?\s*['\"]?([A-Za-z_]\w*)['\"]?", line.replace("<<<", ""))
        heredoc = opened.group(1) if opened else None
        match = FUNCTION_RE.match(line)
        closing = current is not None and line.rstrip() in ("}", ")")
        if current is not None and (match or closing):
            functions[current], current = body_refs(body), None
            if closing:
                continue
        if match and re.sub(r"\s#.*$", "", line).rstrip().endswith(("}", ")")):
            functions[match.group(1)] = body_refs([line[match.end() :]])
        elif match:
            current, body = match.group(1), [line[match.end() :]]
        elif current is not None:
            body.append(line)
        else:
            top.append(line)
    return functions, body_refs(top)


def function_graph(prefix):
    graph, tops = {}, {}
    for path in TRACKED:
        if path.startswith(prefix) and path.endswith(".sh") and "selftest" not in path:
            functions, tops[path] = parse_functions(path)
            for fn, refs in functions.items():
                graph.setdefault(fn, []).append((path, *refs))
    return graph, tops


def call_closure(start_fn, prefix):
    graph, tops = cached(("graph", prefix), lambda: function_graph(prefix))
    names = cached(("names", prefix), lambda: name_index(prefix))
    empty = (set(), set(), set())
    files, reached, scanned, queue = set(), set(), set(), [("fn", start_fn)]
    while queue:
        kind, item = queue.pop()
        if (kind == "fn" and item in reached) or (kind != "fn" and (kind, item) in scanned):
            continue
        if kind == "fn":
            reached.add(item)
            refs = [(path, words, named) for path, words, named, _ in graph.get(item, [])]
        else:
            scanned.add((kind, item))
            words, named, sourced = tops.get(item, empty)
            refs = [(item, words, named) if kind == "file" else (item, set(), sourced)]
        for path, words, named in refs:
            files.add(path)
            queue.append(("source", path))
            queue.extend(("fn", fn) for fn in words if fn in graph)
            for token in named:
                queue.extend(("file", t) for t in resolve(token, names))
    return sorted(files), sorted(reached)


def harness_record(start):
    prefix = str(Path(start).parent) + "/"
    closure = script_closure(start, prefix)
    return {
        "tests": closure,
        "sources": script_closure(start, prefix, depth=1),
        "calls": harness_calls(start, closure),
    }


def job_gate(workflow_file, workflow, job_id, job, targets):
    commands = []
    for step in job.get("steps") or []:
        if isinstance(step, dict) and "run" in step:
            commands.extend(c for c in map(str.strip, step["run"].split("\n")) if not NOT_RUN(c))
    make_names = []
    for command in commands:
        for group in MAKE_RE.findall(command):
            make_names.extend(group.replace("-s ", "").split())
    closure = make_closure(targets, make_names)
    tests, harnesses = [], {}
    for command in commands:
        direct = files_in_command(command, not command.startswith("make lint"))
        tests.extend(direct)
        for path in direct:
            if (
                path.endswith(".sh")
                and path.startswith("tests/")
                and len(Path(path).parts) > 2
                and path in FILE_RE.findall(command)
            ):
                record = harness_record(path)
                if record["tests"]:
                    harnesses[path] = record
                    tests.extend(record["tests"])
    for name in closure:
        for command in targets[name]["recipe"]:
            if not name.startswith("lint-") or "self" in command:
                tests.extend(files_in_command(command, not name.startswith("lint-")))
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
        "condition": job.get("if"),
        "platforms": sorted(runs_on) if isinstance(runs_on, list) else [runs_on],
        "matrix": matrix,
        "make_targets": sorted(set(closure)),
        "tests": sorted(set(tests)),
    }
    if harnesses:
        for key in ("calls", "sources"):
            gate[f"harness_{key}"] = {path: r[key] for path, r in sorted(harnesses.items())}
    gate.update(thresholds(all_commands))
    if any("tests/stack/run.sh" in c for c in commands):
        blocks = stack_blocks()
        gate["block_tests"] = blocks
        gate["tests"] = sorted(set(gate["tests"]) | {t for v in blocks.values() for t in v})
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
    branches = (
        on["pull_request"].get("branches") if isinstance(on.get("pull_request"), dict) else None
    )
    return sorted(on), paths, branches, "pull_request" in on


def ci_gates(targets):
    gates = []
    for name in (p for p in TRACKED if fnmatch.fnmatchcase(p, ".github/workflows/*.yml")):
        path = ROOT / name
        workflow = yaml.safe_load(path.read_text())
        events, paths, branches, on_pr = triggers_of(workflow)
        if not on_pr:
            continue
        for job_id, job in workflow["jobs"].items():
            gate = job_gate(path.name, workflow, job_id, job, targets)
            gate["events"] = events
            gate["pull_request_paths"] = paths
            gate["pull_request_branches"] = branches or "all"
            gates.append(gate)
    return gates


def kvm_phases():
    text = (ROOT / "tests/os/run.sh").read_text()
    functions = dict(re.findall(r"^([a-z0-9-]+)\) _run_phase [a-z0-9-]+ (phase_\w+)", text, re.M))
    all_body = text[text.index("\nall)") :].split(";;")[0]
    all_phases = re.findall(r"_run_phase ([a-z0-9-]+) ", all_body)
    defining = {}
    for path in TRACKED:
        if path.startswith("tests/os/phases/") and path.endswith(".sh"):
            for fn in re.findall(r"^(phase_\w+)\(\)", (ROOT / path).read_text(), re.M):
                defining[fn] = path
    match = re.search(r"--phase ([a-z0-9|-]+)\]", text)
    phases = []
    for name in match.group(1).split("|"):
        entry = {"phase": name, "tests": []}
        if name == "all":
            entry["runs"] = all_phases
        elif functions.get(name) in defining:
            entry["tests"], entry["calls"] = call_closure(functions[name], "tests/os/")
        phases.append(entry)
    return {
        "driver": "tests/os/run.sh",
        "driver_tests": [p for p in TRACKED if re.fullmatch(r"tests/os/selftest[^/]*\.sh", p)],
        "phases": phases,
    }


def e2e_modes():
    text = (ROOT / "tests/integration/e2e.sh").read_text()
    modes = {}
    for name, body in re.findall(r"^\s+(check|targeted|matrix)\) phases=(.+?)(?:;;)?$", text, re.M):
        flags = sorted(set(re.findall(r"--[a-z][a-z0-9-]*", body)))
        modes[name] = flags
    harness = harness_record("tests/integration/run.sh")
    borrowed = re.search(r'HARNESS_PHASE_ARGS:-\}" \] \|\| phases="\$phases([^"]*)"', text)
    return {
        "driver": "tests/integration/e2e.sh",
        "harness": "tests/integration/run.sh",
        "harness_tests": harness["tests"],
        "harness_calls": harness["calls"],
        "harness_sources": harness["sources"],
        "modes": modes,
        "borrowed_miner_flags": sorted(set(re.findall(r"--[a-z][a-z0-9-]*", borrowed.group(1))))
        if borrowed
        else [],
    }


def build():
    CACHE.clear()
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
