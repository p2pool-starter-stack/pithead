import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SOURCES = (
    "02a-tor-egress-boot.sh",
    "02b-tor-egress-apply.sh",
    "02c-tor-egress-check.sh",
    "02b-lan-guard-units.sh",
    "08-uninstall-firstboot.sh",
    "50-control-runner-provisioning.sh",
)
GROUPS = {
    "remove_tor_egress_boot_unit": ("pithead-egress.service",),
    "remove_egress_check_units": (
        "pithead-egress.timer",
        "pithead-egress-check.service",
    ),
    "remove_lan_guard_check_units": (
        "pithead-lan.timer",
        "pithead-lan-check.service",
    ),
    "remove_lan_guard_boot_unit": (
        "pithead-lan-hold.service",
        "pithead-lan-guard.service",
    ),
    "remove_egress_sync_runner": (
        "pithead-egress-sync.path",
        "pithead-egress-sync.service",
    ),
    "provision_control_runner remove": (
        "pithead-control.path",
        "pithead-control.service",
    ),
}
OWNED_BY_CHECKOUT = {
    "remove_egress_check_units",
    "remove_lan_guard_check_units",
    "remove_egress_sync_runner",
    "provision_control_runner remove",
}
RUNNING_ONESHOTS = ("pithead-lan-check.service",)
FAILED = ("pithead-lan-check.service", "pithead-egress-check.service", "pithead-control.service")
ALL_UNITS = sum(GROUPS.values(), ())

SCRIPT = """
set -uo pipefail
for slice in $SOURCES; do source "$ROOT/lib/pithead/$slice"; done
command_not_found_handle() { echo "MISSING-COMMAND: $1" >&2; return 127; }
OS_TYPE=Linux
TOR_EGRESS_BOOT_UNIT=pithead-egress.service
EGRESS_CHECK_TIMER=pithead-egress.timer
EGRESS_CHECK_SERVICE=pithead-egress-check.service
LAN_GUARD_CHECK_TIMER=pithead-lan.timer
LAN_GUARD_CHECK_SERVICE=pithead-lan-check.service
LAN_GUARD_BOOT_UNIT=pithead-lan-guard.service
LAN_GUARD_HOLD_UNIT=pithead-lan-hold.service
control_unit_dir() { echo "$PWD/units"; }
control_units_owner_dir() { if [ "$FOREIGN" = 1 ]; then echo /other; else pwd -P; fi; }
warn() { echo "$*"; }
log() { echo "$*"; }
error() { echo "$*"; exit 1; }
sudo() { "$@"; }
sleep() { :; }
systemctl() {
    printf '%s\\n' "$*" >>calls
    [ "$1" != "$FAILURE" ] || return 1
    if [ -e fail_call ] && [ "$*" = "$(cat fail_call)" ]; then return 1; fi
    local verb="$1" unit state busy
    shift
    case "$verb" in
    stop)
        for unit in "$@"; do
            if [ "$GC" = 1 ]; then
                rm -f "$unit.state"
                continue
            fi
            [ "$(cat "$unit.state" 2>/dev/null)" = failed ] || echo inactive >"$unit.state"
        done ;;
    reset-failed)
        for unit in "$@"; do
            [ -e "$unit.state" ] || return 1
            echo inactive >"$unit.state"
        done ;;
    show)
        unit="${*: -1}"
        state=$(cat "$unit.state" 2>/dev/null || echo inactive)
        if [ "$state" = activating ]; then
            busy=$(($(cat "$unit.busy") - 1))
            echo "$busy" >"$unit.busy"
            [ "$busy" -gt 0 ] || echo failed >"$unit.state"
        fi
        echo "${state%% *}" ;;
    daemon-reload)
        for unit in *.state; do
            if [ ! -e "units/${unit%.state}" ] && [ "$(cat "$unit")" = inactive ]; then rm "$unit"; fi
        done ;;
    list-units)
        for unit in "$@"; do
            case "$unit" in --*) continue ;; esac
            [ ! -e "$unit.state" ] || printf '%s not-found %s\\n' "$unit" "$(cat "$unit.state")"
        done
        [ "$FAILURE" != lingering ] || echo "pithead-egress.service not-found active exited"
        if [ -n "${LINGER:-}" ] && [ "$(wc -l <lingered 2>/dev/null || echo 0)" -lt "$LINGER" ] && [ ! -e units/pithead-egress.service ]; then
            echo x >>lingered
            echo "pithead-egress.service not-found inactive dead"
        fi ;;
    esac
    return 0
}
docker() {
    printf 'docker %s\\n' "$*" >>calls
    [ "$*" != "compose down --remove-orphans -v" ] || [ "$DOWN_FAILS" != 1 ]
}
superseded_by_live_install() { return 1; }
detect_os() { :; }
env_get_file() { :; }
env_get() { [ "$1" != TOR_EGRESS_FIREWALL ] || echo false; }
normalize_bool() { echo "$1"; }
prune_tor_egress_choice_markers() { :; }
remove_tor_egress_firewall() { :; }
mutation_lock_acquire() { :; }
mutation_lock_release() { :; }
remove_host_egress_audit() { :; }
remove_deactivated_profile_containers() { :; }
remove_tor_egress_when_idle() { :; }
remove_tari_wallet_volumes() { :; }
lan_guard_teardown() { :; }
is_versioned_install_dir() { return 1; }
container_engine() { echo docker; }
$ACTION
"""


class SystemdRemovalTest(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.box = Path(self._dir.name)

    def tearDown(self):
        self._dir.cleanup()

    def fresh(self):
        self._dir.cleanup()
        self.setUp()

    def prepare(self, names, busy=0):
        units = self.box / "units"
        units.mkdir()
        (self.box / "data/control").mkdir(parents=True)
        for name in names:
            (units / name).touch()
            state = "inactive" if name == "pithead-egress-sync.service" else "active exited"
            if name in FAILED:
                state = "failed"
            if busy and name == "pithead-lan-check.service":
                state = "activating"
                (self.box / (name + ".busy")).write_text(str(busy))
            elif name.endswith((".timer", ".path")):
                state = "active waiting"
            (self.box / (name + ".state")).write_text(state)
        (self.box / "unrelated.service.state").write_text("failed")
        (self.box / ".env").write_text("CONTROL_DIR=" + str(self.box / "data/control"))

    def run_action(self, action, failure="", foreign=False, **extra):
        env = {
            **os.environ,
            "ROOT": str(ROOT),
            "SOURCES": " ".join(SOURCES),
            "ACTION": action,
            "FAILURE": failure,
            "FOREIGN": str(int(foreign)),
            "GC": "0",
            "DOWN_FAILS": "0",
            **extra,
        }
        result = subprocess.run(  # noqa: S603
            ["/usr/bin/env", "bash", "-c", SCRIPT],
            cwd=self.box,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertNotIn("MISSING-COMMAND", result.stderr)
        return result

    def drive(self, action, failure="", foreign=False, **extra):
        names = ALL_UNITS if action == "stack_uninstall -y" else GROUPS[action]
        self.prepare(names)
        result = self.run_action(action, failure, foreign, **extra)
        return result, self.remaining(), self.calls()

    def remaining(self):
        return sorted(p.name for p in self.box.glob("*.state"))

    def calls(self):
        path = self.box / "calls"
        return path.read_text() if path.exists() else ""

    def test_active_and_failed_records_are_removed(self):
        for action in (*GROUPS, "stack_uninstall -y"):
            with self.subTest(action=action):
                self.fresh()
                result, remaining, calls = self.drive(action)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(remaining, ["unrelated.service.state"])
                self.assertEqual(list((self.box / "units").iterdir()), [])
                self.assertNotIn("reset-failed unrelated", calls)
                names = GROUPS.get(action, ALL_UNITS)
                for name in names:
                    self.assertIn("reset-failed " + name, calls)
                    if name in RUNNING_ONESHOTS:
                        self.assertNotIn("stop " + name, calls)
                    else:
                        self.assertIn("stop " + name, calls)
                self.assertIn("list-units --all --plain --no-legend", calls)
                if action == "stack_uninstall -y":
                    self.assertIn("Uninstalled.", result.stdout)
                    self.assertFalse((self.box / ".env").exists())

    def test_command_failures_cannot_report_removal(self):
        for action in (*GROUPS, "stack_uninstall -y"):
            names = GROUPS.get(action, ALL_UNITS)
            failures = [
                "disable",
                "stop",
                "reset-failed",
                "daemon-reload",
                "list-units",
                "lingering",
            ]
            if any(name in RUNNING_ONESHOTS for name in names):
                failures.append("show")
            for failure in failures:
                with self.subTest(action=action, failure=failure):
                    self.fresh()
                    result, remaining, _ = self.drive(action, failure)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertNotIn("Uninstalled.", result.stdout)
                    self.assertIn("unrelated.service.state", remaining)
                    if action == "stack_uninstall -y":
                        self.assertTrue((self.box / ".env").exists())

    def test_unit_unloaded_between_stop_and_reset_is_removed(self):
        for action in GROUPS:
            with self.subTest(action=action):
                self.fresh()
                result, remaining, calls = self.drive(action, GC="1")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(remaining, ["unrelated.service.state"])
                self.assertEqual(list((self.box / "units").iterdir()), [])

    def test_lan_check_outlives_a_failed_shutdown_and_is_not_stopped(self):
        names = GROUPS["remove_lan_guard_check_units"]
        self.prepare(names, busy=3)
        result = self.run_action("stack_uninstall -y", DOWN_FAILS="1")
        calls = self.calls()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("stop pithead-lan-check.service", calls)
        self.assertEqual(calls.count("show -p ActiveState --value pithead-lan-check.service"), 4)
        self.assertGreater(
            calls.index("show -p ActiveState --value pithead-lan-check.service"),
            calls.index("docker compose down"),
        )
        self.assertEqual(self.remaining(), ["unrelated.service.state"])

    def test_stuck_lan_check_keeps_its_unit_files(self):
        names = GROUPS["remove_lan_guard_check_units"]
        self.prepare(names, busy=50)
        result = self.run_action("remove_lan_guard_check_units", PITHEAD_UNIT_SETTLE_TRIES="2")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("stop pithead-lan-check.service", self.calls())
        self.assertTrue((self.box / "units/pithead-lan-check.service").exists())

    def test_failed_removal_keeps_env_and_a_retry_finishes(self):
        self.prepare(ALL_UNITS)
        (self.box / "fail_call").write_text("stop pithead-egress.service\n")
        first = self.run_action("stack_uninstall -y")
        self.assertNotEqual(first.returncode, 0)
        self.assertNotIn("Uninstalled.", first.stdout)
        self.assertIn("Uninstall stopped before removing .env", first.stdout)
        self.assertTrue((self.box / ".env").exists())
        self.assertTrue((self.box / "units/pithead-egress.service").exists())
        (self.box / "fail_call").unlink()
        retry = self.run_action("stack_uninstall -y")
        self.assertEqual(retry.returncode, 0, retry.stdout + retry.stderr)
        self.assertIn("Uninstalled.", retry.stdout)
        self.assertEqual(list((self.box / "units").iterdir()), [])
        self.assertEqual(self.remaining(), ["unrelated.service.state"])

    def test_firewall_opt_out_fails_when_the_boot_unit_stays(self):
        for failure, code in (("", 0), ("disable", 1), ("stop", 1)):
            with self.subTest(failure=failure):
                self.fresh()
                self.prepare(GROUPS["remove_tor_egress_boot_unit"])
                result = self.run_action("apply_tor_egress_firewall refresh", failure)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                kept = (self.box / "units/pithead-egress.service").exists()
                self.assertEqual(kept, bool(code))

    def test_a_record_systemd_collects_late_still_counts_as_removed(self):
        for linger, code in (("20", 0), ("100", 1)):
            with self.subTest(linger=linger):
                self.fresh()
                self.prepare(GROUPS["remove_tor_egress_boot_unit"])
                result = self.run_action("remove_tor_egress_boot_unit", LINGER=linger)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                if code:
                    self.assertIn("pithead-egress.service not-found inactive dead", result.stdout)

    def test_foreign_units_are_untouched(self):
        for action in sorted(OWNED_BY_CHECKOUT):
            with self.subTest(action=action):
                self.fresh()
                result, remaining, calls = self.drive(action, foreign=True)
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual(len(remaining), 3)
                self.assertEqual(calls, "")
                self.assertEqual(len(list((self.box / "units").iterdir())), 2)


if __name__ == "__main__":
    unittest.main()
