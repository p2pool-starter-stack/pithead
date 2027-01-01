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
if gates["shell/shell-block"]["matrix"].get("block") != [1, 2, 3, 4, 5, 6, 7, 8]:
    fail("eight Shell blocks not recorded")
if len(gates["shell/shell-fragment"]["matrix"]["fragment"]) != 9:
    fail("nine prerequisite fragments not recorded")
if (
    "tests/integration/mini-stack/test-real-wallets.sh"
    not in gates["integration-mini-stack/mini-stack"]["tests"]
):
    fail("mini-stack real-wallet witness missing")
if sorted(gates["shell/shell-block"]["block_tests"]) != ["1", "2", "3", "4", "5", "6", "7", "8"]:
    fail("per-block stack suites not recorded")
if "tests/stack/doctor/test-doctor.sh" not in gates["shell/shell-block"]["tests"]:
    fail("stack domain suite missing from the block gate")
fragment_tests = set(gates["shell/shell-fragment"]["tests"]) - {
    "scripts/build-config-defaults.py",
    "scripts/build-redact-patterns.py",
}
if len(fragment_tests) != 9:
    fail("a helper is listed beside the nine prerequisite fragments")
for gate in gates.values():
    if "harness_calls" not in gate and any("/lib" in t for t in gate["tests"]):
        fail(f"{gate['id']} lists a helper without a harness that sources it")
if "--rigforge" not in committed["bench_tiers"]["tier4-e2e"]["borrowed_miner_flags"]:
    fail("borrowed-miner e2e flags missing")
if "tests/os/phases/pool-heal.sh" not in [
    t
    for p in committed["bench_tiers"]["tier4-kvm"]["phases"]
    if p["phase"] == "p2pool-heal"
    for t in p["tests"]
]:
    fail("p2pool-heal phase file not mapped")
if gates["shell/soak-macos-needed"]["tests"]:
    fail("a watch-list case arm in the soak gate is recorded as a test it runs")
if "tests/os/soak-probe.sh" not in gates["shell/soak-macos"]["tests"]:
    fail("the macOS soak job lost the probe it runs")
if "tests/os/selftest-tls-continuity.sh" not in gates["shell/shell-standalone-shard"]["tests"]:
    fail("globbed OS selftests missing from the standalone gate")

kvm = {p["phase"]: p for p in committed["bench_tiers"]["tier4-kvm"]["phases"]}
if kvm["stack"]["tests"] == kvm["image-upgrade"]["tests"]:
    fail("stack and image-upgrade resolve to the same files")
if "tests/os/run.sh" in kvm["stack"]["tests"]:
    fail("the e2e harness named by the stack phase resolved to the KVM driver")
signing = pm.parse_functions("tests/os/phases/update-signing-legs.sh")[0]
if "SIGNING_MAPPED" not in signing["_update_signing_chain_leg"][0]:
    fail("a column-0 brace inside a heredoc closed the function body")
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

SOURCE_DROPS = (
    ("tests/stack/run.sh", 'source "$HERE/doctor/test-doctor.sh"', "shell/shell-block"),
    ("tests/os/run.sh", "p2pool-heal) _run_phase p2pool-heal", "tier4-kvm"),
    ("tests/os/phases/update.sh", 'phase_update_dashboard "$bundle"', "tier4-kvm"),
    ("tests/os/phases/rig.sh", "    rig_update_leg", "tier4-kvm"),
    ("tests/os/phases/reset.sh", "if _phase_reset_config; then", "tier4-kvm"),
    ("tests/os/phases/stack.sh", "miner_backup_trial || miner_rc=$?", "tier4-kvm"),
    ("tests/os/rig-share-leg.sh", "rig_adopt_leg || _rig_share_abort", "tier4-kvm"),
    ("tests/os/phases/provision-initial.sh", 'provision_setup_failure_recovery "$ip"', "tier4-kvm"),
    ("tests/integration/run.sh", "run_lifecycle || lifecycle_ok=0", "tier4-e2e"),
    ("tests/integration/run.sh", 'source "$HERE/lib/run-svc-restart.sh"', "tier4-e2e"),
    ("tests/integration/run.sh", 'source "$HERE/lib/run-tari-wallet.sh"', "tier4-e2e"),
    ("tests/os/soak-probe.sh", 'source "$(dirname "$0")/soak-record.sh"', "shell/soak-macos"),
    ("tests/stack/run.sh", 'source "$HERE/lib/suite-blocks.sh"', "shell/shell-block"),
    (
        "tests/integration/mini-stack/run-mini-stack.sh",
        'source "$HERE/run-payout-scenario.sh"',
        "integration-mini-stack/mini-stack",
    ),
)


def entry(manifest, key):
    if key in manifest["bench_tiers"]:
        return manifest["bench_tiers"][key]
    return next(g for g in manifest["github_gates"] if g["id"] == key)


with tempfile.TemporaryDirectory() as tmp:
    copy = Path(tmp)
    for path in pm.TRACKED:
        if path == "Makefile" or path.startswith((".github/", "scripts/", "tests/")):
            target = copy / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((ROOT / path).read_bytes())
    pm.ROOT = copy
    baseline = pm.build()
    if pm.render(baseline) != pm.render(committed):
        fail("generation from the copied sources differs from the committed manifest")
    untracked = copy / ".github/workflows/local-proof.yml"
    untracked.write_text((copy / ".github/workflows/browser.yml").read_text())
    if pm.render(pm.build()) != pm.render(baseline):
        fail("an untracked workflow entered the manifest")
    untracked.unlink()
    for path, needle, key in SOURCE_DROPS:
        original = (copy / path).read_text()
        kept = [line for line in original.splitlines(keepends=True) if needle not in line]
        if len(kept) != len(original.splitlines()) - 1:
            fail(f"{needle!r} is not exactly one line of {path}")
        (copy / path).write_text("".join(kept))
        if entry(pm.build(), key) == entry(baseline, key):
            fail(f"dropping {needle!r} from {path} left the {key} entry unchanged")
        (copy / path).write_text(original)

print("proof manifest self-test passed")
