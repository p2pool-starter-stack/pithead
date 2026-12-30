"""Keep all four CI uv installs authenticated and at the chosen version."""

import re
from pathlib import Path

workflow = Path(".github/workflows/ci.yml").read_text()
steps = re.findall(
    r"(?m)^      - uses: astral-sh/setup-uv@([0-9a-f]{40})[^\n]*\n"
    r"        with:\n"
    r"          version: \"([^\"]+)\"\n"
    r"          checksum: ([0-9a-f]{64})[^\n]*\n"
    r"          enable-cache: false$",
    workflow,
)
if (
    len(steps) != 4
    or len(set(steps)) != 1
    or steps[0][1:]
    != (
        "0.14.0",
        "5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9",
    )
):
    raise SystemExit(
        "all four CI uv installs must pin setup-uv, uv 0.14.0, and its Linux archive checksum"
    )
if "astral.sh/uv/" in workflow or "uv-install.sh" in workflow:
    raise SystemExit("CI must not execute an unchecked uv installer")
