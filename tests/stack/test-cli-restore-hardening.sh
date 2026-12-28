# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== black-box: administrative restore stages and constrains archives =="
build_backup_sandbox
CR="$SANDBOX/cli-restore"
ROOTS="$CR/roots"
mkdir -p "$ROOTS/${BK#/}/data/tor" "$ROOTS/${BK#/}/data/dashboard" "$CR/tmp"
cp "$BK/config.json" "$BK/.env" "$ROOTS/${BK#/}/"
printf 'CADDY-SAFE\n' >"$ROOTS/${BK#/}/Caddyfile"
printf 'KEY-SAFE\n' >"$ROOTS/${BK#/}/data/tor/hs_ed25519_secret_key"
printf 'DB-SAFE\n' >"$ROOTS/${BK#/}/data/dashboard/dashboard.db"
chmod 644 "$ROOTS/${BK#/}/config.json" "$ROOTS/${BK#/}/.env" \
    "$ROOTS/${BK#/}/Caddyfile" "$ROOTS/${BK#/}/data/tor/hs_ed25519_secret_key" \
    "$ROOTS/${BK#/}/data/dashboard/dashboard.db"
CR_ARCHIVE="$CR/valid.tar.gz"
cr_archive() {
    tar -czf "$1" -C "$ROOTS" "${BK#/}/config.json" "${BK#/}/.env" "${BK#/}/Caddyfile" "${BK#/}/data/tor" "${BK#/}/data/dashboard"
}
cr_archive "$CR_ARCHIVE"

# Staging derives files privately: it must not refresh the live wallet sidecar before commit.
printf 'LIVE-WALLET-SIDECAR\n' >"$BK/data/tari-wallet-secret.env"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" run_sourced "$BK" eval 'RESTORE_STAGE_DIR=$(mktemp -d); trap restore_discard_stage EXIT; restore_stage_archive "$CR_ARCHIVE" 0 ""' 2>&1)"
assert_rc "restore stages derived files successfully" "$?" 0
assert_eq "staging leaves the live wallet sidecar untouched" "$(cat "$BK/data/tari-wallet-secret.env")" LIVE-WALLET-SIDECAR

cat >"$BK/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$*" in
"compose ps --status "*)
    n=0
    [ -z "${PS_COUNT:-}" ] || { [ ! -f "$PS_COUNT" ] || n=$(cat "$PS_COUNT"); n=$((n + 1)); printf '%s' "$n" >"$PS_COUNT"; }
    { [ -z "${ACTIVE_AFTER_PS_COUNT:-}" ] || [ "$n" -gt "$ACTIVE_AFTER_PS_COUNT" ]; } &&
        [ "$*" = "compose ps --status ${STACK_STATUS:-stopped} -q" ] && echo cid123
    ;;
esac
exit 0
EOF
chmod +x "$BK/bin/docker"

out="$(cd "$BK" && STACK_STATUS=paused PATH="$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "restore refuses a paused service" "$?" 1
assert_contains "live restore names the stop requirement" "$out" "pithead down"
assert_not_contains "pre-commit refusal does not claim an unfinished restore" "$out" "Restore did not finish"

printf 'CADDY-LIVE\n' >"$BK/Caddyfile"
rm -f "$CR/ps.count"
out="$(cd "$BK" && PS_COUNT="$CR/ps.count" ACTIVE_AFTER_PS_COUNT=3 STACK_STATUS=running PATH="$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "restore rechecks service state under its lock" "$?" 1
assert_eq "late service start prevents commit" "$(cat "$BK/Caddyfile")" CADDY-LIVE

mkdir -p "$ROOTS/${SANDBOX#/}"
printf ATTACK >"$ROOTS/${SANDBOX#/}/victim"
tar -czf "$CR/outside.tar.gz" -C "$ROOTS" "${BK#/}/config.json" "${BK#/}/.env" "${SANDBOX#/}/victim"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/outside.tar.gz" 2>&1)"
assert_rc "restore rejects a regular member outside its destination set" "$?" 1
assert_contains "outside-member refusal names the boundary" "$out" "outside this appliance"

mkdir "$CR/swap-bin"
cat >"$CR/swap-bin/cp" <<'EOF'
#!/usr/bin/env bash
/bin/cp "$@" || exit
[ "${1:-}" != -- ] || shift
[ "$1" != "$SNAPSHOT_SOURCE" ] || { /bin/cp "$SWAP_ARCHIVE" "$SNAPSHOT_SOURCE"; : >"$SWAP_MARKER"; }
EOF
chmod +x "$CR/swap-bin/cp"
out="$(cd "$BK" && SNAPSHOT_SOURCE="$CR_ARCHIVE" SWAP_ARCHIVE="$CR/outside.tar.gz" SWAP_MARKER="$CR/swapped" PATH="$CR/swap-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "restore validates and extracts one private archive snapshot" "$?" 0
assert_eq "snapshot regression actually swaps the source archive" "$(test -f "$CR/swapped" && echo yes)" yes
cr_archive "$CR_ARCHIVE"

mkdir -p "$CR/wrong/${BK#/}"
cp "$BK/config.json" "$BK/.env" "$CR/wrong/${BK#/}/"
mkdir "$CR/wrong/${BK#/}/Caddyfile"
tar -czf "$CR/wrong-type.tar.gz" -C "$CR/wrong" "${BK#/}"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/wrong-type.tar.gz" 2>&1)"
assert_rc "restore rejects a directory in place of Caddyfile" "$?" 1

printf VICTIM >"$CR/victim"
rm -f "$BK/data/tor/hs_ed25519_secret_key"
ln -s "$CR/victim" "$BK/data/tor/hs_ed25519_secret_key"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "restore rejects a nested destination symlink" "$?" 1
assert_eq "nested destination victim stays untouched" "$(cat "$CR/victim")" VICTIM
rm -f "$BK/data/tor/hs_ed25519_secret_key"

printf '{bad json' >"$ROOTS/${BK#/}/config.json"
cr_archive "$CR/bad-config.tar.gz"
mkdir "$CR/inherited-stage"
printf KEEP >"$CR/inherited-stage/victim"
out="$(cd "$BK" && TMPDIR="$CR/tmp" RESTORE_STAGE_DIR="$CR/inherited-stage" PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/bad-config.tar.gz" 2>&1)"
assert_rc "invalid staged config is refused" "$?" 1
assert_eq "failed restore removes its private stage" "$(find "$CR/tmp" -mindepth 1 -print -quit)" ""
assert_eq "restore never removes an inherited stage path" "$(cat "$CR/inherited-stage/victim")" KEEP

cp "$BK/config.json" "$ROOTS/${BK#/}/config.json"
jq '.ssh = {"enabled":true}' "$ROOTS/${BK#/}/config.json" >"$ROOTS/${BK#/}/config.json.tmp" && mv "$ROOTS/${BK#/}/config.json.tmp" "$ROOTS/${BK#/}/config.json"
cr_archive "$CR/retired-ssh.tar.gz"
out="$(cd "$BK" && PITHEAD_APPLIANCE=1 PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/retired-ssh.tar.gz" 2>&1)"
assert_rc "release restore rejects newly staged SSH config" "$?" 1
assert_contains "release restore names retired SSH" "$out" "ssh.enabled is unavailable"
cp "$BK/config.json" "$ROOTS/${BK#/}/config.json"
chmod 644 "$ROOTS/${BK#/}/config.json"
cr_archive "$CR_ARCHIVE"
rm -f "$CR/sudo.log"
jq '.dashboard.energy.cost_per_kwh = 0.123' "$ROOTS/${BK#/}/config.json" >"$CR/archived-config"
cp "$CR/archived-config" "$ROOTS/${BK#/}/config.json"
cp "$CR/archived-config" "$BK/config.json"
cp "$ROOTS/${BK#/}/data/tor/hs_ed25519_secret_key" "$BK/data/tor/hs_ed25519_secret_key"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead backup -y --no-encrypt 2>&1)"
assert_rc "dashboard restore regression creates a real CLI backup" "$?" 0
CR_DASH_ARCHIVE=$(printf '%s\n' "$out" | sed -n 's/^\[pithead\] Backup written to: //p')
cp "$CR_DASH_ARCHIVE" "$CR_ARCHIVE"
jq '.dashboard.energy.cost_per_kwh = 0.789' "$BK/config.json" >"$CR/current-config"
cp "$CR/current-config" "$BK/config.json"
run_sourced "$BK" render_masked_config "$BK/data/control" >/dev/null 2>&1
assert_eq "restore fixture starts with a divergent dashboard copy" "$(jq -r '.dashboard.energy.cost_per_kwh' "$BK/data/control/masked/config.json")" 0.789
out="$(cd "$BK" && SUDO_LOG="$CR/sudo.log" PATH="$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "validated administrative restore succeeds" "$?" 0
assert_not_contains "completed restore does not claim to be unfinished" "$out" "Restore did not finish"
assert_eq "restore refreshes the dashboard copy from the archive without apply" "$(jq -r '.dashboard.energy.cost_per_kwh' "$BK/data/control/masked/config.json")" 0.123
assert_eq "restore masks secrets in the dashboard copy" "$(jq -c '.monero.node_password' "$BK/data/control/masked/config.json")" '{"__secret__":true}'
assert_eq "restored dashboard copy is world-readable" "$(file_mode "$BK/data/control/masked/config.json")" 644
assert_contains "fixed-file install retains the invoking uid" "$(cat "$CR/sudo.log")" "chown -- $(id -u):$(id -g) "
assert_eq "restored config is owner-only" "$(file_mode "$BK/config.json")" 600
assert_eq "restored env is owner-only" "$(file_mode "$BK/.env")" 600
# #2329: the Caddyfile must come back world-readable like the normal apply path renders it — a
# cap_drop:ALL caddy container has no CAP_DAC_OVERRIDE and cannot read a 600 file it doesn't own,
# so a 600 restore leaves caddy permission-denied on its bind-mounted Caddyfile for the rest of
# the appliance's life.
assert_contains "Caddyfile install does not carry the secret-file mode" "$(cat "$CR/sudo.log")" "chmod 644 $BK/Caddyfile.pithead."
assert_eq "restored Caddyfile is world-readable" "$(file_mode "$BK/Caddyfile")" 644
assert_eq "restored config belongs to the invoking operator" "$(file_uid "$BK/config.json")" "$(id -u)"
assert_eq "restored onion key is owner-only" "$(file_mode "$BK/data/tor/hs_ed25519_secret_key")" 600
assert_eq "restored database is owner-only" "$(file_mode "$BK/data/dashboard/dashboard.db")" 600
assert_eq "successful restore leaves no copies of the fixed files" "$(find "$BK" -maxdepth 1 -name '*.restore-old.*')" ""
jq '.dashboard.energy.cost_per_kwh = 0.456' "$BK/config.json" >"$CR/pre-config" && cp "$CR/pre-config" "$BK/config.json"
printf 'PRE_RESTORE_MARK=1\n' >>"$BK/.env"
printf 'CADDY-PRE-RESTORE\n' >"$BK/Caddyfile"
cp "$BK/.env" "$CR/pre-env"
mkdir "$CR/fail-bin"
printf '#!/usr/bin/env bash\n[ "${!#}" != "$FAIL_COPY_DEST" ] || exit 1\nexec /bin/cp "$@"\n' >"$CR/fail-bin/cp"
chmod +x "$CR/fail-bin/cp"
out="$(cd "$BK" && FAIL_COPY_DEST="$BK/data/dashboard/" PATH="$CR/fail-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "restore reports a failed data copy" "$?" 1
assert_contains "failed data copy names the dashboard directory" "$out" "committing $BK/data/dashboard"
assert_eq "failed data copy puts the live config back" "$(cat "$BK/config.json")" "$(cat "$CR/pre-config")"
assert_eq "failed data copy puts the live env back" "$(cat "$BK/.env")" "$(cat "$CR/pre-env")"
assert_eq "failed data copy puts the live Caddyfile back" "$(cat "$BK/Caddyfile")" CADDY-PRE-RESTORE
assert_eq "rolled-back config stays owner-only" "$(file_mode "$BK/config.json")" 600
assert_eq "rolled-back Caddyfile stays world-readable" "$(file_mode "$BK/Caddyfile")" 644
assert_eq "failed data copy leaves no copies of the fixed files" "$(find "$BK" -maxdepth 1 -name '*.restore-old.*')" ""
printf '#!/usr/bin/env bash\ncase "$*" in *.restore-old.*" $FAIL_MV_DEST") exit 1 ;; esac\nexec /bin/mv "$@"\n' >"$CR/fail-bin/mv"
chmod +x "$CR/fail-bin/mv"
out="$(cd "$BK" && FAIL_COPY_DEST="$BK/data/dashboard/" FAIL_MV_DEST="$BK/.env" PATH="$CR/fail-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "failed put-back keeps the failed restore's exit code" "$?" 1
assert_contains "failed put-back keeps the data copy error" "$out" "committing $BK/data/dashboard"
assert_contains "failed put-back names the .restore-old copies" "$out" "kept beside their original names as .restore-old copies"
assert_contains "failed put-back names where the env copy is" "$out" "Restore could not put $BK/.env back — it is kept as $BK/.env.restore-old."
assert_eq "failed put-back keeps the previous env beside its name" "$(cat "$BK"/.env.restore-old.*)" "$(cat "$CR/pre-env")"
assert_eq "failed put-back still puts the live config back" "$(cat "$BK/config.json")" "$(cat "$CR/pre-config")"
assert_eq "failed put-back still puts the live Caddyfile back" "$(cat "$BK/Caddyfile")" CADDY-PRE-RESTORE
mv "$BK"/.env.restore-old.* "$BK/.env"
rm -f "$CR/fail-bin/mv"

printf 'EXISTING-ENV\n' >"$BK/.env"
printf 'EXISTING-CADDY\n' >"$BK/Caddyfile"
rm -f "$BK/config.json"
mkdir "$CR/fail-bin2"
printf '#!/usr/bin/env bash\n[ "${!#}" != "$FAIL_COPY_DEST" ] || exit 1\nexec /bin/cp "$@"\n' >"$CR/fail-bin2/cp"
chmod +x "$CR/fail-bin2/cp"
out="$(cd "$BK" && FAIL_COPY_DEST="$BK/data/dashboard/" PATH="$CR/fail-bin2:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "failed data copy with missing config.json exits 1" "$?" 1
assert_not_contains "missing config.json is not restored on failure" "$(test -f "$BK/config.json" && echo yes)" yes
assert_eq "existing .env survives put-back" "$(cat "$BK/.env")" EXISTING-ENV
assert_eq "existing Caddyfile survives put-back" "$(cat "$BK/Caddyfile")" EXISTING-CADDY
assert_eq "rollback of added file leaves no .restore-old copy" "$(find "$BK" -maxdepth 1 -name 'config.json.restore-old.*')" ""
rm -f "$CR/fail-bin2/cp"

cp "$CR/pre-config" "$BK/config.json"
mkdir "$CR/fail-bin3"
printf '%s\n' '#!/usr/bin/env bash' 'case "${!#}" in *.env.restore-old.*) exit 1 ;; esac' 'exec /bin/cp "$@"' >"$CR/fail-bin3/cp"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *.env.restore-old.*) exit 1 ;; esac' 'exec /bin/rm "$@"' >"$CR/fail-bin3/rm"
chmod +x "$CR/fail-bin3/cp" "$CR/fail-bin3/rm"
out="$(cd "$BK" && PATH="$CR/fail-bin3:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "a failed copy of a fixed file stops the restore" "$?" 1
assert_contains "a failed copy of a fixed file says nothing more was restored" "$out" "Restore could not keep a copy of $BK/.env — nothing more was restored."
assert_contains "a partial copy that cannot be removed is named" "$out" "Could not remove $BK/.env.restore-old."
assert_eq "a failed copy of a fixed file puts the live config back" "$(cat "$BK/config.json")" "$(cat "$CR/pre-config")"
assert_eq "a failed copy of a fixed file leaves the live env alone" "$(cat "$BK/.env")" EXISTING-ENV
/bin/rm -f "$BK"/.env.restore-old.*

mkdir "$CR/term-bin"
printf '%s\n' '#!/usr/bin/env bash' '/bin/rm "$@" || exit' 'case "$*" in *config.json.restore-old.*) ;; *) exit 0 ;; esac' \
    '[ ! -e "$TERM_MARK" ] || exit 0' ': >"$TERM_MARK"' 'pid=$PPID' \
    'while [ "${pid:-0}" -gt 1 ]; do' \
    '    case "$(ps -o args= -p "$pid")" in *"pithead restore"*) kill -TERM "$pid"; exit 0 ;; esac' \
    '    pid=$(ps -o ppid= -p "$pid" | tr -d " ")' 'done' >"$CR/term-bin/rm"
chmod +x "$CR/term-bin/rm"
out="$(cd "$BK" && TERM_MARK="$CR/term-sent" PATH="$CR/term-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "a signal while the copies are removed ends the restore" "$?" 143
assert_not_contains "a signal while the copies are removed puts nothing back" "$out" "could not put"
assert_not_contains "a signal while the copies are removed keeps the restored env" "$(cat "$BK/.env")" EXISTING-ENV
assert_not_contains "a signal while the copies are removed keeps the restored Caddyfile" "$(cat "$BK/Caddyfile")" EXISTING-CADDY
assert_eq "a signal while the copies are removed leaves no copies" "$(find "$BK" -maxdepth 1 -name '*.restore-old.*')" ""

mkdir "$CR/sig-bin"
printf '%s\n' '#!/usr/bin/env bash' '[ "${!#}" != "$FAIL_COPY_DEST" ] || exit 1' 'exec /bin/cp "$@"' >"$CR/sig-bin/cp"
printf '%s\n' '#!/usr/bin/env bash' 'for part in $SIGNAL_ON_MV; do' '    case "$*" in *"$part"*) ;; *) continue ;; esac' \
    '    pid=$PPID' '    [ ! -e "$SIGNAL_MARKS/$part" ] || pid=0' '    : >"$SIGNAL_MARKS/$part"' \
    '    while [ "${pid:-0}" -gt 1 ]; do' \
    '        case "$(ps -o args= -p "$pid")" in *"pithead restore"*) kill -TERM "$pid"; break ;; esac' \
    '        pid=$(ps -o ppid= -p "$pid" | tr -d " ")' '    done' '    sleep 0.3' 'done' \
    'exec /bin/mv "$@"' >"$CR/sig-bin/mv"
chmod +x "$CR/sig-bin/cp" "$CR/sig-bin/mv"

cr_restore_with_signals() {
    find "$BK" -maxdepth 1 -name '*.restore-old.*' -delete
    signal_dir="$(mktemp -d "$CR/signal.XXXXXX")"
    mkdir "$signal_dir/marks" "$signal_dir/stage"
    printf 'SIG-PRE-ENV\n' >"$BK/.env"
    printf 'SIG-PRE-CADDY\n' >"$BK/Caddyfile"
    cp "$CR/pre-config" "$BK/config.json"
    out="$(cd "$BK" && TMPDIR="$signal_dir/stage" SIGNAL_MARKS="$signal_dir/marks" SIGNAL_ON_MV="$1" FAIL_COPY_DEST="${2:-}" PATH="$CR/sig-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
}

cr_assert_put_back() {
    assert_not_contains "an interrupted put-back reports no false failure" "$out" "could not put"
    assert_eq "an interrupted put-back still restores the config" "$(cat "$BK/config.json")" "$(cat "$CR/pre-config")"
    assert_eq "an interrupted put-back still restores the env" "$(cat "$BK/.env")" SIG-PRE-ENV
    assert_eq "an interrupted put-back still restores the Caddyfile" "$(cat "$BK/Caddyfile")" SIG-PRE-CADDY
    assert_eq "an interrupted put-back leaves no copies" "$(find "$BK" -maxdepth 1 -name '*.restore-old.*')" ""
    assert_eq "an interrupted put-back removes the staging directory" "$(find "$signal_dir/stage" -mindepth 1 -maxdepth 1 -type d)" ""
}

cr_restore_with_signals config.json.restore-old. "$BK/data/dashboard/"
assert_rc "a signal while a failed restore puts files back keeps the failure status" "$?" 1
assert_contains "a signal while a failed restore puts files back keeps the error" "$out" "committing $BK/data/dashboard"
cr_assert_put_back

cr_restore_with_signals .env.pithead.
assert_rc "a signal while a file is installed ends the restore" "$?" 143
cr_assert_put_back

cr_restore_with_signals ".env.pithead. config.json.restore-old."
assert_rc "a second signal during the put-back ends the restore" "$?" 143
cr_assert_put_back

mkdir "$CR/early-bin"
printf '%s\n' '#!/usr/bin/env bash' 'case "$EARLY_AT $*" in' '"tar "*-xzf*)' \
    '    kill -"$EARLY_SIGNAL" "$(cat "$EARLY_PID")"' '    sleep 1' \
    '    [ ! -d "${!#}" ] || : >"$EARLY_PID.stage-kept"' '    ;;' 'esac' \
    "exec $(command -v tar) \"\$@\"" >"$CR/early-bin/tar"
chmod +x "$CR/early-bin/tar"
if command -v flock >/dev/null 2>&1; then
    printf '%s\n' '#!/usr/bin/env bash' '[ "$EARLY_AT" != flock ] || kill -"$EARLY_SIGNAL" "$(cat "$EARLY_PID")"' \
        "exec $(command -v flock) \"\$@\"" >"$CR/early-bin/flock"
    chmod +x "$CR/early-bin/flock"
fi
printf '%s\n' 'import os, signal, sys' 'signal.signal(signal.SIGINT, signal.SIG_DFL)' \
    'with open(sys.argv[1], "w") as handle:' '    handle.write(str(os.getpid()))' \
    'os.execv("./pithead", ["./pithead", "restore", "-y", sys.argv[2]])' >"$CR/early-run.py"

cr_prepare_early() {
    signal_dir="$(mktemp -d "$CR/early.XXXXXX")"
    mkdir "$signal_dir/stage"
    printf 'EARLY-ENV\n' >"$BK/.env"
    printf 'EARLY-CADDY\n' >"$BK/Caddyfile"
    cp "$CR/pre-config" "$BK/config.json"
}

cr_restore_signalled_early() {
    cr_prepare_early
    out="$(cd "$BK" && TMPDIR="$signal_dir/stage" EARLY_SIGNAL="$1" EARLY_AT="$2" EARLY_PID="$signal_dir/pid" PATH="$CR/early-bin:$BK/bin:$PATH" python3 "$CR/early-run.py" "$signal_dir/pid" "$3" 2>&1)"
}

cr_assert_untouched() {
    assert_eq "a signal before the commit leaves the live config" "$(cat "$BK/config.json")" "$(cat "$CR/pre-config")"
    assert_eq "a signal before the commit leaves the live env" "$(cat "$BK/.env")" EARLY-ENV
    assert_eq "a signal before the commit leaves the live Caddyfile" "$(cat "$BK/Caddyfile")" EARLY-CADDY
    assert_eq "a signal before the commit leaves no staging directory" "$(find "$signal_dir/stage" -mindepth 1 -maxdepth 1 -type d)" ""
}

mkdir "$CR/many"
cp -R "$ROOTS/." "$CR/many/"
mkdir "$CR/many/${BK#/}/data/dashboard/many"
for i in {1..3000}; do : >"$CR/many/${BK#/}/data/dashboard/many/$i"; done
tar -czf "$CR/many.tar.gz" -C "$CR/many" "${BK#/}/config.json" "${BK#/}/.env" "${BK#/}/Caddyfile" "${BK#/}/data/tor" "${BK#/}/data/dashboard"

cr_restore_signalled_early TERM tar "$CR/many.tar.gz"
assert_rc "kill during the unpack ends the restore" "$?" 143
assert_eq "kill during the unpack waits for it before cleaning up" "$(test -f "$signal_dir/pid.stage-kept" && echo yes)" yes
cr_assert_untouched

cr_restore_signalled_early INT tar "$CR_ARCHIVE"
assert_rc "kill -INT during the unpack ends the restore" "$?" 130
cr_assert_untouched

if command -v flock >/dev/null 2>&1; then
    cr_restore_signalled_early INT flock "$CR_ARCHIVE"
    assert_rc "kill -INT at the lock ends the restore" "$?" 130
    cr_assert_untouched

    cr_prepare_early
    (
        flock 8
        : >"$signal_dir/held"
        exec sleep 60
    ) 8>"$signal_dir/lock" &
    cr_holder=$!
    for i in {1..200}; do
        [ ! -e "$signal_dir/held" ] || break
        sleep 0.05
    done
    (cd "$BK" && export TMPDIR="$signal_dir/stage" PITHEAD_LOCK_FILE="$signal_dir/lock" PATH="$BK/bin:$PATH" && exec ./pithead restore -y "$CR_ARCHIVE") >"$signal_dir/log" 2>&1 &
    cr_waiter=$!
    for i in {1..400}; do
        ! grep -q "Another pithead operation is in progress" "$signal_dir/log" || break
        sleep 0.05
    done
    assert_contains "restore waits for a held lock" "$(cat "$signal_dir/log")" "Another pithead operation is in progress"
    kill -TERM "$cr_waiter"
    for i in {1..100}; do
        kill -0 "$cr_waiter" 2>/dev/null || break
        sleep 0.05
    done
    assert_eq "kill during the lock wait ends the restore at once" "$(kill -0 "$cr_waiter" 2>/dev/null && echo waiting || echo ended)" ended
    kill "$cr_holder"
    wait "$cr_holder" 2>/dev/null
    wait "$cr_waiter"
    assert_rc "kill during the lock wait keeps the signal status" "$?" 143
    cr_assert_untouched
    unset cr_holder cr_waiter
fi

printf 'victim-a\n' >"$CR/victim-a"
printf 'victim-b\n' >"$CR/victim-b"
printf 'not an archive\n' >"$CR/junk.tar.gz"
out="$(cd "$BK" && RESTORE_FIXED_BACKUPS="$CR/victim-a"$'\t'"$CR/victim-b" RESTORE_FIXED_KEEP=1 PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/junk.tar.gz" 2>&1)"
assert_rc "restore refuses a file that is not a backup" "$?" 1
assert_eq "an inherited rollback list cannot replace a file" "$(cat "$CR/victim-a" 2>/dev/null)" victim-a
assert_eq "an inherited rollback list cannot remove a file" "$(cat "$CR/victim-b" 2>/dev/null)" victim-b
assert_eq "copies and temporaries of the fixed files are ignored by git" \
    "$(git -C "$ROOT" check-ignore --no-index {.env,config.json,Caddyfile}.{restore-old,pithead}.x | wc -l | tr -d ' ')" 6

printf 'EXISTING-ENV\n' >"$BK/.env"
printf 'EXISTING-CADDY\n' >"$BK/Caddyfile"
cp "$CR/pre-config" "$BK/config.json"
chmod 644 "$BK/config.json"

# Generated files in a backup are compatibility inputs, never runtime policy. A valid config plus
# stale .env/Caddyfile must land the normal writers' output, while opaque generated identity and
# secrets still round-trip.
# Dashboard auth is generated from the password, so it is built here rather than written literally.
CR_DASH_FP=$(printf '%s' fixture-dashboard-pass | sha256sum | cut -d' ' -f1)
CR_DASH_HASH=$(printf '$2y$14$%s' "$(printf 'U%.0s' {1..53})" | openssl base64 -A)
jq '.p2pool.stratum_password = "fixture.literal-pass" | .dashboard.auth = {"username":"admin","password":"fixture-dashboard-pass"}' "$BK/config.json" >"$ROOTS/${BK#/}/config.json"
cat >"$ROOTS/${BK#/}/.env" <<'EOF'
PROXY_AUTH_TOKEN=abcdef0123456789abcdef01
WALLET_RPC_PASSWORD=111111111111111111111111
TARI_WALLET_PASSWORD=22222222222222222222222222222222
PROXY_STRATUM_PASSWORD=fixture.literal-pass
MONERO_ONION_ADDRESS=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion
TARI_ONION_ADDRESS=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.onion
P2POOL_ONION_ADDRESS=cccccccccccccccccccccccccccccccccccccccccccccccccccccccc.onion
DASHBOARD_ONION_ADDRESS=dddddddddddddddddddddddddddddddddddddddddddddddddddddddd.onion
DASHBOARD_ONION_CLIENT_PUBKEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
DASHBOARD_ONION_CLIENT_PRIVKEY=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
ARCHIVE_ONLY_VALUE=stale-generated-setting
DEPLOYMENT_COMPLETED=true
EOF
printf 'DASHBOARD_AUTH_HASH_B64=%s\nDASHBOARD_AUTH_PW_FP=%s\n' "$CR_DASH_HASH" "$CR_DASH_FP" >>"$ROOTS/${BK#/}/.env"
printf 'STALE-GENERATED-CADDY\n' >"$ROOTS/${BK#/}/Caddyfile"
cr_archive "$CR/stale-derived.tar.gz"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/stale-derived.tar.gz" 2>&1)"
assert_rc "restore accepts valid config while discarding archive-derived policy" "$?" 0
assert_eq "restore derives literal stratum password from config" "$(sed -n 's/^PROXY_STRATUM_PASSWORD=//p' "$BK/.env")" fixture.literal-pass
assert_eq "administrative restore retains deployment status" "$(sed -n 's/^DEPLOYMENT_COMPLETED=//p' "$BK/.env")" true
assert_eq "restore preserves the generated proxy secret" "$(sed -n 's/^PROXY_AUTH_TOKEN=//p' "$BK/.env")" abcdef0123456789abcdef01
assert_eq "restore preserves the wallet RPC secret" "$(sed -n 's/^WALLET_RPC_PASSWORD=//p' "$BK/.env")" 111111111111111111111111
assert_eq "restore preserves the wallet database secret" "$(sed -n 's/^TARI_WALLET_PASSWORD=//p' "$BK/.env")" 22222222222222222222222222222222
assert_eq "restore preserves the dashboard auth hash" "$(sed -n 's/^DASHBOARD_AUTH_HASH_B64=//p' "$BK/.env")" "$CR_DASH_HASH"
assert_eq "restore preserves the dashboard auth fingerprint" "$(sed -n 's/^DASHBOARD_AUTH_PW_FP=//p' "$BK/.env")" "$CR_DASH_FP"
assert_eq "restore preserves the Tor onion identity" "$(sed -n 's/^MONERO_ONION_ADDRESS=//p' "$BK/.env")" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.onion
assert_eq "restore preserves onion client-auth identity" "$(sed -n 's/^DASHBOARD_ONION_CLIENT_PRIVKEY=//p' "$BK/.env")" BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
CR_KEPT='^(PROXY_AUTH_TOKEN|WALLET_RPC_PASSWORD|TARI_WALLET_PASSWORD|[A-Z0-9]+_ONION_ADDRESS|DASHBOARD_ONION_CLIENT_(PUB|PRIV)KEY|DASHBOARD_AUTH_(HASH_B64|PW_FP))='
assert_eq "restore preserves every archived secret and identity exactly" "$(grep -E "$CR_KEPT" "$BK/.env" | sort)" "$(grep -E "$CR_KEPT" "$ROOTS/${BK#/}/.env" | sort)"
assert_not_contains "restore drops unrecognized archive env policy" "$(cat "$BK/.env")" ARCHIVE_ONLY_VALUE
assert_contains "restore regenerates the dashboard proxy target" "$(cat "$BK/Caddyfile")" "reverse_proxy 127.0.0.1:8000"
assert_not_contains "restore discards stale generated Caddy policy" "$(cat "$BK/Caddyfile")" STALE-GENERATED-CADDY

# An `auto` stratum password was generated once; restore keeps the archived value, never a new one.
jq '.p2pool.stratum_password = "auto"' "$ROOTS/${BK#/}/config.json" >"$ROOTS/${BK#/}/config.json.tmp" && mv "$ROOTS/${BK#/}/config.json.tmp" "$ROOTS/${BK#/}/config.json"
sed 's/^PROXY_STRATUM_PASSWORD=.*/PROXY_STRATUM_PASSWORD=333333333333333333333333/' "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp" && mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"
cr_archive "$CR/auto-stratum.tar.gz"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/auto-stratum.tar.gz" 2>&1)"
assert_rc "restore accepts an archived generated stratum password" "$?" 0
assert_eq "restore preserves the generated stratum password" "$(sed -n 's/^PROXY_STRATUM_PASSWORD=//p' "$BK/.env")" 333333333333333333333333
jq '.p2pool.stratum_password = "fixture.literal-pass"' "$ROOTS/${BK#/}/config.json" >"$ROOTS/${BK#/}/config.json.tmp" && mv "$ROOTS/${BK#/}/config.json.tmp" "$ROOTS/${BK#/}/config.json"
sed 's/^PROXY_STRATUM_PASSWORD=.*/PROXY_STRATUM_PASSWORD=fixture.literal-pass/' "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp" && mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"

# A password changed after the last render leaves a stale pair: the old hash must not survive, or
# the old password would keep opening the dashboard. The render rehashes through the fake Caddy.
jq '.dashboard.auth.password = "other-dashboard-pass"' "$ROOTS/${BK#/}/config.json" >"$ROOTS/${BK#/}/config.json.tmp" && mv "$ROOTS/${BK#/}/config.json.tmp" "$ROOTS/${BK#/}/config.json"
cr_archive "$CR/stale-dashboard-auth.tar.gz"
printf 'services: {caddy: {image: caddy:2.0.0@sha256:%064d}}\n' 0 >"$BK/docker-compose.yml"
mkdir -p "$CR/hashbin"
cat >"$CR/hashbin/docker" <<EOF
#!/usr/bin/env bash
case "\$*" in *hash-password*) printf '\$2y\$14\$%s\n' "$(printf 'R%.0s' {1..53})" ;; *) exec "$BK/bin/docker" "\$@" ;; esac
EOF
chmod +x "$CR/hashbin/docker"
out="$(cd "$BK" && PATH="$CR/hashbin:$BK/bin:$PATH" ./pithead restore -y "$CR/stale-dashboard-auth.tar.gz" 2>&1)"
assert_rc "restore accepts a dashboard password changed since the last render" "$?" 0
assert_not_contains "restore drops a dashboard hash for another password" "$(cat "$BK/.env")" "$CR_DASH_HASH"
assert_contains "restore rehashes the configured dashboard password" "$(cat "$BK/.env")" "DASHBOARD_AUTH_HASH_B64=$(printf '$2y$14$%s' "$(printf 'R%.0s' {1..53})" | openssl base64 -A)"
assert_eq "restore fingerprints the configured dashboard password" "$(sed -n 's/^DASHBOARD_AUTH_PW_FP=//p' "$BK/.env")" "$(printf '%s' other-dashboard-pass | sha256sum | cut -d' ' -f1)"
jq '.dashboard.auth.password = "fixture-dashboard-pass"' "$ROOTS/${BK#/}/config.json" >"$ROOTS/${BK#/}/config.json.tmp" && mv "$ROOTS/${BK#/}/config.json.tmp" "$ROOTS/${BK#/}/config.json"

# A hash that is not well-formed bcrypt (an older release's, or a damaged one) must not survive,
# nor block the restore: it is dropped and the configured password is hashed again.
CR_REHASH="DASHBOARD_AUTH_HASH_B64=$(printf '$2y$14$%s' "$(printf 'R%.0s' {1..53})" | openssl base64 -A)"
sed "s/^DASHBOARD_AUTH_HASH_B64=.*/DASHBOARD_AUTH_HASH_B64=$(printf 'not-bcrypt' | openssl base64 -A)/" "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp" && mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"
cr_archive "$CR/malformed-dashboard-hash.tar.gz"
out="$(cd "$BK" && PATH="$CR/hashbin:$BK/bin:$PATH" ./pithead restore -y "$CR/malformed-dashboard-hash.tar.gz" 2>&1)"
assert_rc "restore accepts a non-bcrypt dashboard hash" "$?" 0
assert_contains "restore rehashes over a non-bcrypt dashboard hash" "$(cat "$BK/.env")" "$CR_REHASH"
assert_eq "restore keeps the matching fingerprint over a non-bcrypt dashboard hash" "$(sed -n 's/^DASHBOARD_AUTH_PW_FP=//p' "$BK/.env")" "$CR_DASH_FP"
sed "s/^DASHBOARD_AUTH_HASH_B64=.*/DASHBOARD_AUTH_HASH_B64=$CR_DASH_HASH}/" "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp" && mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"
cr_archive "$CR/malformed-dashboard-hash.tar.gz"
out="$(cd "$BK" && PATH="$CR/hashbin:$BK/bin:$PATH" ./pithead restore -y "$CR/malformed-dashboard-hash.tar.gz" 2>&1)"
assert_rc "restore accepts a trailing-text dashboard hash" "$?" 0
assert_contains "restore rehashes over a trailing-text dashboard hash" "$(cat "$BK/.env")" "$CR_REHASH"
assert_eq "restore keeps the matching fingerprint over a trailing-text dashboard hash" "$(sed -n 's/^DASHBOARD_AUTH_PW_FP=//p' "$BK/.env")" "$CR_DASH_FP"
rm -f "$BK/docker-compose.yml"
sed "s/^DASHBOARD_AUTH_HASH_B64=.*/DASHBOARD_AUTH_HASH_B64=$CR_DASH_HASH/" "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp" && mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"

printf 'LIVE-ENV\n' >"$BK/.env"
printf 'LIVE-CADDY\n' >"$BK/Caddyfile"
cat >>"$ROOTS/${BK#/}/.env" <<'EOF'
PROXY_AUTH_TOKEN=111111111111111111111111
EOF
cr_archive "$CR/duplicate-preserved.tar.gz"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/duplicate-preserved.tar.gz" 2>&1)"
assert_rc "restore rejects duplicate preserved-secret keys" "$?" 1
assert_contains "duplicate preserved-secret refusal names invalid state" "$out" "invalid generated identity or secret state"
assert_eq "duplicate preserved-secret refusal leaves live env untouched" "$(cat "$BK/.env")" LIVE-ENV
assert_eq "duplicate preserved-secret refusal leaves live Caddyfile untouched" "$(cat "$BK/Caddyfile")" LIVE-CADDY

grep -v '^PROXY_AUTH_TOKEN=' "$ROOTS/${BK#/}/.env" >"$ROOTS/${BK#/}/.env.tmp"
printf 'PROXY_AUTH_TOKEN=not-generated\n' >>"$ROOTS/${BK#/}/.env.tmp"
mv "$ROOTS/${BK#/}/.env.tmp" "$ROOTS/${BK#/}/.env"
cr_archive "$CR/malformed-preserved.tar.gz"
out="$(cd "$BK" && PATH="$BK/bin:$PATH" ./pithead restore -y "$CR/malformed-preserved.tar.gz" 2>&1)"
assert_rc "restore rejects malformed preserved-secret values" "$?" 1
assert_eq "malformed preserved-secret refusal leaves live env untouched" "$(cat "$BK/.env")" LIVE-ENV

printf 'LIVE-ENV-LOOKUP\n' >"$BK/.env"
printf 'LIVE-CADDY-LOOKUP\n' >"$BK/Caddyfile"
out="$(cd "$BK" && env -u SUDO_USER USER=no-such-operator-4990 PATH="$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "unresolvable operator ownership refuses the restore" "$?" 1
assert_contains "unresolvable operator ownership names the refusal" "$out" "could not resolve the invoking operator's ownership"
assert_not_contains "unresolvable operator ownership does not claim an unfinished restore" "$out" "Restore did not finish"
assert_eq "unresolvable operator ownership leaves live env untouched" "$(cat "$BK/.env")" LIVE-ENV-LOOKUP
assert_eq "unresolvable operator ownership leaves live Caddyfile untouched" "$(cat "$BK/Caddyfile")" LIVE-CADDY-LOOKUP

mkdir "$CR/sig-bin"
cat >"$CR/sig-bin/sudo" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = cp ] && [ "$3" = --remove-destination ] && [ ! -f "$CR_SIG_MARKER" ]; then
    : >"$CR_SIG_MARKER"
    kill -TERM "$PPID" || true
fi
exec "$CR_SIG_BK/bin/sudo" "$@"
EOF
chmod +x "$CR/sig-bin/sudo"
out="$(cd "$BK" && CR_SIG_MARKER="$CR/sig-killed" CR_SIG_BK="$BK" PATH="$CR/sig-bin:$BK/bin:$PATH" ./pithead restore -y "$CR_ARCHIVE" 2>&1)"
assert_rc "signal during the first data copy ends restore" "$?" 143
assert_contains "signal after commit starts says restore did not finish" "$out" "Restore did not finish"
assert_contains "signal after commit starts says to run restore again" "$out" "Run restore again."
assert_eq "signal shim actually fired during the data copy" "$(test -f "$CR/sig-killed" && echo yes)" yes
unset -f cr_archive
unset CR ROOTS CR_ARCHIVE CR_DASH_FP CR_DASH_HASH CR_KEPT CR_REHASH out
