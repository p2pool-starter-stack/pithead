# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== dashboard.auth.password verdict is the same in every locale (#4453) =="
build_val_sandbox
cp "$ROOT/docker-compose.yml" "$V/docker-compose.yml"
dash_pw_apply() {
    seed_env
    jq -n --arg w "$WALLET" --arg t "$VALID_TARI" --arg p "$2" --argjson o "$([ -n "${3:-}" ] && echo true || echo false)" \
        '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},tari:{wallet_address:$t},p2pool:{pool:"main"},dashboard:{secure:true,host:"box.lan",onion:{enabled:$o},auth:{username:"admin",password:$p}}}' >"$V/config.json"
    (cd "$V" && LC_ALL="$1" PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)
}
dash_pw_cases() {
    local loc="$1"
    echo "-- LC_ALL=$loc --"
    out=$(dash_pw_apply "$loc" "pässwörd-12345")
    assert_not_contains "non-ASCII password is accepted" "$out" "dashboard.auth.password must be"
    out=$(dash_pw_apply "$loc" "$(printf 'ä%.0s' $(seq 36))")
    assert_not_contains "36 two-byte characters are accepted" "$out" "dashboard.auth.password must be"
    out=$(dash_pw_apply "$loc" "ääääääx")
    assert_contains "7 characters are rejected, whatever their byte count" "$out" "dashboard.auth.password must be 8–128 characters"
    out=$(dash_pw_apply "$loc" "$(printf 'a%.0s' $(seq 129))")
    assert_contains "129 characters are rejected" "$out" "dashboard.auth.password must be 8–128 characters"
    out=$(dash_pw_apply "$loc" 'pässwörd-"12345')
    assert_contains "a double-quote is rejected" "$out" "dashboard.auth.password must be 8–128 characters"
    out=$(dash_pw_apply "$loc" "$(printf 'ä%.0s' $(seq 16))" onion)
    assert_contains "onion: 16 identical two-byte characters are a repeated character" "$out" "single repeated character"
    out=$(dash_pw_apply "$loc" "äöüäöüäö" onion)
    assert_contains "onion: 8 two-byte characters are under the 16-character floor" "$out" "must be at least 16 characters when dashboard.onion.enabled"
    out=$(dash_pw_apply "$loc" "парольпароль" onion)
    assert_contains "onion: 12 Cyrillic characters are under the 16-character floor" "$out" "must be at least 16 characters when dashboard.onion.enabled"
    out=$(dash_pw_apply "$loc" "пароль-пароль-äö" onion)
    assert_not_contains "onion: 16 non-ASCII characters meet the floor" "$out" "must be at least 16 characters"
}
dash_pw_cases C
dash_pw_cases C.UTF-8

echo "== black-box: onion password dry-run refusal and cancelled apply =="
# Manual QA must distinguish a read-only validation failure from normal apply, which writes
# a generated password before asking for confirmation. Drive the real CLI with Docker stubbed.
onion_apply_password_cases() {
    # shellcheck disable=SC2034 # WALLET is consumed by shared control fixture helpers.
    local SANDBOX="$SANDBOX/onion-apply-password" C CTRL_LOG WALLET
    local out rc generated
    build_control_sandbox
    seed_control_env
    control_config mini
    cp "$ROOT/VERSION" "$C/VERSION"
    # Render the complete applied baseline so the preview contains no payout changes.
    out=$(cd "$C" && PATH="$C/bin:$PATH" run_sourced "$C" eval 'parse_and_validate_config; load_preserved_state; resolve_dashboard_host; DEPLOYMENT_COMPLETED=true; render_env .env' 2>&1)
    assert_rc "onion apply fixture renders its baseline" "$?" 0
    jq 'del(.dashboard.auth) | .dashboard.onion.enabled=true' "$C/config.json" >"$C/candidate"
    mv "$C/candidate" "$C/config.json"
    cp "$C/config.json" "$C/baseline"
    cp "$C/.env" "$C/env-baseline"
    : >"$CTRL_LOG"
    out=$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run 2>&1)
    rc=$?
    assert_rc "onion without auth fails dry-run validation" "$rc" 1
    assert_contains "dry-run names missing onion password" "$out" "dashboard.onion.enabled is true but dashboard.auth.password is empty"
    assert_eq "dry-run leaves candidate byte-identical" "$(
        cmp -s "$C/config.json" "$C/baseline"
        echo $?
    )" 0
    assert_eq "dry-run leaves rendered environment byte-identical" "$(
        cmp -s "$C/.env" "$C/env-baseline"
        echo $?
    )" 0
    assert_eq "dry-run never calls Docker" "$(cat "$CTRL_LOG")" ""

    out=$(cd "$C" && printf 'n\n' | DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply 2>&1)
    rc=$?
    assert_rc "normal onion apply can be cancelled" "$rc" 0
    generated=$(jq -r '.dashboard.auth.password // ""' "$C/config.json")
    assert_eq "cancelled apply retains a 32-character generated password" "${#generated}" 32
    assert_contains "normal apply reports password generation" "$out" "generated one and saved it to config.json"
    assert_contains "normal apply previews disruptive changes" "$out" "Some of the changes above (⚠) are disruptive."
    assert_contains "normal apply reports cancellation" "$out" "Apply cancelled."
    assert_eq "cancelled apply leaves rendered environment byte-identical" "$(
        cmp -s "$C/.env" "$C/env-baseline"
        echo $?
    )" 0
    assert_not_contains "cancelled apply never recreates containers" "$(cat "$CTRL_LOG")" "compose up"
    assert_not_contains "cancelled apply never stops containers" "$(cat "$CTRL_LOG")" "compose stop"
    # Restoring the candidate baseline is necessary: cancellation did not undo generation.
    cp "$C/baseline" "$C/config.json"
    assert_eq "candidate baseline restoration removes generated credentials" "$(
        cmp -s "$C/config.json" "$C/baseline"
        echo $?
    )" 0
}
onion_apply_password_cases

echo "== dashboard.auth.password over 72 bytes is refused before hashing =="
dash_pw_hash_log=""
dash_pw_bytes_apply() {
    export DOCKER_LOG="$V/hash.log"
    : >"$DOCKER_LOG"
    out=$(dash_pw_apply "$1" "$2")
    dash_pw_hash_log=$(cat "$DOCKER_LOG")
}
dash_pw_bytes_cases() {
    local loc="$1"
    echo "-- LC_ALL=$loc --"
    dash_pw_bytes_apply "$loc" "$(printf 'a%.0s' $(seq 73))"
    assert_contains "73 ASCII characters are refused with the byte count named" "$out" "dashboard.auth.password is 73 bytes"
    assert_not_contains "73 ASCII characters are refused before the hash is tried" "$dash_pw_hash_log" "hash-password"
    dash_pw_bytes_apply "$loc" "$(printf 'ä%.0s' $(seq 37))"
    assert_contains "37 two-byte characters are refused with the byte count named" "$out" "dashboard.auth.password is 74 bytes"
    assert_not_contains "37 two-byte characters are refused before the hash is tried" "$dash_pw_hash_log" "hash-password"
    dash_pw_bytes_apply "$loc" "$(printf 'a%.0s' $(seq 72))"
    assert_not_contains "72 ASCII characters are within the limit" "$out" "accepts at most 72 bytes"
    assert_contains "72 ASCII characters reach the hash, so the limit is not lower" "$dash_pw_hash_log" "hash-password"
    dash_pw_bytes_apply "$loc" "$(printf 'ä%.0s' $(seq 36))"
    assert_not_contains "36 two-byte characters are within the limit" "$out" "accepts at most 72 bytes"
    assert_contains "36 two-byte characters reach the hash, so the limit is not lower" "$dash_pw_hash_log" "hash-password"
}
dash_pw_bytes_cases C
dash_pw_bytes_cases C.UTF-8

echo "== an unchanged password over 72 bytes keeps the hash it has =="
dash_pw_stored_hash=""
dash_pw_stored_apply() {
    local pw="$1" fp
    export DOCKER_LOG="$V/hash-stored.log"
    : >"$DOCKER_LOG"
    seed_env
    fp=$(printf '%s' "$pw" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)
    dash_pw_stored_hash=$(printf '%s' '$2y$14$UNITTESTstoredhashvalue00000000000000000000000' | openssl base64 -A)
    printf 'DASHBOARD_AUTH_PW_FP=%s\nDASHBOARD_AUTH_HASH_B64=%s\n' "$fp" "$dash_pw_stored_hash" >>"$V/.env"
    jq -n --arg w "$WALLET" --arg t "$VALID_TARI" --arg p "$pw" \
        '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},tari:{wallet_address:$t},p2pool:{pool:"main"},dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:$p}}}' >"$V/config.json"
    out=$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)
    dash_pw_hash_log=$(cat "$DOCKER_LOG")
}
dash_pw_stored_apply "$(printf 'a%.0s' $(seq 73))"
assert_contains "an unchanged 73-character password still reaches the end of validation" "$out" "Rendering environment configuration"
assert_not_contains "an unchanged 73-character password is not refused" "$out" "accepts at most 72 bytes"
assert_not_contains "an unchanged 73-character password is not re-hashed" "$dash_pw_hash_log" "hash-password"
assert_contains "an unchanged 73-character password keeps the hash it was given" "$(cat "$V/.env")" "DASHBOARD_AUTH_HASH_B64=$dash_pw_stored_hash"
