#!/usr/bin/env python3
import os
import re
import signal
import subprocess
import sys
import time

DEFAULT_MEMORY_MIB = "3584"
NO_FOLLOW = ("tests/os/run.sh", "tests/stack/run.sh")
NUMBER = re.compile(r"[1-9][0-9]{0,8}")
HINT = 'put "# shellcheck source=/dev/null" above source lines that follow another linted file'


def refuse(message):
    print(f"shellcheck-budget: {message}", file=sys.stderr)
    return 2


def live_peak_kib(pid):
    try:
        with open(f"/proc/{pid}/status", encoding="ascii", errors="replace") as status:
            for line in status:
                if line.startswith("VmHWM:"):
                    return int(line.split()[1])
    except OSError:
        pass
    return 0


def stop(pid):
    os.kill(pid, signal.SIGTERM)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if os.wait4(pid, os.WNOHANG)[0]:
            return
        time.sleep(0.1)
    os.kill(pid, signal.SIGKILL)
    os.wait4(pid, 0)


def main(argv):
    if len(argv) < 2:
        return refuse("usage: shellcheck-budget.py <budget-seconds> <file> [command ...]")
    budget, file, command = argv[0], argv[1], argv[2:]
    memory = os.environ.get("SHELLCHECK_FILE_MEMORY_MIB") or DEFAULT_MEMORY_MIB
    if not NUMBER.fullmatch(budget):
        return refuse(f"budget must be a positive integer of seconds, got [{budget}]")
    if not NUMBER.fullmatch(memory):
        return refuse(
            f"SHELLCHECK_FILE_MEMORY_MIB must be a positive integer of MiB, got [{memory}]"
        )
    if not command:
        follow = [] if file in NO_FOLLOW else ["-x"]
        command = ["shellcheck", *follow, "--severity=warning", file]
    limit = None
    if file != "pithead" and sys.platform == "linux":
        limit = int(memory) * 1024

    def past(what):
        print(
            f"lint-sh: {file} held the pinned shellcheck past its {what} budget; {HINT}",
            file=sys.stderr,
        )
        return 1

    deadline = time.monotonic() + int(budget)
    child = subprocess.Popen(command)  # noqa: S603
    while True:
        pid, status, usage = os.wait4(child.pid, os.WNOHANG)
        if pid:
            break
        over = None
        if time.monotonic() >= deadline:
            over = f"{budget} second"
        if limit is not None and live_peak_kib(child.pid) > limit:
            over = f"{memory} MiB"
        if over:
            stop(child.pid)
            child.returncode = 1
            return past(over)
        time.sleep(0.1)
    code = child.returncode = os.waitstatus_to_exitcode(status)
    if limit is not None and usage.ru_maxrss > limit:
        return past(f"{memory} MiB")
    if code < 0:
        allowed = f"{budget} second" if limit is None else f"{budget} second and {memory} MiB"
        print(
            f"lint-sh: {file}: the pinned shellcheck was killed by signal {-code}; its budget is {allowed}",
            file=sys.stderr,
        )
        return 128 - code
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
