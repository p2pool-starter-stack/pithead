#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
echo "== a SIGTERM during the deploy restores only after the deploy ends (#2605) =="
python3 - <<'PY'
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time

INTEGRATION = Path('tests/integration').resolve()

DRIVER = r'''
set -uo pipefail
set -- candidate
source "$CASE_ROOT/e2e.sh"
MODE=targeted KEEP=0 E2E_DIR="$CASE_ROOT" CHAIN_SERVICES='' SSH_OPTS=()
BENCH_HOST=fixture RIG_LOCK_PARENT_ACTOR=''
[ "$TRANSPORT" = ssh ] || BENCH_HOST=localhost RIG_LOCK_PARENT_ACTOR=fixture
preflight() { :; }
provision() { :; }
backup_stack() { :; }
wallet_fixture_capture() { :; }
borrow_miner() { :; }
parent_lock_checkpoint() { :; }
prepare_rotate_onion_fixture() { :; }
chain_snapshot() { :; }
wait_bench_healthy() { :; }
wait_synced() { :; }
run_harness() { printf 'continued\n' >>"$CASE_ROOT/events"; }
restore_all() {
    printf 'restore-ready\n' >>"$CASE_ROOT/events"
    cat "$CASE_ROOT/restore-release" >/dev/null
    printf 'restore-done\n' >>"$CASE_ROOT/events"
}
trap() {
    if [ "$*" = " TERM" ] && [ "${FUNCNAME[1]-}" = e2e_exit ]; then
        printf 'unwind-term\n' >>"$CASE_ROOT/events"
        kill -TERM "$$"
    fi
    builtin trap "$@"
}
main
'''

PITHEAD = '''#!/usr/bin/env bash
echo deploy-ready >>"$CASE_ROOT/events"
cat "$CASE_ROOT/deploy-release" >/dev/null
echo deploy-done >>"$CASE_ROOT/events"
exit "$DEPLOY_RC"
'''


def release(root, name, process):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        try:
            fd = os.open(root / name, os.O_WRONLY | os.O_NONBLOCK)
        except OSError:
            assert process.poll() is None, 'exited before release'
            time.sleep(0.01)
        else:
            os.write(fd, b'release')
            os.close(fd)
            return
    raise AssertionError('timed out releasing ' + name)


def wait_for(events, marker, process):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if marker in events.read_text().splitlines():
            return
        if process.poll() is not None:
            raise AssertionError(f'exited {process.returncode} before {marker}')
        time.sleep(0.01)
    raise AssertionError(f'timed out before {marker}')


source = '\n'.join(
    f'HERE="{INTEGRATION}"' if line.startswith('HERE=') else line
    for line in (INTEGRATION / 'e2e.sh').read_text().splitlines()
    if line != 'main'
)
for transport in ('local', 'ssh'):
    for cancelled, deploy_rc in ((False, 0), (False, 23), (True, 0), (True, 23)):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            events = root / 'events'
            events.touch()
            for name in ('deploy-release', 'restore-release'):
                os.mkfifo(root / name)
            (root / 'e2e.sh').write_text(source + '\n')
            stubs = {
                'pithead': PITHEAD,
                'docker': '#!/usr/bin/env bash\nexit 0\n',
                'ssh': '#!/usr/bin/env bash\necho ssh >>"$CASE_ROOT/events"\nexec bash -c "${!#}"\n',
            }
            for name, text in stubs.items():
                (root / name).write_text(text)
                (root / name).chmod(0o755)
            env = dict(os.environ, CASE_ROOT=tmp, TRANSPORT=transport,
                       DEPLOY_RC=str(deploy_rc), PATH=tmp + ':' + os.environ['PATH'])
            with (root / 'output').open('w+') as output:
                process = subprocess.Popen(['bash', '-c', DRIVER], env=env,
                                           stdout=output, stderr=output,
                                           start_new_session=True)
                try:
                    wait_for(events, 'deploy-ready', process)
                    if cancelled:
                        process.send_signal(signal.SIGTERM)
                        time.sleep(0.1)
                        assert 'restore-ready' not in events.read_text(), 'restore overlaps deploy'
                        process.send_signal(signal.SIGTERM)
                    release(root, 'deploy-release', process)
                    wait_for(events, 'restore-ready', process)
                    process.send_signal(signal.SIGTERM)
                    release(root, 'restore-release', process)
                    rc = process.wait(timeout=20)
                    rows = events.read_text().splitlines()
                    assert rows.index('deploy-done') < rows.index('restore-ready'), rows
                    assert rows.count('restore-ready') == rows.count('restore-done') == 1, rows
                    assert transport == 'local' or 'ssh' in rows, rows
                    assert rows.count('unwind-term') == 1, rows
                    if cancelled:
                        assert rc == 143 and 'continued' not in rows, (rc, rows)
                    elif deploy_rc:
                        assert rc != 0 and 'continued' not in rows, (rc, rows)
                    else:
                        assert rc == 0 and 'continued' in rows, (rc, rows)
                except Exception:
                    output.seek(0)
                    print(output.read())
                    raise
                finally:
                    if process.poll() is None:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait()
            print(f'PASS: {transport} cancel={cancelled} deploy_rc={deploy_rc}')
PY
