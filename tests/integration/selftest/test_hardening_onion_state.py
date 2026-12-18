import importlib.util
import io
import json
import os
import runpy
import shlex
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1] / "lib/hardening_onion_state.py"
RUN = subprocess.run
spec = importlib.util.spec_from_file_location("onion_state", SOURCE)
state = importlib.util.module_from_spec(spec)
spec.loader.exec_module(state)


class OnionStateTests(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory()
        self.cwd = Path.cwd()
        self.root = Path(self.work.name).resolve()
        os.chdir(self.root)
        self.tor = self.root / "tor"
        self.tor.mkdir()
        self.env = self.root / ".env"
        self.marker = self.root / ".env.apply-incomplete"
        self.original = b"DASHBOARD_ONION_ADDRESS=placeholder\nOPAQUE_STATE=baseline\n"
        self.env.write_bytes(self.original)
        self.env.chmod(0o600)
        (self.root / "config.json").write_text("{}\n")
        self.mounts = []
        self.commands = []
        self.mock = patch.object(state.subprocess, "run", side_effect=self.docker)
        self.mocked = self.mock.start()

    def tearDown(self):
        self.mock.stop()
        os.chdir(self.cwd)
        self.work.cleanup()

    def docker(self, args, **_kwargs):
        self.commands.append(args)
        outputs = {"ps": "synthetic\n", "inspect": json.dumps([{"Mounts": self.mounts}])}
        return SimpleNamespace(stdout=outputs.get(args[1], ""))

    def save(self):
        with redirect_stdout(io.StringIO()) as output:
            state.save(str(self.tor))
        return Path(output.getvalue().strip())

    def mutate(self):
        self.env.write_text("synthetic generated state\n")
        target = self.tor / "dashboard"
        target.mkdir(exist_ok=True)
        (target / "key").write_text("generated identity\n")

    def restore(self, snapshot):
        metadata, target = state.load(snapshot)
        state.restore(snapshot, metadata, target)
        self.marker.unlink()
        state.verify(snapshot, metadata, target)

    def test_restore_marks_a_recreate_until_apply_clears_it(self):
        snapshot = self.save()
        self.mutate()
        metadata, target = state.load(snapshot)
        with patch.object(state, "atomic_copy", side_effect=OSError("injected failure")):
            with self.assertRaises(OSError):
                state.restore(snapshot, metadata, target)
        self.assertEqual(self.marker.read_bytes(), b"")
        self.assertEqual(self.marker.stat().st_mode & 0o777, 0o600)
        self.assertEqual(
            [self.marker.stat().st_uid, self.marker.stat().st_gid],
            [self.env.stat().st_uid, self.env.stat().st_gid],
        )
        self.marker.write_text("rearm-sync-gate\n")
        state.restore(snapshot, metadata, target)
        self.assertEqual(self.marker.read_text(), "rearm-sync-gate\n")
        with redirect_stderr(io.StringIO()) as output:
            with self.assertRaisesRegex(ValueError, "differs"):
                state.verify(snapshot, metadata, target)
        self.assertEqual(output.getvalue(), "hardening onion baseline differs: recreate-pending\n")
        self.marker.unlink()
        state.verify(snapshot, metadata, target)
        self.marker.symlink_to(self.root / "absent")
        with self.assertRaisesRegex(ValueError, "unsafe recreate marker"):
            state.restore(snapshot, metadata, target)
        self.assertFalse((self.root / "absent").exists())

    def test_absent_identity_and_entire_env_restore_idempotently(self):
        snapshot = self.save()
        self.assertEqual(snapshot.parent, self.root / "backups")
        self.assertEqual(snapshot.stat().st_mode & 0o777, 0o700)
        self.mutate()
        self.restore(snapshot)
        self.restore(snapshot)
        self.assertEqual(self.env.read_bytes(), self.original)
        self.assertFalse((self.tor / "dashboard").exists())
        self.assertTrue((snapshot / "quarantine/key").is_file())
        self.assertEqual((snapshot / "env").read_bytes(), self.original)
        with patch.object(state.sys, "argv", ["state", "cleanup", str(snapshot)]):
            state.main()
        self.assertFalse(snapshot.exists())

    def test_historical_disabled_identity_is_restored_with_metadata(self):
        (target := self.tor / "dashboard").mkdir(mode=0o700)
        (target / "key").write_text("original identity\n")
        (target / "key").chmod(0o600)
        original = state.identity(target)
        snapshot = self.save()
        self.mutate()
        self.restore(snapshot)
        self.assertEqual(state.identity(target), original)
        self.assertEqual(self.env.read_bytes(), self.original)

    def test_mount_overlap_and_failed_inventory_refuse_snapshot(self):
        self.mounts = [{"Type": "bind", "Source": str(self.root)}]
        with self.assertRaisesRegex(ValueError, "overlaps"):
            self.save()
        self.mocked.side_effect = subprocess.CalledProcessError(1, ["synthetic"])
        with self.assertRaises(subprocess.CalledProcessError):
            self.save()
        self.assertEqual(self.env.read_bytes(), self.original)

    def test_tmpfs_has_no_host_source_and_does_not_expose_snapshot(self):
        (mounted := self.root / "mounted").mkdir()
        self.mounts = [
            {"Type": "tmpfs", "Source": "", "Destination": "/tmp"},  # noqa: S108
            {"Type": "bind", "Source": str(mounted)},
        ]
        self.assertTrue(self.save().is_dir())

    def test_symlink_identity_and_damaged_snapshot_are_refused(self):
        (self.tor / "dashboard").symlink_to(self.root, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "inode"):
            self.save()
        (self.tor / "dashboard").unlink()
        snapshot = self.save()
        (snapshot / "env").write_text("damaged\n")
        with self.assertRaisesRegex(ValueError, "damaged"):
            state.load(snapshot)
        self.assertTrue(snapshot.exists())

    def test_unsafe_backups_are_refused_on_save_and_load(self):
        (backups := self.root / "backups").mkdir(mode=0o700)
        for mode in (0o777, 0o775):
            backups.chmod(mode)
            with self.assertRaisesRegex(ValueError, "unsafe recovery"):
                self.save()
        backups.chmod(0o755)
        snapshot = self.save()
        backups.chmod(0o777)
        with self.assertRaisesRegex(ValueError, "unsafe recovery"):
            state.load(snapshot)
        backups.chmod(0o700)
        preserved = backups.rename(self.root / "preserved-backups")
        backups.symlink_to(preserved, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "noncanonical"):
            state.load(snapshot)
        self.assertTrue((preserved / snapshot.name).is_dir())
        backups.unlink()
        preserved.rename(backups)
        config, info = state.configuration(self.root)
        wrong = SimpleNamespace(st_uid=info.st_uid + 1, st_gid=info.st_gid)
        with patch.object(state, "configuration", return_value=(config, wrong)):
            with self.assertRaisesRegex(ValueError, "unsafe recovery"):
                self.save()
        state.shutil.rmtree(backups)
        backups.symlink_to(self.tor, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "unsafe recovery"):
            self.save()

    def test_snapshot_outside_checkout_or_backups_is_refused(self):
        snapshot = self.save()
        other = self.root / "other"
        other.mkdir()
        relocated = snapshot.rename(other / snapshot.name)
        with self.assertRaisesRegex(ValueError, "unprotected"):
            state.load(relocated)

    def test_legacy_checkout_root_snapshot_can_be_cleaned(self):
        legacy = (snapshot := self.save()).rename(self.root / snapshot.name)
        metadata, target = state.load(legacy)
        state.verify(legacy, metadata, target)
        with patch.object(state.sys, "argv", ["state", "cleanup", str(legacy)]):
            state.main()
        self.assertFalse(legacy.exists())

    def test_partial_restore_keeps_backup_and_can_resume(self):
        snapshot = self.save()
        self.mutate()
        with patch.object(state, "atomic_copy", side_effect=OSError("injected failure")):
            with self.assertRaises(OSError):
                self.restore(snapshot)
        self.assertEqual((snapshot / "env").read_bytes(), self.original)
        self.assertTrue((snapshot / "quarantine/key").is_file())
        self.assertEqual(snapshot.parent, self.root / "backups")
        self.restore(snapshot)
        self.assertEqual(self.env.read_bytes(), self.original)
        self.assertFalse((self.tor / "dashboard").exists())

    def test_unrelated_env_corruption_prevents_verification_and_cleanup(self):
        snapshot = self.save()
        self.mutate()
        metadata, target = state.load(snapshot)
        state.restore(snapshot, metadata, target)
        self.marker.unlink()
        self.env.write_bytes(self.original + b"EXTRA=corruption\n")
        with redirect_stderr(io.StringIO()) as output:
            with self.assertRaisesRegex(ValueError, "differs"):
                state.verify(snapshot, metadata, target)
        self.assertEqual(
            output.getvalue(), "hardening onion baseline differs: environment-content\n"
        )
        with patch.object(state.sys, "argv", ["state", "cleanup", str(snapshot)]):
            with self.assertRaisesRegex(ValueError, "invalid"):
                state.main()
        self.assertTrue(snapshot.exists())

    def test_missing_or_nonregular_environment_reports_type_without_reading(self):
        snapshot = self.save()
        metadata, target = state.load(snapshot)
        self.env.unlink()
        for kind in ("missing", "symlink", "directory"):
            with self.subTest(kind=kind):
                if kind == "symlink":
                    self.env.symlink_to(self.root / "absent")
                elif kind == "directory":
                    self.env.mkdir()
                with redirect_stderr(io.StringIO()) as output:
                    with self.assertRaisesRegex(ValueError, "differs"):
                        state.verify(snapshot, metadata, target)
                self.assertEqual(
                    output.getvalue(), "hardening onion baseline differs: environment-type\n"
                )
                self.assertTrue(snapshot.is_dir())
                if self.env.is_symlink():
                    self.env.unlink()
                elif self.env.is_dir():
                    self.env.rmdir()

    def test_shell_restore_reports_first_failed_stage_and_retains_snapshot(self):
        stages = ["restore", "apply", "tor-start", "health", "verify", "units", "cleanup"]
        script = r"""
INTEGRATION_RUN_SUITE=1
source "$1"
HARDENING_ONION_SNAPSHOT=protected-copy BASELINE_CONFIG=synthetic
quote_arg() { printf '%s' "$1"; }
invoke() {
    echo "$1" >>"$EVENTS"
    case " $FAIL " in *" $1 "*) return 1 ;; esac
}
rx() {
    case "$*" in
        *' restore '*) invoke restore ;;
        *' verify '*) invoke verify ;;
        *' cleanup '*) invoke cleanup ;;
        'docker compose up -d tor') invoke tor-start ;;
        *) return 99 ;;
    esac
}
push_config() { invoke config; }
pithead() { invoke apply; }
wait_status_ok() { invoke health; }
_remove_control_units() { invoke units; }
it_step() { printf '%s\n' "$*"; }
hardening_onion_restore && exit 98
[ "$HARDENING_ONION_SNAPSHOT" = protected-copy ]
"""
        for index, stage in enumerate(stages):
            with self.subTest(stage=stage):
                events = self.root / "events"
                events.unlink(missing_ok=True)
                run = RUN(  # noqa: S603
                    [
                        "bash",
                        "-c",
                        script,
                        "test",
                        str(SOURCE.with_name("hardening-onion-state.sh")),
                    ],  # noqa: S607
                    env={**os.environ, "FAIL": stage, "EVENTS": str(events)},
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(run.returncode, 0, run.stderr)
                expected = stages[: index + 1]
                if stage in stages[:5]:
                    expected.append("units")
                self.assertEqual(events.read_text().splitlines(), expected)
                self.assertEqual(
                    run.stdout.strip(),
                    f"hardening onion restore failed at {stage}; protected recovery copies retained",
                )
        events = self.root / "events"
        events.unlink(missing_ok=True)
        run = RUN(  # noqa: S603
            [
                "bash",
                "-c",
                script,
                "test",
                str(SOURCE.with_name("hardening-onion-state.sh")),
            ],  # noqa: S607
            env={**os.environ, "FAIL": "apply units", "EVENTS": str(events)},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(events.read_text().splitlines(), ["restore", "apply", "units"])
        self.assertEqual(
            run.stdout.strip(),
            "hardening onion restore failed at apply; protected recovery copies retained",
        )

    def test_legacy_checkout_clean_preserves_unreadable_recovery_copies(self):
        command = next(
            line.strip().split(" && ")[0]
            for line in SOURCE.parents[1].joinpath("e2e.sh").read_text().splitlines()
            if line.strip().startswith("git -C '$E2E_DIR' clean ")
        )
        args = [str(self.root) if part == "$E2E_DIR" else part for part in shlex.split(command)]
        exclusion = args.index("/.hardening-onion-*/")
        del args[exclusion - 1 : exclusion + 1]
        RUN(["git", "init", "-q", str(self.root)], check=True, capture_output=True)  # noqa: S603, S607
        recovery = self.root / "backups/.hardening-onion-synthetic"
        recovery.parent.mkdir()
        recovery.mkdir(mode=0o700)
        (recovery / "env").write_bytes(self.original)
        (recovery / "env").chmod(0o600)
        recovery.chmod(0)
        (self.root / "cruft").write_text("disposable")
        try:
            run = RUN(args, capture_output=True, text=True, check=False)  # noqa: S603
        finally:
            recovery.chmod(0o700)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual((recovery / "env").read_bytes(), self.original)
        self.assertEqual((recovery / "env").stat().st_mode & 0o777, 0o600)
        self.assertFalse((self.root / "cruft").exists())


class ScopeStopped(Exception):
    pass


class CheckerScopeTests(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory()
        self.addCleanup(self.work.cleanup)
        self.cwd = Path.cwd()
        self.root = Path(self.work.name)
        os.chdir(self.root)
        self.addCleanup(os.chdir, self.cwd)
        self.git("init", "-q")
        self.write_commit("README.md")
        self.git("update-ref", "refs/remotes/origin/develop", "HEAD")
        self.write_commit("lane-runtime.py")
        self.git("branch", "lane-base")
        self.write_commit("tests/integration/run.sh")
        for source in [SOURCE, *SOURCE.parents[3].glob("lib/pithead/[15]0-[ic]*.sh")]:
            target = Path(source.relative_to(SOURCE.parents[3]))
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(source.read_bytes())

    def git(self, *args):
        return RUN(
            [
                "git",
                "-c",
                "user.name=scope-test",
                "-c",
                "user.email=scope-test",
                "-c",
                "commit.gpgsign=false",
                *args,
            ],
            check=True,
            capture_output=True,
            text=True,
        )

    def write_commit(self, name):
        path = Path(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("fixture\n")
        self.git("add", name)
        self.git("commit", "-qm", "scope fixture")

    def check_scope(self, *args):
        output = io.StringIO()

        def run_git_or_stop(command, **kwargs):
            if command[0] == "git":
                return RUN(command, **kwargs)
            raise ScopeStopped

        script = SOURCE.parents[1] / "selftest/hardening_onion.py"
        with (
            patch.object(sys, "argv", [str(script), *args]),
            patch("subprocess.run", side_effect=run_git_or_stop),
            redirect_stdout(output),
            self.assertRaises(ScopeStopped),
        ):
            runpy.run_path(str(script), run_name="__main__")
        return output.getvalue()

    def test_explicit_lane_base_excludes_inherited_lane_changes(self):
        self.assertIn("PASS  C1", self.check_scope("--base-ref", "lane-base"))
        self.assertIn("FAIL  C1", self.check_scope())

    def test_proof_manifest_registration_is_in_scope(self):
        self.write_commit("tests/proof-manifest.json")
        self.assertIn("PASS  C1", self.check_scope("--base-ref", "lane-base"))

    def test_lane_base_still_rejects_outside_scope(self):
        self.write_commit("unrelated.py")
        self.assertIn("FAIL  C1", self.check_scope("--base-ref", "lane-base"))

    def test_missing_base_ref_fails(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.check_scope("--base-ref", "missing-base")


if __name__ == "__main__":
    unittest.main()
