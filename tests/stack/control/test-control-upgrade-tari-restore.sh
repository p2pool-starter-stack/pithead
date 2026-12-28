# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== unit: restore_previous_stack never restarts Tari under a newer major's one-way migration (#4393) =="
upg_restore_tari() {
    (
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current
        mkdir -p pithead-v9.9.9 pithead-v9.9.8
        printf '#!/bin/sh\necho "restored:$*"\n' >pithead-v9.9.8/pithead
        chmod +x pithead-v9.9.8/pithead
        ln -sfn pithead-v9.9.8 current
        tari_line="$1"
        [ -z "$2" ] || printf '  tari:\n    image: %s\n' "$2" >pithead-v9.9.8/docker-compose.yml
        tari_mode="${3:-}"
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        log() { :; }
        warn() { echo "WARN: $*"; }
        docker() {
            [ "$1 ${*: -1}" = "inspect tari" ] || return 1
            case "$tari_mode" in
            missing)
                echo "Error response from daemon: No such container: tari" >&2
                return 1
                ;;
            socket-gone)
                echo "failed to connect to the docker API at unix:///var/run/docker.sock: dial unix /var/run/docker.sock: connect: no such file or directory" >&2
                return 1
                ;;
            daemon-down)
                echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
                return 1
                ;;
            noisy)
                echo "Emulate Docker CLI using podman." >&2
                echo "$tari_line"
                ;;
            noisy-after)
                echo "$tari_line"
                echo "Emulate Docker CLI using podman." >&2
                ;;
            *) if [ -n "$tari_line" ]; then echo "$tari_line"; else
                echo "Error: No such object: tari" >&2
                return 1
            fi ;;
            esac
        }
        restore_previous_stack
        echo "rc=$?"
    ) | sed "s|$SANDBOX|SB|g" | tr '\n' ','
}
tari5="quay.io/tarilabs/minotari_node:v5.3.1-mainnet@sha256:824f"
tari6="ghcr.io/tari-project/minotari_node:v6.0.1-pre.0-mainnet@sha256:23ce"
restored="restored:up,rc=0,"
kept="WARN: The previous stack in SB/pithead-v9.9.8 was not restarted: this release started a newer Tari major, whose one-way database migration must not be interrupted. Do not stop or restart the stack while 'docker logs tari' shows the migration running; once it ends, run ./pithead upgrade in SB/pithead-v9.9.9.,rc=0,"
assert_eq "a started Tari 6 is left alone when the previous release ships Tari 5 (#4393)" \
    "$(upg_restore_tari "running $tari6" "$tari5")" "$kept"
assert_eq "a Tari 6 that exited part-way is left alone too (#4393)" \
    "$(upg_restore_tari "exited $tari6" "$tari5")" "$kept"
assert_eq "a started Tari is left alone when the previous release's Tari cannot be read (#4393)" \
    "$(upg_restore_tari "running $tari6" "")" "$kept"
assert_eq "a Tari 6 that was created but never started does not stop the restore (#4393)" \
    "$(upg_restore_tari "created $tari6" "$tari5")" "$restored"
assert_eq "a Tari 5 that the upgrade never replaced does not stop the restore (#4393)" \
    "$(upg_restore_tari "running $tari5" "$tari5")" "$restored"
assert_eq "the same Tari major on both releases does not stop the restore (#4393)" \
    "$(upg_restore_tari "running $tari6" "$tari6")" "$restored"
assert_eq "a host with no tari container still gets the restore (#4393)" \
    "$(upg_restore_tari "" "$tari5")" "$restored"
unknown="WARN: The previous stack in SB/pithead-v9.9.8 was not restarted: whether this release started a newer Tari major could not be checked (Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?), so restarting it could interrupt a one-way database migration. Do not go back to the previous release, and do not stop or restart the stack while 'docker logs tari' shows a migration running; once Docker responds and any migration has ended, run ./pithead upgrade in SB/pithead-v9.9.9.,rc=0,"
assert_eq "a Docker daemon failure on inspect does not restart the previous release (#4997)" \
    "$(upg_restore_tari "" "$tari5" daemon-down)" "$unknown"
assert_eq "a missing Docker socket is not read as a missing container (#4997)" \
    "$(upg_restore_tari "" "$tari5" socket-gone | grep -c 'could not be checked (failed to connect.*no such file or directory')" "1"
assert_eq "a stderr notice on a successful inspect does not hide a newer Tari major (#4997)" \
    "$(upg_restore_tari "running $tari6" "$tari5" noisy)" "$kept"
assert_eq "a stderr notice after a successful inspect does not hide a newer Tari major (#4997)" \
    "$(upg_restore_tari "running $tari6" "$tari5" noisy-after)" "$kept"
assert_eq "an explicit no-such-container inspect error still allows the restore (#4997)" \
    "$(upg_restore_tari "" "$tari5" missing)" "$restored"
unset tari5 tari6 restored kept
