import json
import os
import socket
import sys
from concurrent.futures import ThreadPoolExecutor

count, length, tag = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
host = os.environ.get("PROXY_HOST", "127.0.0.1")
port = int(os.environ.get("STRATUM_PORT") or os.environ.get("PROXY_STRATUM_PORT") or "3333")
password = os.environ.get("PROXY_STRATUM_PASSWORD") or "x"


def login(index):
    rig_id = (f"{tag}-{index:05d}-" + "r" * length)[:length]
    request = {
        "id": 1,
        "jsonrpc": "2.0",
        "method": "login",
        "params": {
            "login": "pithead-proxy-workers-probe",
            "pass": password,
            "agent": "pithead-proxy-workers-probe",
            "rigid": rig_id,
            "algo": ["rx/0"],
        },
    }
    try:
        with socket.create_connection((host, port), timeout=5) as connection:
            connection.sendall((json.dumps(request) + "\n").encode())
            connection.settimeout(2)
            try:
                reply = connection.recv(4096)
            except OSError:
                return "silent"
    except OSError:
        return "failed"
    return "forbidden" if b"Forbidden" in reply else "replied" if reply else "silent"


with ThreadPoolExecutor(max_workers=50) as pool:
    results = list(pool.map(login, range(count)))
print(
    f"logins={len(results)} replied={results.count('replied')} "
    f"silent={results.count('silent')} failed={results.count('failed')} "
    f"forbidden={results.count('forbidden')}"
)
sys.exit(0 if results.count("failed") == 0 and results.count("forbidden") == 0 else 1)
