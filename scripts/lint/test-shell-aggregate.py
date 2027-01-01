import itertools
import os
import re
import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path

BASH = shutil.which("bash") or "/bin/bash"
GIT = shutil.which("git") or "/usr/bin/git"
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
        "bash tests/stack/standalone/test_tor_lifecycle_receipts.sh\n"
        "bash tests/stack/standalone/test_tor_unsaturated_reset.sh\n"
        "bash tests/stack/standalone/test_tor_reset.sh",
    ),
    ("recovery-contracts", "bash tests/stack/standalone/test_onion_runtime.sh"),
    (
        "recovery-contracts",
        "git fetch --no-tags origin 723b1d7200543c09ac8ad1201b213a4625ba66ec\n"
        'historical=$(mktemp -d "$TMPDIR/interrupt-rc3.XXXXXX")\n'
        'git archive 723b1d7200543c09ac8ad1201b213a4625ba66ec | tar -x -C "$historical"\n'
        '(cd "$historical" && bash scripts/build-pithead.sh)\n'
        'if bash tests/stack/test_setup_build_interrupt.sh "$historical/pithead"'
        ' >"$historical/red.log" 2>&1; then\n'
        'cat "$historical/red.log"\n'
        "echo 'RC3 unexpectedly passed the interrupted-build diagnostic regression'\n"
        "exit 1\n"
        "fi\n"
        'cat "$historical/red.log"\n'
        "grep -Fq 'missing [Tor image build or startup failed (exit 130)]' \"$historical/red.log\"\n"
        "grep -Eq '^setup build interruption: [0-9]+ passed, 8 failed$' \"$historical/red.log\"",
    ),
    (
        "recovery-contracts",
        "sudo apt-get update\n"
        "sudo apt-get install -y --no-install-recommends grub-common grub-pc-bin\n"
        "if ! find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -print -quit | grep -q .; then\n"
        "sudo apt-get install -y --no-install-recommends linux-image-virtual\n"
        "fi\n"
        "sudo mkdir -p /boot/grub\n"
        "dpkg-query -W grub-common grub-pc-bin\n"
        "find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%f\\n'",
    ),
    ("recovery-contracts", "python3 tests/stack/standalone/test_monero_backups.py"),
    ("recovery-contracts", "bash tests/stack/standalone/test_grub_hugepages_real.sh"),
    (
        "recovery-contracts",
        "git fetch --no-tags origin f5a5ad096c7a5345609a2eed4f600fd750a425ab\n"
        'historical=$(mktemp -d "$TMPDIR/grub-rc2.XXXXXX")\n'
        'git archive f5a5ad096c7a5345609a2eed4f600fd750a425ab | tar -x -C "$historical"\n'
        '(cd "$historical" && bash scripts/build-pithead.sh)\n'
        'if bash tests/stack/standalone/test_grub_hugepages_real.sh "$historical/pithead"'
        ' >"$historical/red.log" 2>&1; then\n'
        'cat "$historical/red.log"\n'
        "echo 'RC2 unexpectedly passed the real GRUB regression'\n"
        "exit 1\n"
        "fi\n"
        'cat "$historical/red.log"\n'
        "grep -Fq 'GRUB entries missing HugePages parameters exactly once' \"$historical/red.log\"",
    ),
    ("recovery-contracts", "bash tests/stack/standalone/test_data_reset.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_directory_linebreaks.sh"),
    (
        "recovery-contracts",
        "bash tests/stack/standalone/test_impl_launcher.sh"
        " && make test-go test-go-payout-keys-parity",
    ),
    ("recovery-contracts", "bash tests/stack/standalone/test_os_update_recovery.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_firstboot_journal.sh"),
    ("recovery-contracts", "bash tests/stack/standalone/test_appliance_hugepages.sh"),
    ("recovery-contracts", "python3 tests/stack/standalone/test_clearnet_attestation.py"),
    ("recovery-contracts", "python3 tests/stack/standalone/test_stratum_port.py"),
    (
        "recovery-contracts",
        "python3 tests/stack/standalone/test_quadlet_provenance.py"
        " && python3 tests/stack/standalone/test_systemd_removal.py",
    ),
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
if macos.count("brew install jq bash") != 1:
    failures.append("soak-macos: jq and Homebrew Bash must be installed once for both variants")


def steps_of(job):
    return re.split(r"(?m)^      - ", job.partition("    steps:\n")[2])[1:]


def named_step(job, name, condition):
    found = [chunk for chunk in steps_of(job) if chunk.startswith(f"name: {name}\n")]
    block = found and re.search(r"(?m)^        run: \|\n((?:          .*\n|\n)+)", found[0])
    if len(found) != 1 or not block:
        failures.append(f"{name}: expected exactly one step with a run block")
        return ""
    if re.findall(r"(?m)^        if: (.*)$", found[0]) != ([condition] if condition else []):
        failures.append(f"{name}: the step condition must be {condition}")
    return textwrap.dedent(block.group(1))


def write_files(root, files):
    for path, content in files.items():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(content)
        (root / path).chmod(0o755)


selftests = [
    named_step(macos, f"Run soak self-test with {variant} and BSD userland", condition)
    for variant, condition in (("system Bash", None), ("Homebrew Bash", "always()"))
]
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    write_files(
        root,
        {
            "stubs/jq": "#!/bin/sh\n",
            "stubs/brew": '#!/bin/sh\n[ -n "$SOAK_PREFIX" ] && printf \'%s\\n\' "$SOAK_PREFIX"\n',
            "tests/os/soak-probe.sh": 'printf \'%s\\n\' "$(readlink "$BASH")" >>"$SOAK_RAN"\n',
        },
    )
    (root / "prefix/bin").mkdir(parents=True)
    (root / "prefix/bin/bash").symlink_to(BASH)

    def run_step(script, runner, prefix):
        return subprocess.run(  # noqa: S603
            [BASH, "-e", "-c", script],
            cwd=root,
            env={
                "PATH": f"{root}/stubs:/usr/bin:/bin",
                "RUNNER_TEMP": str(root / runner),
                "SOAK_PREFIX": prefix,
                "SOAK_RAN": str(root / f"{runner}.ran"),
            },
            capture_output=True,
            text=True,
            check=False,
        )

    for number, script in enumerate(selftests, 1):
        done = run_step(script, "runner", f"{root}/prefix")
        if done.returncode:
            failures.append(f"soak-macos: self-test step {number} failed: {done.stderr.strip()}")
    ran = root / "runner.ran"
    interpreters = ran.read_text().splitlines() if ran.exists() else []
    if interpreters != ["/bin/bash", f"{root}/prefix/bin/bash"]:
        failures.append(f"soak-macos: the self-test ran under {interpreters}")
    done = run_step(selftests[1], "no-prefix", "")
    if done.returncode == 0 or (root / "no-prefix.ran").exists():
        failures.append("soak-macos: a failed Homebrew prefix lookup must fail the step")

gate = jobs["soak-macos-needed"]
if not re.search(r"(?m)^    runs-on: ubuntu-latest$", gate):
    failures.append("soak-macos-needed: the gate must run on ubuntu-latest, not macOS")
checkouts = [chunk for chunk in steps_of(gate) if chunk.startswith("uses: actions/checkout@")]
if len(checkouts) != 1 or not re.search(
    r"(?m)^        if: github\.event_name == 'pull_request'$", checkouts[0]
):
    failures.append("soak-macos-needed: only pull requests need the full-history checkout")
decide = named_step(gate, "Decide whether the macOS soak self-test is needed", None)
watched = (
    "tests/os/soak-probe.sh",
    "tests/os/soak-record.sh",
    "tests/os/soak-read.sh",
    "tests/os/soak-selftest.sh",
    "tests/os/soak-local.py",
    "dashboard/mining_dashboard/helper/http.py",
    ".github/workflows/shell.yml",
)
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    origin, work, output = root / "origin.git", root / "work", root / "output"
    env = {
        "PATH": os.environ["PATH"],
        "HOME": scratch,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "gate",
        "GIT_AUTHOR_EMAIL": "gate@example.invalid",
        "GIT_COMMITTER_NAME": "gate",
        "GIT_COMMITTER_EMAIL": "gate@example.invalid",
    }

    def git(*args):
        subprocess.run([GIT, *args], cwd=work, env=env, capture_output=True, check=True)  # noqa: S603

    def decision(cwd=work, event="pull_request", base="develop"):
        output.write_text("")
        done = subprocess.run(  # noqa: S603
            [BASH, "-e", "-c", decide],
            cwd=cwd,
            env={**env, "EVENT": event, "BASE_REF": base, "GITHUB_OUTPUT": str(output)},
            capture_output=True,
            check=False,
        )
        return done.returncode, output.read_text()

    write_files(work, {path: f"{path}\n" for path in (*watched, "unrelated")})
    git("init", "-q", "-b", "develop")
    git("add", "-A")
    git("commit", "-q", "-m", "base")
    git("init", "-q", "--bare", str(origin))
    git("remote", "add", "origin", str(origin))
    git("push", "-q", "origin", "develop")

    def after(label, expected, *change):
        git("checkout", "-q", "-f", "-B", "head", "develop")
        if change[0] == "edit":
            (work / change[1]).write_text("edited\n")
        else:
            git("mv", change[1], f"{change[1]}.moved")
        git("commit", "-q", "-a", "-m", label)
        got = decision()
        if got != (0, f"run={expected}\n"):
            failures.append(f"soak-macos-needed: {label} gave {got}, expected run={expected}")

    for path in watched:
        after(f"edit of {path}", "true", "edit", path)
        after(f"rename of {path}", "true", "rename", path)
    after("unrelated edit", "false", "edit", "unrelated")
    for label, got in (
        ("a push without a checkout", decision(cwd=root, event="push")),
        ("an unfetchable base", decision(base="absent")),
    ):
        if got != (0, "run=true\n"):
            failures.append(f"soak-macos-needed: {label} gave {got}, expected run=true")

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
