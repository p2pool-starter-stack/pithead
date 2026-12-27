# shellcheck shell=bash
_os_redact_addr_filter() {
    local up='PASSWORD|PASSWD|SECRET|TOKENS?|LOGIN|USERNAME|USER|KEY|WALLET|WALLET_ADDRESS|PING_URL|EXPLORER_URL|NTFY_URL|WEBHOOK_URLS|HASH_B64|PW_FP|DONOR_ID|SOURCE'
    local low name rules=()
    low=$(printf '%s' "$up" | tr '[:upper:]' '[:lower:]')
    for name in "[A-Za-z0-9_]*($up)" "[a-z0-9_]*($low)"; do
        rules+=(
            -e "s/($name)=[\"{[].*\$/\\1=[redacted]/"
            -e "s/($name)='[^']*'/\\1=[redacted]/g"
            -e "s/($name)=[^\"'{[][^\"]*(\"|\$)/\\1=[redacted]\\3/g"
        )
    done
    rules+=(
        -e "s/(\"[A-Za-z0-9_]*($low)\"[[:space:]]*:[[:space:]]*\")([^\"\\\\]|\\\\.)*/\\1[redacted]/g"
        -e "s/(\\\\\"[A-Za-z0-9_]*($low)\\\\\"[[:space:]]*:[[:space:]]*\\\\\")([^\"\\\\]|\\\\[^\"])*/\\1[redacted]/g"
        -e "s/([a-z0-9_]*($low):[[:space:]]+)[^[:space:]\"{[][^[:space:],}]*/\\1[redacted]/g"
    )
    sed -E \
        -e $'s/(\x1b\\[[0-9;]*[A-Za-z])/\\1\x01/g' \
        -e "s/\\('[1-9A-HJ-NP-Za-km-z]{1,12}…'/('[redacted-prefix]'/g" |
        bundle_redact_log |
        sed -E "${rules[@]}" \
            -e 's/[1-9A-HJ-NP-Za-km-z]{85,}/[redacted-address]/g' \
            -e $'s/\x01//g'
}
os_redact_addr() (
    # shellcheck source=lib/pithead/07-support-bundle.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07-support-bundle.sh" &&
        _os_redact_addr_filter
)
# Per-line so a live stream is not held in pipe buffers; a final unterminated line is still emitted.
os_redact_addr_lines() (
    # shellcheck source=lib/pithead/07-support-bundle.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07-support-bundle.sh" || exit 1
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "$line" | _os_redact_addr_filter
    done
)
os_redact_net() (
    # shellcheck source=lib/pithead/07a-support-bundle-collect.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07a-support-bundle-collect.sh" &&
        sed -E \
            -e $'s#@(sha256:[0-9a-f])#\x01\\1#g' \
            -e 's#[^][:space:]"/:]+:[^[:space:]"]*@[^[:space:]"/,]*#[redacted]@[redacted-host]#g' \
            -e $'s#\x01#@#g' |
        bundle_redact_addrs | sed -E \
            -e 's#[A-Za-z0-9.-]*[A-Za-z][A-Za-z0-9.-]*:[0-9]{2,5}([^0-9A-Za-z]|$)#[redacted-host]\1#g' \
            -e 's#([A-Za-z0-9-]+\.)+[A-Za-z][A-Za-z0-9-]*/#[redacted-host]/#g' \
            -e 's#lookup [^ ]+#lookup [redacted-host]#g'
)
