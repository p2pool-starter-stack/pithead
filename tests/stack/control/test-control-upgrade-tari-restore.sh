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

echo "== unit: restore_previous_stack stops a Tari wallet whose database a newer wallet opened (#2919) =="
upg_restore_wallet() {
    (
        cd "$SANDBOX" || exit
        rm -rf pithead-v9.9.9 pithead-v9.9.8 current wallet.calls
        mkdir -p pithead-v9.9.9 pithead-v9.9.8
        printf '#!/bin/sh\necho "up" >>"%s/wallet.calls"\nexit %s\n' "$SANDBOX" "${3:-0}" >pithead-v9.9.8/pithead
        chmod +x pithead-v9.9.8/pithead
        ln -sfn pithead-v9.9.8 current
        rm -f .tari-wallet-db-image
        case "${4:-}" in
        "") ;;
        unwritable) mkdir .tari-wallet-db-image ;;
        *) echo "$4" >.tari-wallet-db-image ;;
        esac
        wallet_line="$1"
        [ -z "$2" ] || printf '  tari-wallet:\n    image: %s\n' "$2" >pithead-v9.9.8/docker-compose.yml
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        log() { :; }
        warn() { echo "$*" >>"$SANDBOX/wallet.warn"; }
        : >"$SANDBOX/wallet.warn"
        docker() {
            case "$1 ${*: -1}" in
            "inspect tari-wallet") [ -n "$wallet_line" ] && echo "$wallet_line" ;;
            "stop tari-wallet") echo "stop" >>"$SANDBOX/wallet.calls" ;;
            "inspect tari")
                echo "Error: No such object: tari" >&2
                return 1
                ;;
            *) return 1 ;;
            esac
        }
        restore_previous_stack
        echo "rc=$?"
        cat "$SANDBOX/wallet.calls"
        grep -c "docker volume rm pithead_tari_wallet_db && rm -f $(cd .. && pwd -P)/.tari-wallet-db-image', then ./pithead up in" "$SANDBOX/wallet.warn"
        grep -o "Could not write .*run 'docker stop tari-wallet'" "$SANDBOX/wallet.warn" | sed 's|/.*/||'
        grep -o "pithead up; docker stop tari-wallet' to bring it back" "$SANDBOX/wallet.warn"
        cat "$SANDBOX/.tari-wallet-db-image" 2>/dev/null
    ) | sed 's/@sha256.*//' | tr '\n' ','
}
wallet_old="ghcr.io/tari-project/minotari_console_wallet:v6.0.1-pre.0-mainnet@sha256:6f1f"
wallet_new="ghcr.io/tari-project/minotari_console_wallet:v6.3.0-mainnet@sha256:f7ed"
stopped="rc=0,up,stop,1,${wallet_new%@*},"
assert_eq "a started newer wallet: previous stack up, then the wallet stopped with the way back named (#2919)" \
    "$(upg_restore_wallet "running $wallet_new" "$wallet_old")" "$stopped"
assert_eq "a newer wallet that exited is stopped too (#2919)" \
    "$(upg_restore_wallet "exited $wallet_new" "$wallet_old")" "$stopped"
assert_eq "the wallet is stopped even when the previous stack does not come up cleanly (#2919)" \
    "$(upg_restore_wallet "running $wallet_new" "$wallet_old" 1)" \
    "rc=0,up,stop,1,pithead up; docker stop tari-wallet' to bring it back,${wallet_new%@*},"
assert_eq "the wallet is stopped when the previous release's wallet cannot be read (#2919)" \
    "$(upg_restore_wallet "running $wallet_new" "")" "$stopped"
assert_eq "a newer wallet that never started leaves the previous one running (#2919)" \
    "$(upg_restore_wallet "created $wallet_new" "$wallet_old")" "rc=0,up,0,"
assert_eq "the same wallet on both releases keeps running (#2919)" \
    "$(upg_restore_wallet "running $wallet_old" "$wallet_old")" "rc=0,up,0,"
assert_eq "a host without a Tari wallet gets the plain restore (#2919)" \
    "$(upg_restore_wallet "" "$wallet_old")" "rc=0,up,0,"
assert_eq "a second failure before the new wallet starts still stops the previous one (#2919)" \
    "$(upg_restore_wallet "exited $wallet_old" "$wallet_old" 0 "$wallet_new")" "$stopped"
assert_eq "so does a second failure that only created the new wallet (#2919)" \
    "$(upg_restore_wallet "created $wallet_new" "$wallet_old" 0 "$wallet_new")" "$stopped"
assert_eq "and one whose wallet container is gone (#2919)" \
    "$(upg_restore_wallet "" "$wallet_old" 0 "$wallet_new")" "$stopped"
assert_eq "a database last changed by the previous release's own wallet keeps it running (#2919)" \
    "$(upg_restore_wallet "exited $wallet_old" "$wallet_old" 0 "$wallet_old")" "rc=0,up,0,${wallet_old%@*},"
assert_eq "a record that cannot be written still stops the wallet, and says so (#2919)" \
    "$(upg_restore_wallet "running $wallet_new" "$wallet_old" 0 unwritable 2>/dev/null)" \
    "rc=0,up,stop,1,Could not write .tari-wallet-db-image — if the next upgrade fails too, run 'docker stop tari-wallet',"
rmdir "$SANDBOX/.tari-wallet-db-image"
unset wallet_old wallet_new stopped
