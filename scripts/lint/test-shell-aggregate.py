import itertools
import re
import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path

BASH = shutil.which("bash") or "/bin/bash"
text = Path(".github/workflows/shell.yml").read_text()
head, _, body = text.partition("\njobs:\n")
chunks = re.split(r"(?m)^  ([a-z][a-z0-9-]*):\n", body)
jobs = dict(zip(chunks[1::2], chunks[2::2], strict=True))

EXPECT = {
    "shell": ["shell-block", "shell-fragment", "coreutils-fileops", "shell-standalone"],
    "shell-standalone": ["shell-standalone-shard"],
}
SHARDS = ["recovery-contracts", "integration-selftest", "os-selftest"]
failures = []
for name, children in EXPECT.items():
    job = jobs[name]
    needs = re.search(r"(?m)^    needs: \[([^\]]*)\]$", job)
    if not needs or sorted(x.strip() for x in needs.group(1).split(",")) != sorted(children):
        failures.append(f"{name}: needs must be exactly {children}")
    if not re.search(r"(?m)^    if: always\(\)$", job):
        failures.append(f"{name}: must report with if: always()")
    run = re.search(r"(?m)^        run: '(.*)'$", job)
    env = dict(re.findall(r"(?m)^          ([A-Z]+): \$\{\{ needs\.([a-z-]+)\.result \}\}$", job))
    if not run or sorted(env.values()) != sorted(children):
        failures.append(f"{name}: the run script or its env does not cover {children}")
        continue
    for combo in itertools.product(
        ["success", "failure", "cancelled", "skipped", ""], repeat=len(env)
    ):
        results = dict(zip(env, combo, strict=True))
        rc = subprocess.run(  # noqa: S603
            [BASH, "-c", run.group(1)], env=results, capture_output=True, check=False
        ).returncode
        if (rc == 0) != all(v == "success" for v in combo):
            failures.append(f"{name}: results {results} gave exit {rc}")

shard = jobs["shell-standalone-shard"]
matrix = re.search(r"(?m)^        shard: \[([^\]]*)\]$", shard)
if not matrix or [x.strip() for x in matrix.group(1).split(",")] != SHARDS:
    failures.append(f"shell-standalone-shard: matrix must be {SHARDS}")
EXPECTED_STEPS = [
    ("", "make pithead"),
    (
        "recovery-contracts",
        "bash tests/stack/standalone/test_tor_recovery.sh\n"
        "bash tests/stack/standalone/test_tor_bootstrap_recovery.sh\n"
        "bash tests/stack/standalone/test_tor_heal_outage_recovery.sh\n"
        "bash tests/stack/standalone/test_tor_unsaturated_reset.sh\n"
        "bash tests/stack/standalone/test_tor_reset.sh",
    ),
    ("recovery-contracts", "bash tests/stack/standalone/test_data_reset.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_directory_linebreaks.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_os_update_recovery.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_firstboot_journal.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_appliance_hugepages.sh"),
    ("recovery-contracts", "python3 tests/stack/standalone/test_clearnet_attestation.py"),
    ("recovery-contracts", "python3 tests/stack/standalone/test_stratum_port.py"),
    ("recovery-contracts", "python3 tests/stack/standalone/test_quadlet_provenance.py"),
    ("recovery-contracts", "bash tests/inventory.sh > /dev/null"),
    ("recovery-contracts", "make test-tools"),
    ("integration-selftest", "make test-integration-harness-selftest"),
    ("os-selftest", "make test-os-selftest"),
]
steps = []
for chunk in re.split(r"(?m)^      - ", shard.partition("    steps:\n")[2])[1:]:
    if chunk.startswith("uses:"):
        continue
    cond = re.search(r"(?m)^        if: matrix\.shard == '([a-z-]+)'$", chunk)
    block = re.search(r"(?m)^        run: \|\n((?:          .*\n?)+)", chunk)
    line = re.search(r"(?m)^        run: (.+)$", chunk)
    cmd = (
        "\n".join(x.strip() for x in block.group(1).splitlines())
        if block
        else (line.group(1) if line else "")
    )
    steps.append((cond.group(1) if cond else "", cmd))
if steps != EXPECTED_STEPS:
    failures.append(f"shell-standalone-shard: steps are {steps}, expected {EXPECTED_STEPS}")
used = set(re.findall(r"(?m)^        if: matrix\.shard == '([a-z-]+)'$", shard))
if used - set(SHARDS) or set(SHARDS) - used:
    failures.append(f"shell-standalone-shard: steps select {sorted(used)}, matrix runs {SHARDS}")

macos = jobs["soak-macos"]
if "strategy:" in macos or "matrix:" in macos:
    failures.append("soak-macos: must be a single job requesting at most one macOS runner")
if not re.search(r"(?m)^    runs-on: macos-latest$", macos):
    failures.append("soak-macos: must run on macos-latest")
if (
    not re.search(r"(?m)^    needs: \[soak-macos-needed\]$", macos)
    or "if: needs.soak-macos-needed.outputs.run == 'true'" not in macos
):
    failures.append("soak-macos: must be gated on soak-macos-needed.outputs.run")
for variant, marker in (
    ("system", "ln -s /bin/bash"),
    ("homebrew", 'ln -s "$(brew --prefix bash)/bin/bash"'),
):
    if macos.count(marker) != 1 or macos.count("bash tests/os/soak-probe.sh --self-test") != 2:
        failures.append(f"soak-macos: must run the self-test once for {variant} Bash")
if macos.index("ln -s /bin/bash") > macos.index("$(brew --prefix bash)"):
    failures.append("soak-macos: the system Bash step must precede the Homebrew Bash step")
if macos.count("brew install jq bash") != 1:
    failures.append("soak-macos: jq and Homebrew Bash must be installed once for both variants")
homebrew_step = macos.partition("Homebrew Bash and BSD userland")[2]
if not homebrew_step.startswith("\n        if: always()"):
    failures.append(
        "soak-macos: the Homebrew Bash step must run even if the system Bash step fails"
    )

scripts = [
    textwrap.dedent(block)
    for block in re.findall(r"(?m)^        run: \|\n((?:          .*\n)+)", macos)
]
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    for path, content in (
        ("stubs/jq", "#!/bin/sh\n"),
        ("stubs/brew", f"#!/bin/sh\necho '{root}/prefix'\n"),
        ("tests/os/soak-probe.sh", ""),
    ):
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(content)
        (root / path).chmod(0o755)
    (root / "prefix/bin").mkdir(parents=True)
    (root / "prefix/bin/bash").symlink_to(BASH)
    for number, script in enumerate(scripts, 1):
        done = subprocess.run(  # noqa: S603
            [BASH, "-e", "-c", script],
            cwd=root,
            env={"PATH": f"{root}/stubs:/usr/bin:/bin", "RUNNER_TEMP": str(root / "runner")},
            capture_output=True,
            text=True,
            check=False,
        )
        if done.returncode:
            failures.append(f"soak-macos: self-test step {number} failed: {done.stderr.strip()}")

gate = jobs["soak-macos-needed"]
if not re.search(r"(?m)^    runs-on: ubuntu-latest$", gate):
    failures.append("soak-macos-needed: the gate must run on ubuntu-latest, not macOS")
if (
    'if [ "$EVENT" != "pull_request" ]' not in gate
    or 'echo "run=true" >>"$GITHUB_OUTPUT"' not in gate
):
    failures.append("soak-macos-needed: non-pull-request events must always run the soak self-test")
for path in (
    "tests/os/soak-probe.sh",
    "tests/os/soak-record.sh",
    "tests/os/soak-read.sh",
    "tests/os/soak-selftest.sh",
    "tests/os/soak-local.py",
    "dashboard/mining_dashboard/helper/http.py",
    ".github/workflows/shell.yml",
):
    if path not in gate:
        failures.append(f"soak-macos-needed: gate must watch {path}")

check = jobs["soak-macos-check"]
if not re.search(r"(?m)^    needs: \[soak-macos-needed, soak-macos\]$", check) or not re.search(
    r"(?m)^    if: always\(\)$", check
):
    failures.append(
        "soak-macos-check: must need the gate and soak-macos and report with if: always()"
    )
run = re.search(r"(?m)^        run: '(.*)'$", check)
if (
    not run
    or "${{ needs.soak-macos.result }}" not in check
    or "${{ needs.soak-macos-needed.result }}" not in check
):
    failures.append(
        "soak-macos-check: the run script or its env does not cover the gate and soak-macos"
    )
else:
    for gate, result in itertools.product(
        ["success", "failure", "cancelled", ""], ["success", "failure", "cancelled", "skipped", ""]
    ):
        rc = subprocess.run(  # noqa: S603
            [BASH, "-c", run.group(1)],
            env={"GATE": gate, "RESULT": result},
            capture_output=True,
            check=False,
        ).returncode
        if (rc == 0) != (result == "success" or (gate == "success" and result == "skipped")):
            failures.append(f"soak-macos-check: gate={gate!r} result={result!r} gave exit {rc}")
if failures:
    raise SystemExit("\n".join(failures))
