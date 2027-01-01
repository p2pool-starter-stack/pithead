# shellcheck shell=bash
: "${STACK_SUITE:?source through tests/stack/run.sh}"

echo "== raw config document refusals =="
parser_out="$(python3 "$ROOT/tests/stack/lib/config-document-parser.py" 2>&1)"
assert_rc "CLI raw parser cases pass (duplicates, secrets, valid, request and malformed)" "$?" 0
if [ "$FAIL" -ne 0 ]; then printf '%s\n' "$parser_out"; fi
build_val_sandbox
for raw in \
    '{"monero":{},"monero":{}}' \
    '{"dashboard":{"auth":{"password":"first","password":"last"}}}' \
    '{"dashboard":{"auth":{"password":"PASTE_secret"}}}' \
    '{"telegram":{"bot_token":"YOUR_token"}}' \
    '{"telegram":{"chat_id":"paste_chat"}}' \
    '{"monero":{"node_username":"YOUR_user"}}' \
    '{"monero":{"node_password":"PASTE_secret"}}' \
    '{"workers":{"list":[{"token":"YOUR_token"}]}}'; do
    for verb in preview apply setup up; do
        seed_env
        case "$verb" in
        preview) args=(apply --dry-run) ;;
        apply) args=(apply -y) ;;
        setup) args=(setup --skip-deps --skip-optimize) && rm "$V/.env" ;;
        up) args=(up) ;;
        esac
        printf '%s\n' "$raw" >"$V/config.json"
        cp "$V/config.json" "$V/config.before"
        [ ! -f "$V/.env" ] || cp "$V/.env" "$V/env.before"
        out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead "${args[@]}" 2>&1)"
        assert_rc "$verb refuses $raw" "$?" 1
        case "$raw" in
        *'first'*) expected='dashboard.auth.password' ;;
        *'"monero":{},'*) expected='monero' ;;
        *'"password"'*) expected='dashboard.auth.password' ;;
        *'"bot_token"'*) expected='telegram.bot_token' ;;
        *'"chat_id"'*) expected='telegram.chat_id' ;;
        *'"node_username"'*) expected='monero.node_username' ;;
        *'"node_password"'*) expected='monero.node_password' ;;
        *) expected='workers.list[0].token' ;;
        esac
        assert_contains "$verb names the rejected path" "$out" "$expected"
        assert_not_contains "$verb never reveals the placeholder" "$out" 'PASTE_secret'
        cmp -s "$V/config.json" "$V/config.before"
        assert_rc "$verb leaves raw config unchanged" "$?" 0
        if [ "$verb" = setup ]; then
            assert_eq "setup wrote no env" "$(test -e "$V/.env" && echo written || echo absent)" absent
        else
            cmp -s "$V/.env" "$V/env.before"
            assert_rc "$verb leaves env unchanged" "$?" 0
        fi
    done
done

# The control writer can bypass HTTP: the host must inspect the raw request before jq staging.
build_control_sandbox
seed_control_env
control_config mini
out="$(cd "$C" && PATH="$C/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "valid control baseline provisions" "$?" 0
id=abcdefab-1234-4abc-8abc-123456789012
for raw in \
    '{"dashboard":{"auth":{"password":"first","password":"last"}}}' \
    '{"telegram":{"bot_token":"PASTE_secret"}}'; do
    printf '{"id":"%s","action":"preview","actor":"test","config":%s}\n' "$id" "$raw" >"$C/data/control/requests/$id.json"
    out="$(cd "$C" && PATH="$C/bin:$PATH" ./pithead control-run-pending 2>&1)"
    assert_rc "host drains invalid raw request" "$?" 0
    result="$(cat "$C/data/control/results/$id.json")"
    assert_contains "host refuses before staging" "$result" 'rejected'
    case "$raw" in
    *first*) assert_contains "host names duplicate path" "$result" 'dashboard.auth.password' ;;
    *) assert_contains "host names placeholder path" "$result" 'telegram.bot_token' ;;
    esac
    assert_eq "invalid request was never staged" "$(test -e "$C/data/control/staged/$id.json" && echo staged || echo absent)" absent
    rm -f "$C/data/control/results/$id.json"
done

# A staged intent is rechecked before policy/approval parsing can discard repeated keys.
mkdir -p "$C/data/control/staged"
printf '{"dashboard":{"auth":{"password":"first","password":"last"}}}\n' >"$C/data/control/staged/$id.json"
out="$(run_sourced "$C" control_approval_gate "$C/data/control/staged/$id.json" APPLY "$id" test null "$C/data/control" 2>&1)"
assert_rc "commit gate rejects duplicated staged key" "$?" 1
assert_contains "commit gate names duplicated staged key" "$out" 'dashboard.auth.password'
unset raw verb args expected id result

echo "== workers.api_port bounds (#3358) =="
# The fleet default worker API port renders to XMRIG_API_PORT, so it is bounded like a per-rig port.
wap_case() { # <api_port-json> <label>
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "dashboard":{"secure":true,"host":"box.lan"}, "workers":{"api_port":%s} }\n' "$CFG_VECTOR_XMR" "$1" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    rc=$?
    assert_rc "invalid workers.api_port rejected" "$rc" "1"
    assert_contains "invalid workers.api_port message" "$out" "workers.api_port must be an integer between 1 and 65535"
}
wap_case 0 "workers.api_port 0"
wap_case 65536 "workers.api_port 65536"
wap_case -1 "negative workers.api_port"
wap_case true "boolean workers.api_port"
wap_case false "false workers.api_port"
wap_case 80.5 "fractional workers.api_port"
wap_case 8080.0 "float-spelled workers.api_port"
wap_case 1e3 "exponent-spelled workers.api_port"
wap_case '"8080"' "string workers.api_port"
wap_ok() { # <port>: a boundary value applies and renders verbatim
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "dashboard":{"secure":true,"host":"box.lan"}, "workers":{"api_port":%s} }\n' "$CFG_VECTOR_XMR" "$1" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    rc=$?
    assert_rc "boundary workers.api_port applies" "$rc" "0"
    assert_eq "boundary workers.api_port renders XMRIG_API_PORT" "$(run_sourced "$V" env_get_file "$V/.env" XMRIG_API_PORT)" "$1"
}
wap_ok 1
wap_ok 65535

wap_null() {
    seed_env
    jq -n --arg wallet "$CFG_VECTOR_XMR" --arg tari "$VALID_TARI" '{monero:{mode:"local",wallet_address:$wallet,node_username:"u",node_password:"p"},tari:{wallet_address:$tari},p2pool:{pool:"main"},dashboard:{secure:true,host:"box.lan"},workers:{api_port:null}}' >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    assert_rc "null workers.api_port applies" "$?" 0
    assert_eq "null workers.api_port renders default" "$(run_sourced "$V" env_get_file "$V/.env" XMRIG_API_PORT)" 8080
    jq 'del(.workers.api_port)' "$V/config.json" >"$V/config.absent"
    mv "$V/config.absent" "$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    assert_rc "absent workers.api_port applies" "$?" 0
    assert_eq "absent workers.api_port renders same default" "$(run_sourced "$V" env_get_file "$V/.env" XMRIG_API_PORT)" 8080
}
wap_null
assert_contains "workers.api_port documentation states null semantics" "$(grep '^| `workers.api_port`' "$ROOT/docs/configuration.md")" null
assert_contains "worker probe documentation states null semantics" "$(grep '^`workers.api_port` ' "$ROOT/docs/workers.md")" 'omitted or set to `null`'
assert_contains "worker probe documentation states the default port" "$(grep '^`workers.api_port` ' "$ROOT/docs/workers.md")" 8080

echo "== config: nested data dirs and dashboard.secure normalization =="
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p","data_dir":"/srv/pithead/monero"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main","data_dir":"/srv/pithead"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
rc=$?
assert_rc "nested data dirs rejected" "$rc" "1"
assert_contains "nested data dirs message names both keys" "$out" "monero.data_dir (/srv/pithead/monero) and p2pool.data_dir (/srv/pithead) overlap"
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p","data_dir":"/srv/pithead/monero"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main","data_dir":"/srv/pithead/"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
rc=$?
assert_rc "nested data dirs with a trailing slash on the parent rejected" "$rc" "1"
assert_contains "trailing-slash nesting message names both keys" "$out" "monero.data_dir (/srv/pithead/monero) and p2pool.data_dir (/srv/pithead/) overlap"
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p","data_dir":"/srv/pithead/monero"}, "tari":{"wallet_address":"'"$VALID_TARI"'","data_dir":"/srv/pithead/tari"}, "p2pool":{"pool":"main","data_dir":"/srv/pithead/p2pool"}, "tor":{"data_dir":"/srv/pithead/tor"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_not_contains "sibling data dirs under a shared root are not an overlap" "$out" "overlap"

for sec in '"TRUE"' 1 '"yes"'; do
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "dashboard":{"secure":%s,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" "$sec" >"$V/config.json"
    (cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
    assert_eq "dashboard.secure $sec renders as true" "$(run_sourced "$V" env_get_file "$V/.env" DASHBOARD_SECURE)" "true"
done

echo "== pasted payout address: subaddress, trailing space and trailing newline (#4352) =="
paste_config() {
    jq -n --arg m "$1" --arg t "$VALID_TARI" \
        '{monero:{mode:"local",wallet_address:$m,node_username:"u",node_password:"p"},
          tari:{wallet_address:$t},p2pool:{pool:"main"},dashboard:{secure:true,host:"box.lan"}}' >"$V/config.json"
}
paste_apply() { (cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1); }

seed_env
paste_config "$VALID_SUBADDR"
out="$(paste_apply)"
assert_rc "a pasted subaddress is refused" "$?" 1
assert_contains "the subaddress refusal names the type and the fix" "$out" "SUBADDRESS (starts with 8)"
assert_contains "the subaddress refusal says to use the primary address" "$out" "PRIMARY/standard Monero address (starts with 4)"

seed_env
paste_config "$VALID_PRIMARY "
out="$(paste_apply)"
assert_rc "a primary address pasted with a trailing space is refused" "$?" 1
assert_contains "the trailing-space refusal counts the extra character" "$out" "96 chars"
assert_contains "the trailing-space refusal calls it not a valid primary address" "$out" "is not a valid Monero primary address"

seed_env
paste_config "$VALID_PRIMARY"$'\n'
out="$(paste_apply)"
assert_rc "a primary address pasted with a trailing newline is refused" "$?" 1
assert_contains "the trailing-newline refusal names the control character" "$out" "control character or newline"

seed_env
paste_config "$VALID_PRIMARY"
out="$(paste_apply)"
assert_rc "a clean primary address applies" "$?" 0
assert_not_contains "a clean primary address raises no wallet complaint" "$out" "monero.wallet_address"
