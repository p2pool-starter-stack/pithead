import copy
import importlib.util
import json
import re
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
spec = importlib.util.spec_from_file_location("validate_gates", HERE / "validate-gates.py")
vg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vg)

schema = json.loads((HERE / "gates.schema.json").read_text())
shipped = json.loads((HERE / "gates.json").read_text())
failures = []


def expect(label, ok):
    print(f"{'ok  ' if ok else 'FAIL'} {label}")
    if not ok:
        failures.append(label)


def mutated(change):
    doc = copy.deepcopy(shipped)
    change(doc["gates"])
    return vg.validate(doc, schema)


expect("the shipped declaration validates", vg.validate(shipped, schema) == [])
expect(
    "the shipped declaration has no value outside the allowed fields",
    all(
        set(g) <= {"name", "suites", "phases", "timeout_minutes", "require_complete", "after"}
        for g in shipped["gates"]
    ),
)
expect(
    "the rig group requires complete phases",
    next(g for g in shipped["gates"] if g["name"] == "kvm-rig").get("require_complete") is True,
)
expect(
    "the e2e gate waits on the KVM groups it names",
    set(next(g for g in shipped["gates"] if g["name"] == "e2e")["after"])
    == {"kvm-boot", "kvm-rig", "kvm-fault", "kvm-image-upgrade", "kvm-stack", "kvm-realupgrade"},
)
expect(
    "every KVM group fits the 240-minute cap",
    all(g["timeout_minutes"] == 240 for g in shipped["gates"] if g["suites"] == ["tier4-kvm"]),
)

for key, value in (
    ("commit", "0" * 40),
    ("sha", "0" * 40),
    ("ref", "release/x"),
    ("status_context", "bench-ci/tier4"),
    ("status_gate", True),
    ("submitted_by", "x"),
):
    expect(
        f"a {key} field is refused", mutated(lambda g, k=key, v=value: g[0].__setitem__(k, v)) != []
    )
expect("a duplicate gate name is refused", mutated(lambda g: g.append(copy.deepcopy(g[0]))) != [])
expect(
    "an after naming an unknown gate is refused",
    mutated(lambda g: g[-1]["after"].append("kvm-missing")) != [],
)
expect(
    "a gate waiting on itself is refused",
    mutated(lambda g: g[0].__setitem__("after", ["kvm-boot"])) != [],
)
expect("an after cycle is refused", mutated(lambda g: g[0].__setitem__("after", ["e2e"])) != [])
expect("a KVM gate without phases is refused", mutated(lambda g: g[0].pop("phases")) != [])
expect(
    "a KVM gate without a timeout is refused",
    mutated(lambda g: g[0].pop("timeout_minutes")) != [],
)
expect(
    "an unknown suite is refused", mutated(lambda g: g[0].__setitem__("suites", ["tier1"])) != []
)
expect("a zero timeout is refused", mutated(lambda g: g[0].__setitem__("timeout_minutes", 0)) != [])
expect(
    "a boolean timeout is refused",
    mutated(lambda g: g[0].__setitem__("timeout_minutes", True)) != [],
)
expect("an empty phase list is refused", mutated(lambda g: g[0].__setitem__("phases", [])) != [])
expect(
    "a repeated phase is refused",
    mutated(lambda g: g[0].__setitem__("phases", ["boot", "boot"])) != [],
)
expect("a missing name is refused", mutated(lambda g: g[0].pop("name")) != [])
expect(
    "a string require_complete is refused",
    mutated(lambda g: g[0].__setitem__("require_complete", "yes")) != [],
)
expect(
    "a phase with a trailing newline is refused",
    mutated(lambda g: g[0].__setitem__("phases", ["boot\n"])) != [],
)
expect("an empty declaration is refused", vg.validate({"gates": []}, schema) != [])

doc = (ROOT / "docs/dev/releasing.md").read_text()
rows = set(re.findall(r"(?m)^\| `([a-z0-9-]+)` \|", doc))
names = {g["name"] for g in shipped["gates"]}
expect("the release doc table lists every declared gate name", names <= rows)
expect("the release doc links the declaration", "scripts/release/gates.json" in doc)
for token in ("status_gate", "submitted_by", "BENCH_CI_URL"):
    expect(
        f"the release doc carries no {token} request body",
        re.search(r"(?<![A-Za-z_])" + re.escape(token), doc) is None,
    )
expect("the release doc carries no /jobs request URL", "/jobs" not in doc)
expect(
    "the /jobs check catches a URL-variable form",
    "/jobs" in 'curl -X POST "$BENCH_CI_URL/jobs"',
)

tmp = Path(tempfile.mkdtemp())
bad = copy.deepcopy(shipped)
bad["gates"][0]["sha"] = "0" * 40
(tmp / "bad.json").write_text(json.dumps(bad))
expect("the validator exits 0 on the shipped declaration", vg.main(["validate-gates"]) == 0)
expect(
    "the validator exits 1 on a declaration with a forbidden field",
    vg.main(["validate-gates", str(tmp / "bad.json")]) == 1,
)
expect(
    "the validator exits 1 on a missing declaration",
    vg.main(["validate-gates", str(tmp / "missing.json")]) == 1,
)

sys.exit(1 if failures else 0)
