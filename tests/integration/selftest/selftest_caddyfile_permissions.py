import contextlib
import fcntl
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

LIB = Path(__file__).resolve().parents[1] / "lib"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(LIB))

import access_log_retention  # noqa: E402
import caddyfile_permissions as probe  # noqa: E402

SERVER_WAIT = 30


class FakeStack:
    def __init__(self, commit="applied", slow=20):
        self.commit, self.slow = commit, slow
        self.password, self.posted, self.intent_status = "old-password", [], "none"

    def answer(self, argv, options):
        uri = argv[-1].split(":443", 1)[1]
        limit = float(argv[argv.index("--max-time") + 1])
        login = json.loads(options.splitlines()[0][len("user = ") :])
        data = [line[7:] for line in options.splitlines() if line.startswith("data = ")]
        body = json.loads(json.loads(data[0])) if data else None
        if uri == "/api/control/preview":
            self.posted.append(body["config"])
            self.staged = body["config"]["dashboard"]["auth"]["password"]
            if limit < self.slow:
                return 28, ""
            return 0, json.dumps({"id": "intent", "status": "previewed"}) + "\n200"
        if uri == "/api/control/commit":
            self.intent_status = self.commit
            if self.commit == "applied":
                self.password = self.staged
                Path("Caddyfile").unlink()
                Path("Caddyfile").write_text("replaced")
                Path("Caddyfile").chmod(0o644)
            if limit < self.slow:
                return 28, ""
            return 0, json.dumps({"id": "intent", "status": self.commit}) + "\n200"
        if not login.endswith(":" + self.password):
            return 0, "\n401"
        if uri.startswith("/api/control/result"):
            return 0, json.dumps({"status": self.intent_status}) + "\n200"
        config = {
            "dashboard": {"auth": {"username": "admin", "password": {"__secret__": True}}},
            "tari": {"wallet_address": "PASTE_TARI_ADDRESS"},
            "monero": {"mode": "local", "wallet_address": "explicit"},
            "_default_keys": ["tari.wallet_address", "monero.mode"],
        }
        return 0, json.dumps(config) + "\n200"

    def run(self, argv, **kwargs):
        code, out = self.answer(argv, kwargs["input"])
        return Mock(returncode=code, stdout=out)


def fake_client():
    client = access_log_retention.Caddy.__new__(access_log_retention.Caddy)
    client.good = "admin:old-password"
    client.bad = "admin:wrong-password"
    client.host, client.port = "example.invalid", "443"
    client.origin, client.curl = "https://example.invalid:443", "/usr/bin/curl"
    return client


class ProbeControls(unittest.TestCase):
    def setUp(self):
        self.previous = os.getcwd()
        self.work = tempfile.TemporaryDirectory()
        os.chdir(self.work.name)
        Path("Caddyfile").write_text("baseline")
        Path("Caddyfile").chmod(0o644)

    def tearDown(self):
        os.chdir(self.previous)
        self.work.cleanup()

    def drive(self, stack):
        output = io.StringIO()
        with (
            patch.object(probe, "Caddy", fake_client),
            patch.object(probe, "lock_path", return_value=Path(".pithead.lock")),
            patch.object(access_log_retention.subprocess, "run", side_effect=stack.run),
            patch.object(probe.time, "sleep"),
            contextlib.redirect_stdout(output),
        ):
            code = probe.run()
        return code, output.getvalue()

    def mode(self):
        return stat.S_IMODE(Path("Caddyfile").stat().st_mode)

    def test_delayed_preview_and_commit_complete_and_defaults_stay_unsent(self):
        stack = FakeStack(slow=SERVER_WAIT)
        self.assertEqual(self.drive(stack), (0, "caddyfile-permissions: complete\n"))
        self.assertEqual(self.mode(), 0o644)
        sent = stack.posted[0]
        self.assertNotIn("tari", sent)
        self.assertEqual(sent["monero"], {"wallet_address": "explicit"})
        self.assertNotIn("_default_keys", sent)

    def test_rejected_commit_restores_the_weakened_mode_without_a_traceback(self):
        code, output = self.drive(FakeStack(commit="rejected"))
        self.assertEqual(code, 1)
        self.assertEqual(output, "caddyfile-permissions: failed: GUI password commit must apply\n")
        self.assertEqual(self.mode(), 0o644)

    def test_cleanup_waits_for_the_stack_mutation_lock(self):
        checkout = Path("pithead-v9.9.9")
        checkout.mkdir()
        shutil.copy(ROOT / "pithead", checkout / "pithead")
        os.chdir(checkout)
        self.assertEqual(probe.lock_path(), Path(self.work.name).resolve() / ".pithead.lock")
        Path("Caddyfile").write_text("weakened")
        Path("Caddyfile").chmod(0o664)
        holder = os.open("../.pithead.lock", os.O_RDONLY | os.O_CREAT, 0o644)
        fcntl.flock(holder, fcntl.LOCK_EX)
        try:
            with patch.object(probe, "LOCK_WAIT", 0), patch.object(probe.time, "sleep"):
                with self.assertRaisesRegex(RuntimeError, "mutation lock stayed busy"):
                    probe.restore_mode()
            self.assertEqual(self.mode(), 0o664)
        finally:
            os.close(holder)
        probe.restore_mode()
        self.assertEqual(self.mode(), 0o644)

    def test_transport_and_file_failures_name_no_path(self):
        for error in (OSError("/srv/private/checkout"), subprocess.TimeoutExpired("curl", 1)):
            with self.subTest(error=type(error).__name__):
                output = io.StringIO()
                with (
                    patch.object(probe, "Caddy", side_effect=error),
                    contextlib.redirect_stdout(output),
                ):
                    self.assertEqual(probe.run(), 1)
                self.assertEqual(
                    output.getvalue(),
                    f"caddyfile-permissions: failed: {type(error).__name__}\n",
                )


if __name__ == "__main__":
    unittest.main()
