# shellcheck shell=bash
REDACT_LABEL_WORDS="PASSWORD PASSWD SECRET TOKEN LOGIN USERNAME USER KEY WALLET_ADDRESS PING_URL EXPLORER_URL NTFY_URL WEBHOOK_URLS HASH_B64 PW_FP DONOR_ID SOURCE --WALLET --MERGE-MINE .ONION"
redact_overlaps_label() {
    local p="${1^^}" w i
    for w in $REDACT_LABEL_WORDS; do
        for ((i = 0; i + 3 <= ${#w}; i++)); do
            [[ "$p" != *"${w:i:3}"* ]] || return 0
        done
    done
    return 1
}
redact_it_password() {
    local v part
    local -a parts=()
    for v in "${IT_DASHBOARD_PASSWORD:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        while IFS= read -r part || [ -n "$part" ]; do
            [ -n "$part" ] || continue
            [ "${1:-}" != first ] || { [ "${#part}" -ge 8 ] && ! redact_overlaps_label "$part"; } || continue
            parts+=("$part")
        done <<<"$v"
    done
    if [ "${#parts[@]}" -eq 0 ]; then
        cat
        return
    fi
    LC_ALL=C awk '
        NR == FNR { pw[++n] = $0; next }
        {
            line = $0; hit = 0; split("", m)
            for (j = 1; j <= n; j++) {
                off = 0
                while ((i = index(substr(line, off + 1), pw[j])) > 0) {
                    s = off + i
                    for (k = s; k < s + length(pw[j]); k++) m[k] = 1
                    hit = 1; off = s
                }
            }
            if (!hit) { print line; next }
            out = ""; L = length(line); k = 1
            while (k <= L) {
                if (k in m) {
                    out = out "<redacted>"
                    while (k <= L && (k in m)) k++
                } else {
                    b = k
                    while (k <= L && !(k in m)) k++
                    out = out substr(line, b, k - b)
                }
            }
            print out
        }' <(printf '%s\n' "${parts[@]}") -
}

redact_onions() { sed -E 's/[a-z2-7]{56}\.onion/<redacted>.onion/g'; }
