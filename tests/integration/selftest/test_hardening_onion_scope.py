import io
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1] / "lib/hardening_onion_state.py"
RUN = subprocess.run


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


class BenchRowsTests(unittest.TestCase):
    def test_running_state_row_must_pass_on_the_bench(self):
        import hardening_onion_fixture as fixture

        others = [name for name in fixture.BENCH_ROWS if name != fixture.RUNNING]
        passing = "".join(f"  ✓ {name}\n" for name in others)
        self.assertTrue(fixture.bench_rows(passing + f"  ✓ {fixture.RUNNING}\n")[0])
        self.assertFalse(fixture.bench_rows(passing + f"  ✗ {fixture.RUNNING}\n")[0])
        self.assertFalse(fixture.bench_rows(passing)[0])
        skipped = f"    - [missing] leg     {fixture.SKIP_LEG} (#424/#343)\n"
        self.assertFalse(fixture.bench_rows(passing + f"  ✓ {fixture.RUNNING}\n" + skipped)[0])


if __name__ == "__main__":
    unittest.main()
