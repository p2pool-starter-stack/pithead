import itertools
import re
import shutil
import subprocess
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
    ("recovery-contracts", "bash tests/stack/standalone/test_impl_launcher.sh"),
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
if failures:
    raise SystemExit("\n".join(failures))
