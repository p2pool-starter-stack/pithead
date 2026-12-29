#!/bin/sh
set -eu

# Optional stratum-miner auth (#152). Compose's command LIST can't omit an element: a
# `${PROXY_STRATUM_PASSWORD:+--access-password=...}` item renders a stray '' positional arg when the
# password is unset (xmrig-proxy logs `unsupported non-option argument ''`). So the flag is passed as
# an env var and appended HERE instead — an empty/unset value appends nothing, no stray arg. Mirrors
# p2pool's entrypoint word-splitting of $P2POOL_FLAGS.
if [ -n "${PROXY_STRATUM_PASSWORD:-}" ]; then
    set -- "$@" "--access-password=$PROXY_STRATUM_PASSWORD"
fi

# Stratum-over-TLS (#261): with the cert flags present, xmrig-proxy autodetects TLS vs cleartext
# per-connection on the same bind — no second port. Same append-here pattern as the password.
# TLS_MOUNT is fixed by the compose mount; the override exists so the shell suite can exercise
# this branch against a temp dir instead of a root-owned /tls.
TLS_MOUNT="${PROXY_TLS_MOUNT:-/tls}"
if [ "${PROXY_STRATUM_TLS:-false}" = "true" ] && [ -f "$TLS_MOUNT/cert.pem" ] && [ -f "$TLS_MOUNT/key.pem" ]; then
    set -- "$@" "--tls-cert=$TLS_MOUNT/cert.pem" "--tls-cert-key=$TLS_MOUNT/key.pem"
elif [ "${PROXY_STRATUM_TLS:-false}" = "true" ]; then
    missing=""
    [ -f "$TLS_MOUNT/cert.pem" ] || missing="$TLS_MOUNT/cert.pem"
    [ -f "$TLS_MOUNT/key.pem" ] || missing="${missing:+$missing and }$TLS_MOUNT/key.pem"
    echo "xmrig-proxy: stratum TLS is on but the key pair is incomplete (missing: $missing); starting without TLS (cleartext only). Run './pithead apply' to create the key pair again and restart xmrig-proxy, then pin the new fingerprint on each rig." >&2 || true
fi

_quiet_repeats() {
    _qr_last_a=0 _qr_hidden_a=0 _qr_last_b=0 _qr_hidden_b=0
    while IFS= read -r _qr_line || [ -n "$_qr_line" ]; do
        case $_qr_line in
        *"$1"*"$2"*) _qr_last=$_qr_last_a _qr_hidden=$_qr_hidden_a ;;
        *"$2"*) _qr_last=$_qr_last_b _qr_hidden=$_qr_hidden_b ;;
        *)
            printf '%s\n' "$_qr_line"
            continue
            ;;
        esac
        _qr_now=$(date +%s 2>/dev/null) || _qr_now=$((_qr_last + 60))
        [ "$_qr_now" -ge "$_qr_last" ] || _qr_last=$((_qr_now - 60))
        if [ $((_qr_now - _qr_last)) -ge 60 ]; then
            [ "$_qr_hidden" -eq 0 ] || printf '[%s] %s similar lines hidden in the last minute\n' "$3" "$_qr_hidden"
            printf '%s\n' "$_qr_line"
            _qr_last=$_qr_now _qr_hidden=0
        else
            _qr_hidden=$((_qr_hidden + 1))
        fi
        case $_qr_line in
        *"$1"*"$2"*) _qr_last_a=$_qr_last _qr_hidden_a=$_qr_hidden ;;
        *) _qr_last_b=$_qr_last _qr_hidden_b=$_qr_hidden ;;
        esac
    done
    [ "$_qr_hidden_a" -eq 0 ] || printf '[%s] %s similar lines hidden in the last minute\n' "$3" "$_qr_hidden_a"
    [ "$_qr_hidden_b" -eq 0 ] || printf '[%s] %s similar lines hidden in the last minute\n' "$3" "$_qr_hidden_b"
}

_exec_quiet() {
    _qr_pat=$1 _qr_end=$2 _qr_name=$3
    shift 3
    _qr_dir=${ENTRYPOINT_RUN_DIR:-/tmp}
    _qr_fifo="$_qr_dir/$_qr_name-log.fifo"
    rm -f "$_qr_fifo"
    mkfifo "$_qr_fifo" 2>/dev/null || {
        echo "[$_qr_name-entrypoint] cannot create the log fifo: retry lines are not rate-limited" >&2
        ln -sfn "/proc/$$" "$_qr_dir/$_qr_name.proc" 2>/dev/null || :
        exec "$@"
    }
    _qr_pid='' _qr_stop=''
    trap '_qr_stop=1; [ -z "$_qr_pid" ] || kill -TERM "$_qr_pid" 2>/dev/null || :' TERM INT
    exec 3<>"$_qr_fifo" 4<"$_qr_fifo" 5>"$_qr_fifo" 3>&-
    rm -f "$_qr_fifo"
    (
        exec <&4 4<&- 5>&-
        _quiet_repeats "$_qr_pat" "$_qr_end" "$_qr_name"
    ) &
    _qr_filter=$!
    (
        exec >&5 2>&1 4<&- 5>&-
        exec "$@"
    ) &
    _qr_pid=$!
    exec 4<&- 5>&-
    ln -sfn "/proc/$_qr_pid" "$_qr_dir/$_qr_name.proc" 2>/dev/null || :
    [ -z "$_qr_stop" ] || kill -TERM "$_qr_pid" 2>/dev/null || :
    _qr_rc='' _qr_gone=0
    while [ "$_qr_gone" -lt 3 ]; do
        _qr_got=0
        wait "$_qr_pid" 2>/dev/null || _qr_got=$?
        if [ -n "$_qr_stop" ] && [ "$_qr_gone" -gt 0 ]; then
            case $_qr_got in
            127 | 255 | -*)
                _qr_rc=${_qr_rc:-143}
                break
                ;;
            esac
        fi
        _qr_rc=$_qr_got
        [ "$_qr_rc" -gt 128 ] || break
        kill -0 "$_qr_pid" 2>/dev/null || _qr_gone=$((_qr_gone + 1))
    done
    while kill -0 "$_qr_filter" 2>/dev/null; do
        wait "$_qr_filter" || :
    done
    exit "$_qr_rc"
}

_exec_quiet 'connect error: ' '"connection refused"' xmrig-proxy xmrig-proxy "$@"
