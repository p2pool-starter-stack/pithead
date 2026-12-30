# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

_tls_repair_fp() {
    local src
    if [ "$1" = served ]; then
        src="timeout 10 openssl s_client -connect 127.0.0.1:$2 </dev/null 2>/dev/null | openssl x509"
    else
        src="openssl x509 -in $(quote_arg "$2/cert.pem")"
    fi
    rx "$src -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]'" 2>/dev/null
}

_tls_repair_wait() {
    local deadline
    deadline=$(($(now_s) + 90))
    until rx "$1" >/dev/null 2>&1; do
        [ "$(now_s)" -lt "$deadline" ] || return 1
        sleep 3
    done
}

_tls_repair_started() { rx 'docker inspect xmrig-proxy --format "{{.State.StartedAt}}"' 2>/dev/null; }

_tls_repair_pair() {
    rx "r=; test -x $1 || r='sudo -n'; if \$r test -e $1/cert.pem || \$r test -e $1/key.pem; then echo present; elif \$r test -x $1; then echo absent; fi" 2>/dev/null
}

run_stratum_tls_repair() {
    # shellcheck disable=SC2034
    IT_CURRENT_SCENARIO="stratum-tls-repair"
    echo ""
    it_log "── stratum TLS key pair repair phase (#261) ────────────"

    local dir port qdir f1 f2 disk s1 s2 out log="$OUT_DIR/stratum-tls-repair.apply.log"
    dir="$(env_on_box PROXY_TLS_DIR)"
    port="$(env_on_box STRATUM_PORT)"
    [ -n "$port" ] || port=3333
    qdir="$(quote_arg "$dir")"
    case "$(_tls_repair_pair "$qdir")" in
    absent) ;;
    present)
        it_skip_phase "stratum-tls-repair" "a stratum key pair already exists on this box; this phase would replace it" "by-design"
        return 0
        ;;
    *)
        it_fail "the box answers whether it holds a stratum key pair (#261)" "no answer for [$dir]; the phase stops, because it could replace a certificate that rigs pin"
        return 1
        ;;
    esac
    if [ "$(svc_state_of "$(service_state xmrig-proxy)")" != running ]; then
        it_fail "xmrig-proxy is running before the stratum TLS repair phase (#261)" "service state: $(service_state xmrig-proxy)"
        return 1
    fi

    it_step "apply with p2pool.stratum_tls enabled…"
    push_config "$(printf '%s' "$BASELINE_CONFIG" | jq '.p2pool.stratum_tls=true')"
    pithead apply -y >"$OUT_DIR/stratum-tls-repair.enable.log" 2>&1 || true
    wait_status_ok 180 || true
    _tls_repair_wait "timeout 10 openssl s_client -connect 127.0.0.1:$port </dev/null 2>/dev/null | openssl x509 -noout" || true
    f1="$(_tls_repair_fp served "$port")"
    assert_ne "stratum TLS on: the proxy completes a TLS handshake (#261)" "$f1" ""
    assert_eq "stratum TLS on: the proxy serves the certificate on disk (#261)" "$f1" "$(_tls_repair_fp disk "$dir")"

    it_step "remove key.pem and restart xmrig-proxy…"
    rx "rm -f $qdir/key.pem || sudo -n rm -f $qdir/key.pem" >/dev/null 2>&1
    rx "docker restart xmrig-proxy" >/dev/null 2>&1
    if _tls_repair_wait "docker logs xmrig-proxy 2>&1 | grep -qF 'key pair is incomplete' && timeout 3 bash -c '</dev/tcp/127.0.0.1/$port'"; then
        it_pass "an incomplete key pair: xmrig-proxy says so and keeps its stratum port open (#261)"
    else
        it_fail "an incomplete key pair: xmrig-proxy says so and keeps its stratum port open (#261)" "no incomplete-pair line or no listener within 90 s"
    fi
    assert_ne "an incomplete key pair: the proxy no longer serves the earlier certificate (#261)" "$(_tls_repair_fp served "$port")" "$f1"
    out="$(pithead doctor 2>&1)"
    assert_contains "an incomplete key pair: doctor reports it (#261)" "$out" "Stratum TLS is on but the key pair is incomplete (missing: key.pem"

    it_step "apply to create a new key pair…"
    s1="$(_tls_repair_started)"
    pithead apply -y >"$log" 2>&1 || true
    wait_status_ok 180 || true
    _tls_repair_wait "timeout 10 openssl s_client -connect 127.0.0.1:$port </dev/null 2>/dev/null | openssl x509 -noout" || true
    s2="$(_tls_repair_started)"
    f2="$(_tls_repair_fp served "$port")"
    disk="$(_tls_repair_fp disk "$dir")"
    assert_eq "apply restarts the running proxy for the new key pair (#261)" \
        "$(grep -qF 'xmrig-proxy is running without the new key pair; restarting it so it serves TLS' "$log" && echo yes || echo no)" "yes"
    assert_eq "the proxy start time moves during that apply (#261)" \
        "$([ -n "$s1" ] && [ -n "$s2" ] && [ "$s1" != "$s2" ] && echo moved || echo "same: [$s1] [$s2]")" "moved"
    assert_ne "after apply: the proxy completes a TLS handshake (#261)" "$f2" ""
    assert_eq "after apply: the proxy serves the new certificate on disk (#261)" "$f2" "$disk"
    assert_ne "after apply: the new certificate is not the earlier one (#261)" "$f2" "$f1"
    out="$(pithead doctor 2>&1)"
    assert_contains "after apply: doctor reports the key pair present (#261)" "$out" "Stratum TLS key pair is present."

    it_step "restoring baseline (stratum TLS off, key pair removed)…"
    push_config "$BASELINE_CONFIG"
    pithead apply -y >"$OUT_DIR/stratum-tls-repair.restore.log" 2>&1 || true
    wait_status_ok 240 || true
    rx "rm -f $qdir/cert.pem $qdir/key.pem || sudo -n rm -f $qdir/cert.pem $qdir/key.pem" >/dev/null 2>&1 || true
    assert_eq "baseline restored: stratum TLS off and no key pair left (#261)" \
        "tls=$(rx 'docker exec xmrig-proxy printenv PROXY_STRATUM_TLS' 2>/dev/null) pair=$(_tls_repair_pair "$qdir")" "tls=false pair=absent"
}
