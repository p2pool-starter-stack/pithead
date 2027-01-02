import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "lib/hardening-onion-state.sh"
SAFETY = SOURCE.with_name("run-safety.sh")

ARMING = r"""
INTEGRATION_RUN_SUITE=1
_SAFETY_RESTORE_ARMED=0
_SAFETY_FOREIGN_TRAP=""
SAFETY_RESTORE_FAILED=0
SAFETY_BACKUP=1
IT_FAIL=0
_UPGRADE_RESTORE_ARMED=0
source "$1"
source "$2"
quote_arg() { printf '%s' "$1"; }
env_on_box() { printf '%s' /fixture/tor; }
rx() {
    case "$*" in
        *' save '*) echo protected-copy ;;
    esac
}
it_warn() { :; }
safety_restore_exact() { echo safety-restore >>"$EVENTS"; }
hardening_onion_restore() { echo onion-restore >>"$EVENTS"; }
reset_dashboard_cleanup() { echo handler >>"$EVENTS"; }
restore_baseline() { :; }
safety_cleanup() { :; }
rotate_secrets_end_state() {
    SAFETY_ARCHIVE=archive
    arm_safety_abort_restore
    _SAFETY_RESTORE_ARMED=0
    trap safety_abort_restore EXIT
}
wrapper() {
    echo wrapper >>"$EVENTS"
    safety_abort_restore
}
trap 'echo foreign >>"$EVENTS"' EXIT
"""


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
        *pithead-control.path*) : ;;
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

    def arming(self, state):
        events = self.root / "events"
        run = subprocess.run(  # noqa: S603
            ["bash", "-c", ARMING + state, "test", str(SAFETY), str(SOURCE)],  # noqa: S607
            env={**os.environ, "EVENTS": str(events)},
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        return run, events.read_text().splitlines()

    def test_green_run_with_hardening_after_rotate_secrets_runs_the_exit_hook_once(self):
        run, events = self.arming(
            """
rotate_secrets_end_state
hardening_onion_snapshot || exit 9
HARDENING_ONION_SNAPSHOT=""
restore_run_baseline
exit 0
"""
        )
        self.assertEqual(run.returncode, 0, run.stderr[-400:])
        self.assertEqual(events, ["handler", "foreign"])

    def test_interrupted_hardening_after_rotate_secrets_restores_once(self):
        run, events = self.arming(
            """
rotate_secrets_end_state
hardening_onion_snapshot || exit 9
exit 143
"""
        )
        self.assertEqual(run.returncode, 143, run.stderr[-400:])
        self.assertEqual(events, ["onion-restore", "safety-restore", "handler", "foreign"])

    def test_snapshot_under_a_wrapping_handler_keeps_the_armed_chain(self):
        run, events = self.arming(
            """
SAFETY_ARCHIVE=archive
arm_safety_abort_restore
trap wrapper EXIT
hardening_onion_snapshot || exit 9
HARDENING_ONION_SNAPSHOT=""
exit 0
"""
        )
        self.assertEqual(run.returncode, 0, run.stderr[-400:])
        self.assertEqual(events, ["wrapper", "safety-restore", "handler", "foreign"])

    def test_snapshot_installs_the_exit_hook_when_none_is_installed(self):
        run, events = self.arming(
            """
SAFETY_ARCHIVE=""
hardening_onion_snapshot || exit 9
exit 0
"""
        )
        self.assertEqual(run.returncode, 0, run.stderr[-400:])
        self.assertEqual(events, ["onion-restore", "handler", "foreign"])

    def test_arming_twice_keeps_the_displaced_handler(self):
        run, events = self.arming(
            """
SAFETY_ARCHIVE=""
arm_safety_abort_restore
arm_safety_abort_restore
exit 0
"""
        )
        self.assertEqual(run.returncode, 0, run.stderr[-400:])
        self.assertEqual(events, ["handler", "foreign"])


if __name__ == "__main__":
    unittest.main()
