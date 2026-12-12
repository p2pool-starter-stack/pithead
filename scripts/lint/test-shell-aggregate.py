"""The Shell workflow's required aggregates block on every non-success child."""

import itertools
import shutil
import subprocess
from pathlib import Path

import yaml

BASH = shutil.which("bash") or "/bin/bash"

jobs = yaml.safe_load(Path(".github/workflows/shell.yml").read_text())["jobs"]

EXPECT = {
    "shell": {"shell-block", "shell-fragment", "coreutils-fileops", "shell-standalone"},
    "shell-standalone": {"shell-standalone-shard"},
}
failures = []
for name, children in EXPECT.items():
    job = jobs[name]
    if set(job["needs"]) != children:
        failures.append(f"{name}: needs {job['needs']}, expected {sorted(children)}")
    if job.get("if") != "always()":
        failures.append(f"{name}: must report with if: always()")
    step = job["steps"][0]
    env_for = {var: ref for var, ref in step["env"].items()}
    for var, ref in env_for.items():
        if not ref.startswith("${{ needs.") or not ref.endswith(".result }}"):
            failures.append(f"{name}: {var} is not a needs result")
    if {r.split(".")[1] for r in env_for.values()} != children:
        failures.append(f"{name}: env does not cover every needed job")
    for combo in itertools.product(
        ["success", "failure", "cancelled", "skipped", ""], repeat=len(env_for)
    ):
        env = dict(zip(env_for, combo, strict=True))
        rc = subprocess.run(  # noqa: S603
            [BASH, "-c", step["run"]],
            env=env,
            capture_output=True,
        ).returncode
        ok = all(v == "success" for v in combo)
        if (rc == 0) != ok:
            failures.append(f"{name}: results {env} gave exit {rc}")
shard = jobs["shell-standalone-shard"]
if shard["strategy"]["matrix"]["shard"] != [
    "recovery-contracts",
    "integration-selftest",
    "os-selftest",
]:
    failures.append("shell-standalone-shard: matrix changed")
if failures:
    raise SystemExit("\n".join(failures))
