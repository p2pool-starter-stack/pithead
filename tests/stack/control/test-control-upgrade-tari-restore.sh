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
        cd pithead-v9.9.9 || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        log() { :; }
        warn() { echo "WARN: $*"; }
        docker() { [ "$1 ${*: -1}" = "inspect tari" ] && [ -n "$tari_line" ] && echo "$tari_line"; }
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
unset tari5 tari6 restored kept
