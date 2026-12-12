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
used = set(re.findall(r"(?m)^        if: matrix\.shard == '([a-z-]+)'$", shard))
if used - set(SHARDS) or set(SHARDS) - used:
    failures.append(f"shell-standalone-shard: steps select {sorted(used)}, matrix runs {SHARDS}")
if failures:
    raise SystemExit("\n".join(failures))
