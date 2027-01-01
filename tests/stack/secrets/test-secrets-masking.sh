# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Secrets stay masked in container-visible copies and are restored only on the host.
# The shared fixture seeds fresh processes and preserves existing config and spool state.

ensure_control_fixture

echo "== black-box: pre-masked prefill copy + host-side secret merge (#440) =="
# The dashboard container never mounts the raw config.json: apply/run-pending render a PRE-MASKED
# copy into the spool's masked/ leg, and the "blank secret keeps the live value" sentinel swap
# happens host-side at staging. Current state: pool mini committed above, node_password "p",
# dashboard password "a control passphrase".
MASKED="$C/data/control/masked/config.json"
[ -f "$MASKED" ] && ok "masked prefill copy rendered by apply" || bad "masked prefill copy rendered by apply" "$MASKED missing"
assert_eq "masked copy is world-readable for the container (644)" "$(file_mode "$MASKED")" "644"
assert_eq "set secret masked to the sentinel" "$(jq -c '.monero.node_password' "$MASKED" 2>/dev/null)" '{"__secret__":true}'
assert_eq "dashboard password masked to the sentinel" "$(jq -c '.dashboard.auth.password' "$MASKED" 2>/dev/null)" '{"__secret__":true}'
assert_eq "non-secret keys survive the masking" "$(jq -r '.p2pool.pool' "$MASKED" 2>/dev/null)" "mini"
case "$(cat "$MASKED")" in
*"a control passphrase"* | *'"p"'*) bad "masked copy holds no secret values" "a secret leaked into $MASKED" ;;
*) ok "masked copy holds no secret values" ;;
esac

# Staleness: a hand-edit to config.json (new BOTSECRET token) is re-masked by the next runner
# pass — run-pending freshens the copy even with an empty request spool.
jq '.telegram = {"bot_token":"BOTSECRET","chat_id":"-100123"}' "$C/config.json" >"$C/config.json.tmp" &&
    mv "$C/config.json.tmp" "$C/config.json"
run_pending >/dev/null
assert_eq "run-pending re-renders the masked copy" "$(jq -c '.telegram.bot_token' "$MASKED" 2>/dev/null)" '{"__secret__":true}'
case "$(cat "$MASKED")" in
*BOTSECRET*) bad "hand-edited secret never reaches the masked copy" "BOTSECRET leaked into $MASKED" ;;
*) ok "hand-edited secret never reaches the masked copy" ;;
esac

# Sync .env with the hand-edited config so the sentinel commit below only changes allowlisted
# P2POOL keys (TELEGRAM_BOT_TOKEN is deliberately NOT dashboard-committable).
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)

# Host-side sentinel swap: a proposal carrying {"__secret__":true} for untouched secrets (what the
# dashboard now submits) stages with the LIVE values merged back in, and a sentinel for an UNSET
# secret collapses to "" instead of leaking a dict into config.json.
UUID5="55555555-5555-4555-8555-555555555555"
jq -n --arg w "$CFG_VECTOR_XMR" --arg id "$UUID5" '{id:$id, action:"preview", actor:"admin", config:{
    monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:{"__secret__":true}},
    tari:{mode:"local",wallet_address:"'"$VALID_TARI"'"}, p2pool:{pool:"main"}, workers:{api_token:{"__secret__":true}},
    telegram:{bot_token:{"__secret__":true},chat_id:"-100123"},
    dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:{"__secret__":true}},control:{enabled:true}}}}' >"$REQS/$UUID5.json"
run_pending >/dev/null
assert_eq "sentinel-carrying preview validates" "$(jq -r '.status' "$RESULTS/$UUID5.json" 2>/dev/null)" "previewed"
assert_eq "sentinel swapped for the live node password at staging" "$(jq -r '.monero.node_password' "$STAGED/$UUID5.json" 2>/dev/null)" "p"
assert_eq "sentinel swapped for the live dashboard password" "$(jq -r '.dashboard.auth.password' "$STAGED/$UUID5.json" 2>/dev/null)" "a control passphrase"
assert_eq "sentinel swapped for the live telegram token" "$(jq -r '.telegram.bot_token' "$STAGED/$UUID5.json" 2>/dev/null)" "BOTSECRET"
assert_eq "sentinel for an unset secret collapses to empty" "$(jq -r '.workers.api_token' "$STAGED/$UUID5.json" 2>/dev/null)" ""
# The container-visible legs of this round trip stay secret-free (the request carried sentinels,
# the merged copy lives only in host-only staged/).
case "$(cat "$RESULTS/$UUID5.json")$(cat "$AUDIT")" in
*BOTSECRET* | *"a control passphrase"*) bad "results/audit stay secret-free on a sentinel preview" "a live secret leaked" ;;
*) ok "results/audit stay secret-free on a sentinel preview" ;;
esac

# Commit the sentinel intent: the committed config.json carries the LIVE secrets ("blank keeps"),
# and the masked prefill copy is re-rendered to match the new state.
printf '{"id":"%s","action":"commit","actor":"admin"}\n' "$UUID5" >"$REQS/$UUID5.json"
run_pending >/dev/null
assert_eq "sentinel commit applies" "$(jq -r '.status' "$RESULTS/$UUID5.json" 2>/dev/null)" "applied"
assert_eq "committed config keeps the live node password" "$(jq -r '.monero.node_password' "$C/config.json")" "p"
assert_eq "committed config keeps the live telegram token" "$(jq -r '.telegram.bot_token' "$C/config.json")" "BOTSECRET"
assert_eq "committed config never carries a sentinel dict" "$(jq -r '[.. | objects | select(.__secret__?)] | length' "$C/config.json")" "0"
assert_eq "masked copy re-rendered after the commit" "$(jq -r '.p2pool.pool' "$MASKED" 2>/dev/null)" "main"
case "$(cat "$MASKED")" in
*BOTSECRET* | *"a control passphrase"*) bad "re-rendered masked copy still holds no secrets" "a secret leaked into $MASKED" ;;
*) ok "re-rendered masked copy still holds no secrets" ;;
esac

echo "== black-box: .env line-injection guard (#33 hardening, per field) =="
# A newline in any config string that renders into .env unquoted would inject a SECOND KEY=value
# line — e.g. PITHEAD_REGISTRY=evil.tld — which the root apply then trusts for every image: pull
# (RCE). parse_and_validate_config (the chokepoint both preview dry-run and real commit run) must
# reject a control character in EVERY string leaf. Build a full valid config, then poison one field.
inject_reject() { # <label> <jq-setter expr using $v>
    jq -n --arg w "$CFG_VECTOR_XMR" --arg v $'legit\nPITHEAD_REGISTRY=evil.tld/attacker' \
        '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},
          tari:{mode:"local",wallet_address:"'"$VALID_TARI"'"}, p2pool:{pool:"main"},
          dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:"a control passphrase"},control:{enabled:true}}}
         | '"$2" >"$C/config.json"
    out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
    rc=$?
    assert_rc "$1 with a newline is rejected by parse_and_validate_config" "$rc" "1"
    assert_contains "$1 rejection names the control-char guard" "$out" "control character"
}
inject_reject "node_password" '.monero.node_password=$v'
inject_reject "node_username" '.monero.node_username=$v'
inject_reject "bot_token" '(.telegram={bot_token:$v})'
inject_reject "api_token" '(.workers={api_token:$v})'
inject_reject "ping_url" '(.healthchecks={ping_url:$v})'
inject_reject "chat_id" '(.telegram={chat_id:$v})'
# Positive: legitimate tokens (no control chars) still validate.
jq -n --arg w "$CFG_VECTOR_XMR" \
    '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},
      tari:{mode:"local",wallet_address:"'"$VALID_TARI"'"}, p2pool:{pool:"main"},
      telegram:{bot_token:"123456:legit-ABC_def"}, workers:{api_token:"tok_legit123"},
      healthchecks:{ping_url:"https://hc-ping.com/abc-123"},
      dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:"a control passphrase"},control:{enabled:true}}}' >"$C/config.json"
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
assert_rc "legitimate secrets still validate" "$?" "0"
# No second line reaches .env: a poisoned config rejected at `apply -y` never renders the attacker key.
jq -n --arg w "$CFG_VECTOR_XMR" --arg v $'legit\nPITHEAD_REGISTRY=evil.tld/attacker' \
    '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},
      tari:{mode:"local",wallet_address:"'"$VALID_TARI"'"}, p2pool:{pool:"main"}, telegram:{bot_token:$v},
      dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:"a control passphrase"},control:{enabled:true}}}' >"$C/config.json"
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
if grep -q 'PITHEAD_REGISTRY' "$C/.env"; then bad "no injected line in .env" "PITHEAD_REGISTRY landed in .env"; else ok "rejected config injects no second .env line"; fi

echo "== black-box: control channel on a published onion requires client-auth (#33 hardening) =="
# A root-capable, funds-redirecting mutation channel must not sit behind only a brute-forceable
# password on an anonymously-reachable onion. control+onion+client_auth=false → refused.
onion_control_config() { # <onion-enabled> <client-auth> -> writes config.json
    jq -n --arg w "$CFG_VECTOR_XMR" --argjson onion "$1" --argjson ca "$2" \
        '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},
          tari:{mode:"local",wallet_address:"'"$VALID_TARI"'"}, p2pool:{pool:"main"},
          dashboard:{secure:true,host:"box.lan",auth:{username:"admin",password:"a strong control passphrase"},
                     onion:{enabled:$onion,client_auth:$ca}, control:{enabled:true}}}' >"$C/config.json"
}
onion_control_config true false
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
assert_rc "control+onion without client_auth is refused" "$?" "1"
assert_contains "refusal names client_auth" "$out" "client_auth"
onion_control_config true true
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
assert_rc "control+onion WITH client_auth validates" "$?" "0"
assert_not_contains "allowed combo raises no client_auth error" "$out" "client_auth"
# control without an onion (LAN) stays allowed — client-auth only gates the published onion.
control_config main
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
assert_rc "control without an onion is allowed" "$?" "0"

control_config main
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)

echo "== black-box: a rotated credential never reaches the apply preview, the console or the control channel =="
CRED_CANARY="credcanary-5c1e9a07"
CRED_STUB="$C/stub-openssl"
mkdir -p "$CRED_STUB"
CRED_REAL_OPENSSL="$(command -v openssl)"
cat >"$CRED_STUB/openssl" <<STUB
#!/bin/sh
if [ "\$1" = rand ]; then printf '%s\n' "$CRED_CANARY"; exit 0; fi
exec "$CRED_REAL_OPENSSL" "\$@"
STUB
chmod +x "$CRED_STUB/openssl"
set_proxy_token() { sed -i.bak "s/^PROXY_AUTH_TOKEN=.*/PROXY_AUTH_TOKEN=$1/" "$C/.env" && rm -f "$C/.env.bak"; }
set_proxy_token ""
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$CRED_STUB:$C/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)"
assert_contains "token rotation reaches the preview as a row" "$out" "PROXY_AUTH_TOKEN"
assert_not_contains "porcelain preview never carries the rotated token" "$out" "$CRED_CANARY"
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$CRED_STUB:$C/bin:$PATH" ./pithead apply --dry-run 2>&1)"
assert_not_contains "console preview never carries the rotated token" "$out" "$CRED_CANARY"
out="$(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$CRED_STUB:$C/bin:$PATH" ./pithead apply -y 2>&1)"
assert_not_contains "apply console output never carries the rotated token" "$out" "$CRED_CANARY"
set_proxy_token ""
CRED_UUID="66666666-6666-4666-8666-666666666666"
jq --arg id "$CRED_UUID" '{id:$id,action:"preview",actor:"admin",config:.}' "$C/config.json" >"$REQS/$CRED_UUID.json"
PATH="$CRED_STUB:$PATH" run_pending >/dev/null
assert_eq "control preview with a rotated token completes" "$(jq -r '.status' "$RESULTS/$CRED_UUID.json" 2>/dev/null)" "previewed"
case "$(cat "$RESULTS/$CRED_UUID.json")$(cat "$AUDIT")" in
*"$CRED_CANARY"*) bad "control result and audit log never carry the rotated token" "token leaked" ;;
*) ok "control result and audit log never carry the rotated token" ;;
esac
set_proxy_token ORIGINALTOKEN
for cred_case in "PROXY_AUTH_TOKEN" "XMRIG_API_AUTH" "TARI_EXPLORER_URL" "FUTURE_API_TOKEN" "FUTURE_PASSWORD" "FUTURE_SECRET" "FUTURE_OAUTH" "FUTURE_SIGNING_KEY" "FUTURE_CREDENTIAL" "FUTURE_COOKIE" "FUTURE_PASSPHRASE"; do
    cred_msg="$(run_sourced "$SANDBOX" describe_change "$cred_case" credold-7f3a credtok-9d41)"
    case "$cred_msg" in
    *credold-7f3a* | *credtok-9d41*) bad "credential-shaped key preview never echoes a value" "$cred_case leaked: $cred_msg" ;;
    *) ok "credential-shaped key preview never echoes a value" ;;
    esac
    [ -n "${cred_msg#*$'\t'}" ] && ok "credential-shaped key preview is not silent" || bad "credential-shaped key preview is not silent" "$cred_case: an empty message skips the approval gate"
done
assert_contains "fallback names the credential key" "$(run_sourced "$SANDBOX" describe_change FUTURE_API_TOKEN a b)" "FUTURE_API_TOKEN updated"
assert_contains "proxy token row says it was regenerated" "$(run_sourced "$SANDBOX" describe_change PROXY_AUTH_TOKEN a b)" "token regenerated"
assert_contains "worker api auth mode is still shown" "$(run_sourced "$SANDBOX" describe_change XMRIG_API_AUTH none token)" "none → token"
assert_contains "a cleared explorer url reads as cleared" "$(run_sourced "$SANDBOX" describe_change TARI_EXPLORER_URL credold-7f3a "")" "Tari explorer URL cleared"
assert_contains "a set explorer url reads as updated" "$(run_sourced "$SANDBOX" describe_change TARI_EXPLORER_URL "" credtok-9d41)" "Tari explorer URL updated"
assert_contains "non-credential keys keep the generic old to new line" "$(run_sourced "$SANDBOX" describe_change FUTURE_THING a b)" "FUTURE_THING: a → b."
assert_eq "an unknown old auth mode is not echoed" "$(run_sourced "$SANDBOX" describe_change XMRIG_API_AUTH credold-7f3a token)" $'INFO\tWorker API auth mode updated.'
assert_eq "an unknown new auth mode is not echoed" "$(run_sourced "$SANDBOX" describe_change XMRIG_API_AUTH token credtok-9d41)" $'INFO\tWorker API auth mode updated.'

echo "== black-box: the dashboard preview result carries no explorer URL or auth value =="
CRED_UUID="77777777-7777-4777-8777-777777777777"
control_config main
jq '.tari.explorer_url="https://u:credold-7f3a@explorer.invalid/" | .workers.api_auth="credold-auth-7f3a"' "$C/config.json" >"$C/cred.json" && mv "$C/cred.json" "$C/config.json"
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
jq --arg id "$CRED_UUID" '{id:$id,action:"preview",actor:"admin",config:(.tari.explorer_url="https://u:credtok-9d41@explorer.invalid/" | .workers.api_auth="none")}' "$C/config.json" >"$REQS/$CRED_UUID.json"
run_pending >/dev/null
assert_eq "explorer URL preview completes" "$(jq -r '.status' "$RESULTS/$CRED_UUID.json" 2>/dev/null)" "previewed"
assert_contains "the explorer change is still named" "$(jq -r '.changes[].msg' "$RESULTS/$CRED_UUID.json" 2>/dev/null)" "Tari explorer URL updated"
case "$(cat "$RESULTS/$CRED_UUID.json")" in
*credold-* | *credtok-*) bad "preview result carries neither old nor new value" "$(jq -c '.preview_values' "$RESULTS/$CRED_UUID.json")" ;;
*) ok "preview result carries neither old nor new value" ;;
esac
rm -f "$RESULTS/$CRED_UUID.json" "$C/data/control/staged/$CRED_UUID.json"
control_config main
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
