import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "dashboard/mining_dashboard/config/view-key-remote-warning.txt"
SLICE = ROOT / "lib/pithead/19c-view-key-warning.sh"


def render() -> str:
    body = SOURCE.read_text().strip()
    if "'" in body:
        body = body.replace("'", "'\\''")
    return f"# shellcheck shell=bash\nreadonly VIEW_KEY_REMOTE_WARNING='{body}'\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    expected = render()
    if args.check:
        if not SLICE.exists() or SLICE.read_text() != expected:
            print(f"Stale view-key warning: {SLICE.relative_to(ROOT)}", file=sys.stderr)
            return 1
        return 0
    SLICE.write_text(expected)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
