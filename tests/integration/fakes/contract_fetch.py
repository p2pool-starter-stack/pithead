import datetime
import email.utils
import json
import re
import subprocess
import sys
import time
import types

import requests

RETRY_BUDGET_S = 60.0
RETRY_MAX_DELAY_S = 16.0
REQUEST_TIMEOUT_S = 15.0


class RetryExhausted(requests.RequestException):
    pass


def retry_after(resp):
    value = str(resp.headers.get("Retry-After", "")).strip()
    if re.fullmatch(r"[0-9]+", value):
        return float(value)
    try:
        when = email.utils.parsedate_to_datetime(value)
    except (TypeError, ValueError, OverflowError):
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=datetime.UTC)
    return when.timestamp() - time.time()


def fetch(url, remaining):
    timeout = min(REQUEST_TIMEOUT_S, remaining)
    child = subprocess.run(  # noqa: S603
        [sys.executable, __file__, url, str(timeout)],
        capture_output=True,
        timeout=remaining,
    )
    if child.returncode:
        error = child.stderr.decode(errors="replace").strip()
        if child.returncode == 3:
            raise requests.ConnectionError(error)
        raise RuntimeError(
            f"the contract fetch process failed with exit status {child.returncode}: {error}"
        )
    head, _, content = child.stdout.partition(b"\n")
    return types.SimpleNamespace(**json.loads(head), content=content)


def get(url, budget=RETRY_BUDGET_S):
    started = time.monotonic()
    attempts = 0
    delay = 1.0
    problem = "gave no answer"
    while (remaining := budget - (time.monotonic() - started)) > 0:
        attempts += 1
        try:
            resp = fetch(url, remaining)
        except subprocess.TimeoutExpired:
            problem = "was still answering at the deadline"
            break
        except requests.RequestException as exc:
            problem = f"could not be reached ({exc})"
            wait = delay
        else:
            if time.monotonic() - started >= budget:
                problem = "answered too late"
                break
            if resp.status_code != 429 and resp.status_code < 500:
                return resp
            problem = (
                f"answered HTTP {resp.status_code} (throttled or unavailable, which says "
                f"nothing about the ref)"
            )
            requested = retry_after(resp)
            wait = delay if requested is None else min(max(requested, 1), RETRY_MAX_DELAY_S)
        if time.monotonic() - started + wait >= budget:
            break
        time.sleep(wait)
        delay = min(delay * 2, RETRY_MAX_DELAY_S)
    raise RetryExhausted(
        f"RigForge's raw host {problem} after {attempts} attempts "
        f"over {time.monotonic() - started:.1f}s"
    )


def main(url, timeout):
    try:
        resp = requests.get(url, timeout=float(timeout))
    except (requests.RequestException, ValueError) as exc:
        print(exc, file=sys.stderr)
        return 3
    head = {
        "status_code": resp.status_code,
        "headers": {"Retry-After": resp.headers.get("Retry-After", "")},
    }
    sys.stdout.buffer.write(json.dumps(head).encode() + b"\n" + resp.content)
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
