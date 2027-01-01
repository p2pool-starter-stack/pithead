# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== dashboard.auth.password verdict is the same in every locale (#4453) =="
build_val_sandbox
cp "$ROOT/docker-compose.yml" "$V/docker-compose.yml"
dash_pw_apply() {
    seed_env
    [ -z "${4:-}" ] || printf '%s\n' "$4" >>"$V/.env"
    jq -n --arg w "$CFG_VECTOR_XMR" --arg t "$VALID_TARI" --arg p "$2" --argjson o "$([ -n "${3:-}" ] && echo true || echo false)" \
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
    # shellcheck disable=SC2034
    local SANDBOX="$SANDBOX/onion-apply-password" C CTRL_LOG CFG_VECTOR_XMR="$CFG_VECTOR_XMR"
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

echo "== unit: log API Caddy routes and dashboard.mode wiring (issue 3978) =="
build_val_sandbox
LAW_HASH="$(printf '%s' '$2y$14$UNITTESTbcrypthashvalue000000000000000000000000000000' | openssl base64 -A)"
# shellcheck disable=SC1090
LAW_CADDY="$(
    cd "$SANDBOX" && source "$STACK" 2>/dev/null
    set +e
    DASHBOARD_SECURE=true HOST_IP=box.lan DASHBOARD_AUTH_USER=admin DASHBOARD_AUTH_HASH_B64="$LAW_HASH" \
        DASHBOARD_ONION_ENABLED=true DASHBOARD_ONION=abcd234onionname.onion NETWORK_PREFIX=172.28.0 generate_caddyfile >/dev/null 2>&1
    cat Caddyfile
)"
LAW_LAN="${LAW_CADDY%%http://172.28.0.1 \{*}"
LAW_ONION="${LAW_CADDY#"$LAW_LAN"}"
assert_contains "log routes stream unbuffered on the LAN site" "$LAW_LAN" "@logs path /api/logs/*"
assert_contains "log routes disable response buffering on the LAN site" "$LAW_LAN" "flush_interval -1"
assert_not_contains "no buffering override on the onion sites" "$LAW_ONION" "flush_interval"
assert_eq "both onion sites answer the log routes with 404" "$(printf '%s\n' "$LAW_ONION" | grep -c 'respond @logs 404')" "2"
assert_not_contains "the LAN site never hides the log routes" "$LAW_LAN" "respond @logs"

law_apply() {
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"%s"}, "p2pool":{"pool":"main"}, "dashboard":{"secure":true,"host":"box.lan"%s} }\n' "$CFG_VECTOR_XMR" "$VALID_TARI" "$1" >"$V/config.json"
    LAW_OUT="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    LAW_RC=$?
}
law_env() { run_sourced "$V" env_get_file "$V/.env" "$1"; }

law_apply ""
assert_rc "apply without dashboard.mode succeeds" "$LAW_RC" "0"
assert_eq "absent dashboard.mode renders dashboard" "$(law_env DASHBOARD_MODE)" "dashboard"
assert_eq "the host allowlist reaches the dashboard comma-separated" "$(law_env PITHEAD_DIAG_CONTAINERS)" \
    "$(run_sourced "$V" eval 'printf %s "${PITHEAD_DIAG_CONTAINERS// /,}"')"
law_apply ',"mode":"api"'
assert_rc "dashboard.mode api accepted" "$LAW_RC" "0"
assert_eq "dashboard.mode api rendered" "$(law_env DASHBOARD_MODE)" "api"
law_apply ',"mode":"both"'
assert_rc "dashboard.mode both accepted" "$LAW_RC" "0"
assert_eq "dashboard.mode both rendered" "$(law_env DASHBOARD_MODE)" "both"
law_apply ',"mode":"headless"'
assert_rc "invalid dashboard.mode rejected" "$LAW_RC" "1"
assert_contains "invalid dashboard.mode message" "$LAW_OUT" "dashboard.mode must be"

echo "== unit: dashboard.mode preview and api lockout guard (issue 4539) =="
mode_preview() { run_sourced "$SANDBOX" describe_change DASHBOARD_MODE "$1" "$2"; }
assert_contains "mode dashboard to api names the transition" "$(mode_preview dashboard api)" "Dashboard mode: dashboard → api"
assert_contains "mode dashboard to api names the recreated container" "$(mode_preview dashboard api)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode dashboard to both names the transition" "$(mode_preview dashboard both)" "Dashboard mode: dashboard → both"
assert_contains "mode dashboard to both names the recreated container" "$(mode_preview dashboard both)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode api to dashboard names the transition" "$(mode_preview api dashboard)" "Dashboard mode: api → dashboard"
assert_contains "mode api to dashboard names the recreated container" "$(mode_preview api dashboard)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode api to both names the transition" "$(mode_preview api both)" "Dashboard mode: api → both"
assert_contains "mode api to both names the recreated container" "$(mode_preview api both)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode both to dashboard names the transition" "$(mode_preview both dashboard)" "Dashboard mode: both → dashboard"
assert_contains "mode both to dashboard names the recreated container" "$(mode_preview both dashboard)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode both to api names the transition" "$(mode_preview both api)" "Dashboard mode: both → api"
assert_contains "mode both to api names the recreated container" "$(mode_preview both api)" "the dashboard container is recreated (caddy is not) and it takes effect on apply"
assert_contains "mode api is a CONFIRM row" "$(mode_preview dashboard api)" "CONFIRM"
assert_not_contains "mode both is not a CONFIRM row" "$(mode_preview dashboard both)" "CONFIRM"
assert_contains "mode api says the log API is served" "$(mode_preview dashboard api)" "the log API (/api/logs/<service>) is served"
assert_contains "mode dashboard says the log API answers 404" "$(mode_preview api dashboard)" "answer 404"
assert_contains "mode both serves both" "$(mode_preview dashboard both)" "alongside the web dashboard"
assert_contains "mode api says the web dashboard is still served" "$(mode_preview both api)" "alongside the web dashboard"
assert_not_contains "first render of the default mode stays silent" "$(mode_preview "" dashboard)" "Dashboard mode"
assert_not_contains "unchanged mode stays silent" "$(mode_preview dashboard dashboard)" "Dashboard mode"

law_apply_pw() {
    law_apply ",\"mode\":\"$1\",\"auth\":{\"username\":\"admin\",\"password\":\"correct horse battery\"}$2"
}
PITHEAD_APPLIANCE=1 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply ',"mode":"api"'
assert_rc "appliance api without control is refused" "$LAW_RC" "1"
assert_contains "appliance refusal names the control channel" "$LAW_OUT" "dashboard.control.enabled"
assert_contains "appliance refusal names the lockout" "$LAW_OUT" "cannot be changed over the network, only at the machine itself"
assert_contains "appliance refusal names both ways out" "$LAW_OUT" "Set dashboard.control.enabled: true (it needs dashboard.auth.password), or use dashboard.mode \"dashboard\" or \"both\", which do not need it"
PITHEAD_APPLIANCE=0 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply ',"mode":"api"'
assert_rc "DIY api without control still applies" "$LAW_RC" "0"
assert_contains "DIY api without control warns of the lockout" "$LAW_OUT" "change the configuration back"
PITHEAD_APPLIANCE=1 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply_pw api ',"control":{"enabled":true}'
assert_rc "appliance api with control validates" "$LAW_RC" "0"
assert_not_contains "api with control does not warn" "$LAW_OUT" "change the configuration back"
PITHEAD_APPLIANCE=1 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply ',"mode":"dashboard"'
assert_rc "appliance mode dashboard without control validates" "$LAW_RC" "0"
assert_not_contains "mode dashboard does not warn" "$LAW_OUT" "change the configuration back"
PITHEAD_APPLIANCE=1 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply ',"mode":"both"'
assert_rc "appliance mode both without control validates" "$LAW_RC" "0"
assert_not_contains "mode both does not warn" "$LAW_OUT" "change the configuration back"
mode_caddyfile() {
    rm -f "$V/Caddyfile"
    PITHEAD_APPLIANCE=0 PITHEAD_RIGFORGE_DIR="$V/rigforge" law_apply ",\"mode\":\"$1\""
    cat "$V/Caddyfile"
}
CADDY_DASHBOARD="$(mode_caddyfile dashboard)"
assert_contains "mode dashboard renders a Caddyfile" "$CADDY_DASHBOARD" "reverse_proxy"
assert_eq "mode api leaves the Caddyfile alone, so caddy keeps running" "$(mode_caddyfile api)" "$CADDY_DASHBOARD"
assert_eq "mode both leaves the Caddyfile alone, so caddy keeps running" "$(mode_caddyfile both)" "$CADDY_DASHBOARD"

echo "== dashboard.auth.password over 72 bytes is refused before hashing =="
dash_pw_hash_log=""
dash_pw_rc=""
dash_pw_bytes_apply() {
    export DOCKER_LOG="$V/hash.log"
    : >"$DOCKER_LOG"
    out=$(dash_pw_apply "$1" "$2" "" "${3:-}")
    dash_pw_rc=$?
    dash_pw_hash_log=$(cat "$DOCKER_LOG")
}
dash_pw_assert_refused() {
    local label="$1" bytes="$2"
    assert_rc "$label fails apply" "$dash_pw_rc" 1
    assert_contains "$label: the byte count is named" "$out" "dashboard.auth.password is $bytes bytes"
    assert_contains "$label: the 72-byte limit is named" "$out" "accepts at most 72 bytes"
    assert_not_contains "$label: refused before the hash is tried" "$dash_pw_hash_log" "hash-password"
}
dash_pw_assert_hashed() {
    local label="$1"
    assert_rc "$label: apply succeeds" "$dash_pw_rc" 0
    assert_not_contains "$label: within the limit" "$out" "accepts at most 72 bytes"
    assert_contains "$label: reaches the hash, so the limit is not lower" "$dash_pw_hash_log" "hash-password"
}
dash_pw_bytes_cases() {
    local loc="$1"
    echo "-- LC_ALL=$loc --"
    dash_pw_bytes_apply "$loc" "$(printf 'a%.0s' $(seq 73))"
    dash_pw_assert_refused "73 ASCII characters" 73
    dash_pw_bytes_apply "$loc" "$(printf 'ä%.0s' $(seq 37))"
    dash_pw_assert_refused "37 two-byte characters" 74
    dash_pw_bytes_apply "$loc" "$(printf 'a%.0s' $(seq 72))"
    dash_pw_assert_hashed "72 ASCII characters"
    dash_pw_bytes_apply "$loc" "$(printf 'ä%.0s' $(seq 36))"
    dash_pw_assert_hashed "36 two-byte characters"
}
dash_pw_bytes_cases C
dash_pw_bytes_cases C.UTF-8

echo "== an unchanged password over 72 bytes keeps the hash it has =="
dash_pw_long=$(printf 'a%.0s' $(seq 73))
dash_pw_fp="DASHBOARD_AUTH_PW_FP=$(printf '%s' "$dash_pw_long" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
dash_pw_stored_hash=$(printf '%s' '$2y$14$UNITTESTstoredhashvalue00000000000000000000000' | openssl base64 -A)
dash_pw_bytes_apply C "$dash_pw_long" "$dash_pw_fp"$'\n'"DASHBOARD_AUTH_HASH_B64=$dash_pw_stored_hash"
assert_rc "an unchanged 73-character password: apply succeeds" "$dash_pw_rc" 0
assert_contains "an unchanged 73-character password still reaches the end of validation" "$out" "Rendering environment configuration"
assert_not_contains "an unchanged 73-character password is not refused" "$out" "accepts at most 72 bytes"
assert_not_contains "an unchanged 73-character password is not re-hashed" "$dash_pw_hash_log" "hash-password"
assert_contains "an unchanged 73-character password keeps the hash it was given" "$(cat "$V/.env")" "DASHBOARD_AUTH_HASH_B64=$dash_pw_stored_hash"
dash_pw_bytes_apply C "$dash_pw_long" "$dash_pw_fp"$'\n'"DASHBOARD_AUTH_HASH_B64="
dash_pw_assert_refused "a matching fingerprint with an empty hash" 73
dash_pw_bytes_apply C "$dash_pw_long" "$dash_pw_fp"
dash_pw_assert_refused "a matching fingerprint with no hash line" 73
