import importlib.util
import json
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "proof_manifest", ROOT / "scripts/lint/proof-manifest.py"
)
pm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pm)


def fail(message):
    print(f"FAIL: {message}", file=sys.stderr)
    sys.exit(1)


committed = json.loads((ROOT / "tests/proof-manifest.json").read_text())
if committed["version"] != pm.VERSION:
    fail("committed manifest version differs from the generator")
if pm.main(["--check"]) != 0:
    fail("committed manifest differs from a fresh generation")

gates = {g["id"]: g for g in committed["github_gates"]}
for required in (
    "ci/dashboard",
    "ci/frontend",
    "ci/compose",
    "shell/shell-block",
    "shell/shell-fragment",
    "browser/native-dialog",
    "integration-mini-stack/mini-stack",
):
    if required not in gates:
        fail(f"required gate {required} missing")
if gates["ci/dashboard"].get("total_coverage_percent") != 80:
    fail("total coverage threshold missing from ci/dashboard")
if gates["ci/dashboard"].get("changed_line_coverage_percent") != 90:
    fail("changed-line coverage threshold missing from ci/dashboard")
if gates["shell/shell-block"]["matrix"].get("block") != [1, 2, 3, 4, 5]:
    fail("five Shell blocks not recorded")
if len(gates["shell/shell-fragment"]["matrix"]["fragment"]) != 9:
    fail("nine prerequisite fragments not recorded")
if (
    "tests/integration/mini-stack/test-real-wallets.sh"
    not in gates["integration-mini-stack/mini-stack"]["tests"]
):
    fail("mini-stack real-wallet witness missing")
if sorted(gates["shell/shell-block"]["block_tests"]) != ["1", "2", "3", "4", "5"]:
    fail("per-block stack suites not recorded")
if "tests/stack/doctor/test-doctor.sh" not in gates["shell/shell-block"]["tests"]:
    fail("stack domain suite missing from the block gate")
if any(t.endswith(("/lib.sh", "build-pithead.sh")) for g in gates.values() for t in g["tests"]):
    fail("a helper is listed as a test")
if "--rigforge" not in committed["bench_tiers"]["tier4-e2e"]["borrowed_miner_flags"]:
    fail("borrowed-miner e2e flags missing")
if "tests/os/phases/pool-heal.sh" not in [
    t
    for p in committed["bench_tiers"]["tier4-kvm"]["phases"]
    if p["phase"] == "p2pool-heal"
    for t in p["tests"]
]:
    fail("p2pool-heal phase file not mapped")
if "tests/os/selftest-tls-continuity.sh" not in gates["shell/shell-standalone"]["tests"]:
    fail("globbed OS selftests missing from the standalone gate")

phases = [p["phase"] for p in committed["bench_tiers"]["tier4-kvm"]["phases"]]
for phase in ("boot", "update", "install", "reset", "image-upgrade", "stack"):
    if phase not in phases:
        fail(f"tier4-kvm phase {phase} missing")
if sorted(committed["bench_tiers"]["tier4-e2e"]["modes"]) != ["check", "matrix", "targeted"]:
    fail("tier4-e2e modes missing")

with tempfile.TemporaryDirectory() as tmp:
    dropped = json.loads(json.dumps(committed))
    dropped["github_gates"][1]["tests"].pop()
    stale = Path(tmp) / "proof-manifest.json"
    stale.write_text(pm.render(dropped))
    pm.MANIFEST = stale
    if pm.main(["--check"]) != 1:
        fail("a manifest with a dropped test passed the check")
    stale.unlink()
    if pm.main(["--check"]) != 1:
        fail("a missing manifest passed the check")

print("proof manifest self-test passed")
