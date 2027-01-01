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
    "19-small-utilities.sh",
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
OWNED_BY_CHECKOUT = (
    "remove_egress_check_units",
    "remove_lan_guard_check_units",
    "remove_egress_sync_runner",
    "provision_control_runner remove",
)
VERBS = {
    "pithead-egress-check.service": "egress-status",
    "pithead-lan-check.service": "lan-guard-check",
    "pithead-egress-sync.service": "egress-run-pending",
    "pithead-control.service": "control-run-pending",
}
RUNNING_ONESHOTS = ("pithead-lan-check.service",)
FAILED = ("pithead-lan-check.service", "pithead-egress-check.service", "pithead-control.service")
UNINSTALL = "stack_uninstall -y"
ALL_UNITS = sum(GROUPS.values(), ())

SCRIPT = """
set -uo pipefail
for slice in $SOURCES; do source "$ROOT/lib/pithead/$slice"; done
command_not_found_handle() { echo "MISSING-COMMAND: $1" >&2; return 127; }
OS_TYPE=Linux
PITHEAD_LOCK_TIMEOUT=30
TOR_EGRESS_BOOT_UNIT=pithead-egress.service
EGRESS_CHECK_TIMER=pithead-egress.timer
EGRESS_CHECK_SERVICE=pithead-egress-check.service
LAN_GUARD_CHECK_TIMER=pithead-lan.timer
LAN_GUARD_CHECK_SERVICE=pithead-lan-check.service
LAN_GUARD_BOOT_UNIT=pithead-lan-guard.service
LAN_GUARD_HOLD_UNIT=pithead-lan-hold.service
warn() { echo "$*"; }
log() { echo "$*"; }
error() { echo "$*"; exit 1; }
sudo() { "$@"; }
sleep() { :; }
collect() {
    [ "$(cut -d' ' -f2- "$1.state")" = "inactive dead" ] || return 0
    [ "$1" = pithead-egress.service ] && [ -e units/pithead-lan-guard.service ] || rm "$1.state"
}
stop_unit() {
    local load active sub
    [ -e "$1.state" ] || { [ -e "units/$1" ] && return 0 || return 5; }
    read -r load active sub <"$1.state"
    [ "$active" = failed ] || echo "$load inactive dead" >"$1.state"
    [ "$GC" != 1 ] || collect "$1"
}
systemctl() {
    printf '%s\\n' "$*" >>calls
    [ "$1" != "$FAILURE" ] || return 1
    if [ -e fail_call ] && [ "$*" = "$(cat fail_call)" ]; then return 1; fi
    local verb="$1" unit load=not-found active=inactive sub=dead busy
    shift
    unit="${*: -1}"
    [ -z "$unit" ] || [ ! -e "$unit.state" ] || read -r load active sub <"$unit.state"
    case "$verb" in
    disable)
        [ -e "units/$unit" ] || return 1
        [ "$1" != --now ] || stop_unit "$unit" ;;
    stop) stop_unit "$unit" ;;
    reset-failed)
        [ -e "$unit.state" ] || { echo "$unit" >>unloaded; return 1; }
        [ "$active" != failed ] || echo "$load inactive dead" >"$unit.state" ;;
    show)
        [ "$2" = ActiveState ] || return 0
        echo "$active"
        [ "$active" = activating ] || return 0
        busy=$(($(cat "$unit.busy") - 1))
        echo "$busy" >"$unit.busy"
        [ "$busy" -gt 0 ] || echo "$load failed failed" >"$unit.state" ;;
    daemon-reload)
        for unit in *.state; do
            read -r load active sub <"$unit"
            unit="${unit%.state}"
            if [ -e "units/$unit" ]; then load=loaded; else load=not-found; fi
            echo "$load $active $sub" >"$unit.state"
            [ "$load" = loaded ] || collect "$unit"
        done ;;
    list-units)
        for unit in "$@"; do
            [ ! -e "$unit.state" ] || echo "$unit $(cat "$unit.state") $unit"
        done
        [ -z "$RECORD" ] || echo "pithead-egress.service $RECORD pithead-egress.service" ;;
    esac
}
docker() {
    printf 'docker %s\\n' "$*" >>calls
    [ "$*" != "compose down --remove-orphans -v" ] || [ "$DOWN_FAILS" != 1 ]
}
superseded_by_live_install() { return 1; }
detect_os() { :; }
env_get_file() { :; }
env_get() {
    case "$1" in TOR_EGRESS_FIREWALL) echo false ;; CONTROL_DIR) echo "$PWD/sibling/data/control" ;; esac
}
normalize_bool() { echo "$1"; }
for stub in prune_tor_egress_choice_markers remove_tor_egress_firewall lan_guard_teardown \\
    mutation_lock_acquire mutation_lock_release remove_host_egress_audit remove_tari_wallet_volumes \\
    remove_deactivated_profile_containers remove_tor_egress_when_idle; do eval "$stub() { :; }"; done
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

    def prepare(self, names, busy=0, owner="."):
        units = self.box / "units"
        units.mkdir()
        (self.box / "data/control").mkdir(parents=True)
        (self.box / "sibling/data/control").mkdir(parents=True)
        (self.box / "current").symlink_to(".")
        (self.box / "locked").mkdir(mode=0)
        owner = f"locked{self.box}" if owner == "locked" else owner
        for name in names:
            verb = VERBS.get(name, "")
            text = f"ExecStart={self.box / owner}/pithead {verb}\n"
            if name.endswith(".path"):
                text = f"PathExistsGlob={self.box / owner}/data/control/requests/*.json\n"
            (units / name).write_text(text if owner != "unparseable" else "[Unit]\n")
            state = "active waiting" if name.endswith((".timer", ".path")) else "active exited"
            if name in FAILED:
                state = "failed failed"
            elif name == "pithead-egress-sync.service":
                state = "inactive dead"
            if busy and name == "pithead-lan-check.service":
                state = "activating start"
                (self.box / (name + ".busy")).write_text(str(busy))
            (self.box / (name + ".state")).write_text(f"loaded {state}\n")
        (self.box / "unrelated.service.state").write_text("loaded failed failed\n")
        (self.box / ".env").write_text("CONTROL_DIR=" + str(self.box / "data/control"))

    def run_action(self, action, failure="", **extra):
        env = {
            **os.environ,
            "ROOT": str(ROOT),
            "SOURCES": " ".join(SOURCES),
            "ACTION": action,
            "PITHEAD_UNIT_DIR": str(self.box / "units"),
            "FAILURE": failure,
            "GC": "0",
            "DOWN_FAILS": "0",
            "RECORD": "",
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

    def unit_files(self):
        return sorted(p.name for p in (self.box / "units").iterdir() if p.suffix != ".lock")

    def state(self, name):
        return (self.box / (name + ".state")).read_text().strip()

    def drive(self, action, failure="", **extra):
        self.fresh()
        self.prepare(GROUPS.get(action, ALL_UNITS))
        return self.run_action(action, failure, **extra)

    def remaining(self):
        return sorted(p.name for p in self.box.glob("*.state"))

    def calls(self):
        path = self.box / "calls"
        return path.read_text() if path.exists() else ""

    def assert_removed(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.remaining(), ["unrelated.service.state"])
        self.assertEqual(self.unit_files(), [])
        self.assertNotIn("unrelated", self.calls())

    def test_active_and_failed_records_are_removed(self):
        for action in (*GROUPS, UNINSTALL):
            with self.subTest(action=action):
                result = self.drive(action)
                self.assert_removed(result)
                calls = self.calls()
                for name in GROUPS.get(action, ALL_UNITS):
                    self.assertIn("reset-failed " + name, calls)
                    self.assertEqual(f"stop {name}\n" in calls, name not in RUNNING_ONESHOTS)
                if action == UNINSTALL:
                    self.assertIn("Uninstalled.", result.stdout)
                    self.assertFalse((self.box / ".env").exists())

    def test_command_failures_cannot_report_removal(self):
        for action in (*GROUPS, UNINSTALL):
            failures = ["disable", "stop", "reset-failed", "daemon-reload", "list-units"]
            if any(name in RUNNING_ONESHOTS for name in GROUPS.get(action, ALL_UNITS)):
                failures.append("show")
            for failure in failures:
                with self.subTest(action=action, failure=failure):
                    result = self.drive(action, failure)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertNotIn("Uninstalled.", result.stdout)
                    if action == UNINSTALL:
                        self.assertTrue((self.box / ".env").exists())

    def test_only_a_bare_stub_is_not_a_record(self):
        for record, code in (
            ("not-found inactive dead", 0),
            ("not-found active exited", 1),
            ("not-found failed failed", 1),
            ("not-found activating auto-restart", 1),
            ("loaded inactive dead", 1),
        ):
            with self.subTest(record=record):
                result = self.drive("remove_tor_egress_boot_unit", RECORD=record)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertEqual("pithead-egress.service " + record in result.stdout, bool(code))

    def test_the_stub_an_installed_lan_guard_holds_is_not_waited_for(self):
        guard = GROUPS["remove_lan_guard_boot_unit"]
        for action in ("remove_tor_egress_boot_unit", "apply_tor_egress_firewall refresh"):
            with self.subTest(action=action):
                self.fresh()
                self.prepare(("pithead-egress.service", *guard))
                result = self.run_action(action)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(self.state("pithead-egress.service"), "not-found inactive dead")
                self.assertEqual(self.calls().count("list-units"), 1)
                self.assertEqual(self.unit_files(), sorted(guard))
                self.assertEqual({self.state(name) for name in guard}, {"loaded active exited"})

    def test_unit_unloaded_between_stop_and_reset_is_removed(self):
        for action in (*GROUPS, UNINSTALL):
            with self.subTest(action=action):
                self.assert_removed(self.drive(action, GC="1"))
                unloaded = (self.box / "unloaded").read_text().split()
                self.assertTrue(set(unloaded).isdisjoint(FAILED))

    def test_half_installed_pairs_are_removed(self):
        for action in OWNED_BY_CHECKOUT:
            trigger, service = GROUPS[action]
            for name, missing, live, owners in (
                (service, trigger, "not-found active waiting", (".", "current")),
                (trigger, service, "not-found failed failed", (".", "current", "unparseable")),
            ):
                cases = [(action, "", owner) for owner in owners]
                for verb, record, owner in (*cases, (action, live, "."), (UNINSTALL, live, ".")):
                    with self.subTest(name=name, verb=verb, record=record, owner=owner):
                        self.fresh()
                        self.prepare((name,), owner=owner)
                        if record:
                            (self.box / (missing + ".state")).write_text(record + "\n")
                        self.assert_removed(self.run_action(verb))
                        self.assertIn("disable --now " + trigger, self.calls())

    def test_lan_check_outlives_a_failed_shutdown_and_is_not_stopped(self):
        names = GROUPS["remove_lan_guard_check_units"]
        self.prepare(names, busy=3)
        result = self.run_action(UNINSTALL, DOWN_FAILS="1")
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

    def test_failed_removal_names_the_unit_and_a_retry_finishes(self):
        for call, warning in (
            ("stop pithead-egress.service", "egress-boot:stop-failed"),
            ("stop pithead-egress-check.service", "egress-check:stop-failed"),
            ("stop pithead-egress-sync.service", "egress-sync:stop-failed"),
            ("reset-failed pithead-lan-check.service", "lan-guard:check-removal-incomplete"),
            ("stop pithead-lan-guard.service", "uninstall stopped: pithead-lan-guard.service"),
            ("stop pithead-control.service", "control-runner:removal-incomplete"),
        ):
            with self.subTest(call=call):
                self.fresh()
                self.prepare(ALL_UNITS)
                (self.box / "fail_call").write_text(call)
                first = self.run_action(UNINSTALL)
                self.assertNotEqual(first.returncode, 0)
                self.assertIn(warning, first.stdout)
                self.assertNotIn("Uninstalled.", first.stdout)
                self.assertTrue((self.box / ".env").exists())
                self.assertIn(call.split()[1], self.unit_files())
                (self.box / "fail_call").unlink()
                retry = self.run_action(UNINSTALL)
                self.assert_removed(retry)
                self.assertIn("Uninstalled.", retry.stdout)

    def test_a_request_outliving_the_drain_is_reported_as_it_ends(self):
        for action, outcome in (
            ("provision_control_runner remove", "may leave no result"),
            ("control_runner_wait_idle", "keeps running"),
        ):
            with self.subTest(action=action):
                self.fresh()
                self.prepare(GROUPS["provision_control_runner remove"])
                (self.box / "data/control/.claim.1").touch()
                result = self.run_action(action)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(outcome, result.stdout)
                stopped = "stop pithead-control.service" in self.calls()
                self.assertEqual(stopped, action.endswith("remove"))

    def test_firewall_opt_out_fails_when_the_boot_unit_stays(self):
        for failure, code in (("", 0), ("disable", 1), ("stop", 1)):
            with self.subTest(failure=failure):
                self.fresh()
                self.prepare(GROUPS["remove_tor_egress_boot_unit"])
                result = self.run_action("apply_tor_egress_firewall refresh", failure)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                kept = (self.box / "units/pithead-egress.service").exists()
                self.assertEqual(kept, bool(code))

    def test_foreign_units_are_untouched(self):
        pairs = [(action, GROUPS[action]) for action in OWNED_BY_CHECKOUT]
        lone = [(action, names[:1]) for action, names in pairs if names[0].endswith(".path")]
        cases = [(*case, "sibling") for case in (*pairs, *lone)]
        for owner in ("deleted-checkout", "locked", "unparseable"):
            cases += [(*case, owner) for case in pairs]
        for action, names, owner in cases:
            with self.subTest(action=action, names=names, owner=owner):
                self.fresh()
                self.prepare(names, owner=owner)
                (self.box / "data/control").rmdir()
                (self.box / "sibling/data/control").chmod(0)
                result = self.run_action(action, CONTROL_DIR=str(self.box / "sibling/data/control"))
                self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)
                self.assertEqual(self.calls(), "")
                self.assertEqual(self.unit_files(), sorted(names))


if __name__ == "__main__":
    unittest.main()
