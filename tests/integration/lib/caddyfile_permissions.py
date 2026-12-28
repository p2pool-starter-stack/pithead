import fcntl
import json
import os
import secrets
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

from access_log_retention import Caddy, require

SERVER_WAIT_TIMEOUT = 45
LOCK_WAIT = 300


def wait_result(client, intent, logins, exclude=None):
    deadline = time.monotonic() + 240
    while time.monotonic() < deadline:
        for login in logins:
            client.good = login
            try:
                code, body = client.request("/api/control/result?id=" + intent)
            except (RuntimeError, subprocess.TimeoutExpired):
                continue
            if code not in (200, 202):
                continue
            result = json.loads(body)
            if result.get("status") not in ("pending", exclude):
                return result
        time.sleep(3)
    raise RuntimeError("GUI credential rotation did not settle within 240 seconds")


def drop_path(node, keys):
    if not isinstance(node, dict) or keys[0] not in node:
        return
    if len(keys) == 1:
        del node[keys[0]]
        return
    drop_path(node[keys[0]], keys[1:])
    if node[keys[0]] == {}:
        del node[keys[0]]


def lock_path():
    result = subprocess.run(
        ["/bin/bash", "-c", "cd -P . && source ./pithead >/dev/null 2>&1 && mutation_lock_path"],
        capture_output=True,
        text=True,
        timeout=30,
        check=True,
    )
    return Path(result.stdout)


def restore_mode(path=Path("Caddyfile")):
    fd = os.open(lock_path(), os.O_RDONLY | os.O_CREAT, 0o644)
    try:
        deadline = time.monotonic() + LOCK_WAIT
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                require(time.monotonic() < deadline, "the mutation lock stayed busy during cleanup")
                time.sleep(3)
        if stat.S_IMODE(path.stat().st_mode) != 0o644:
            path.chmod(0o644)
    finally:
        os.close(fd)


def rotate(client, old_login, new_login, intent, commit):
    Path("Caddyfile").chmod(0o664)
    try:
        code, _ = client.request("/api/control/commit", payload=commit, timeout=SERVER_WAIT_TIMEOUT)
        require(code in (200, 202, 502, 503, 504), "GUI password commit must be accepted")
    except subprocess.TimeoutExpired:
        pass
    except RuntimeError as exc:
        if str(exc) != "Caddy transport failed":
            raise
    result = wait_result(client, intent, [new_login, old_login], exclude="previewed")
    require(result.get("status") == "applied", "GUI password commit must apply")
    require(
        stat.S_IMODE(Path("Caddyfile").stat().st_mode) == 0o644,
        "GUI credential rotation must normalize Caddyfile to 0644",
    )


def main():
    client = Caddy()
    old_login = client.good
    code, body = client.request("/api/config")
    require(code == 200, "authenticated GUI configuration must load")
    proposed = json.loads(body)
    password = secrets.token_urlsafe(24)
    new_login = proposed["dashboard"]["auth"]["username"] + ":" + password
    for dotted in proposed.pop("_default_keys", []):
        drop_path(proposed, dotted.split("."))
    proposed.setdefault("dashboard", {}).setdefault("auth", {})["password"] = password
    code, body = client.request(
        "/api/control/preview", payload={"config": proposed}, timeout=SERVER_WAIT_TIMEOUT
    )
    require(code in (200, 202), "GUI password preview must be accepted")
    preview = json.loads(body)
    intent = preview["id"]
    if preview.get("status") == "pending":
        preview = wait_result(client, intent, [old_login])
    require(preview.get("status") == "previewed", "GUI password preview must succeed")
    commit = {"id": intent}
    if preview.get("destructive"):
        commit["confirm"] = "APPLY"
    if preview.get("approval_required"):
        commit.update(approve=True, payout_suffixes={})
    try:
        rotate(client, old_login, new_login, intent, commit)
    finally:
        restore_mode()
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        try:
            client.good = new_login
            new_code, _ = client.request("/api/config")
            client.good = old_login
            old_code, _ = client.request("/api/config")
            if new_code == 200 and old_code == 401:
                print("caddyfile-permissions: complete")
                return
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        time.sleep(3)
    raise RuntimeError("Caddy must accept the new GUI password and reject the old password")


def run():
    try:
        main()
    except RuntimeError as exc:
        print("caddyfile-permissions: failed: " + str(exc)[:200])
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        print("caddyfile-permissions: failed: " + type(exc).__name__)
    else:
        return 0
    return 1


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("caddyfile-permissions: terminated"))
    sys.exit(run())
