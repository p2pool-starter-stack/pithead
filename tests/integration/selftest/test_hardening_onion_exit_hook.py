import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "lib/hardening-onion-state.sh"


class ExitHookRestoreTests(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory()
        self.addCleanup(self.work.cleanup)
        self.root = Path(self.work.name)

    def test_exit_hook_finishes_a_restore_interrupted_mid_apply(self):
        script = r"""
INTEGRATION_RUN_SUITE=1
source "$1"
HARDENING_ONION_SNAPSHOT=protected-copy
quote_arg() { printf '%s' "$1"; }
rx() {
    case "$*" in
        *' restore '*) echo restore >>"$EVENTS" ;;
        *' verify '*) echo verify >>"$EVENTS" ;;
        *' cleanup '*) echo cleanup >>"$EVENTS" ;;
        'docker compose up -d tor') echo tor-start >>"$EVENTS" ;;
        *) return 99 ;;
    esac
}
pithead() {
    echo apply >>"$EVENTS"
    [ -e "$EVENTS.interrupted" ] && return 0
    : >"$EVENTS.interrupted"
    exit 143
}
wait_status_ok() { echo health >>"$EVENTS"; }
_remove_control_units() { echo units >>"$EVENTS"; }
it_step() { printf '%s\n' "$*"; }
on_exit() {
    hardening_onion_restore && [ -z "$HARDENING_ONION_SNAPSHOT" ] && echo resumed >>"$EVENTS"
}
trap on_exit EXIT
hardening_onion_restore
"""
        events = self.root / "events"
        run = subprocess.run(  # noqa: S603
            ["bash", "-c", script, "test", str(SOURCE)],  # noqa: S607
            env={**os.environ, "EVENTS": str(events)},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run.returncode, 143, run.stderr)
        self.assertEqual(
            events.read_text().splitlines(),
            [
                "restore",
                "apply",
                "restore",
                "apply",
                "tor-start",
                "health",
                "verify",
                "units",
                "cleanup",
                "resumed",
            ],
        )


if __name__ == "__main__":
    unittest.main()
