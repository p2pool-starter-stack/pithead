# shellcheck shell=bash
_os_redact_addr_filter() {
    sed -E \
        -e $'s/(\x1b\\[[0-9;]*[A-Za-z])/\\1\x01/g' \
        -e "s/\\('[1-9A-HJ-NP-Za-km-z]{1,12}…'/('[redacted-prefix]'/g" |
        bundle_redact_log |
        sed -E \
            -e 's/[1-9A-HJ-NP-Za-km-z]{85,}/[redacted-address]/g' \
            -e $'s/\x01//g'
}
os_redact_addr() (
    # shellcheck source=lib/pithead/07-support-bundle.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07-support-bundle.sh" &&
        _os_redact_addr_filter
)
os_redact_wallet_log() {
    LC_ALL=C tr -cd '\11\12\40-\176' |
        sed -E \
            -e 's/([A-Za-z0-9_-]*(key|secret|token|passw|passphrase|seed|mnemonic)[A-Za-z0-9_ -]*["'\'']?[[:space:]]*[=:({[]).*/\1<redacted>/I' \
            -e 's/[0-9a-fA-F]{32,}/[redacted-hex]/g' \
            -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/[redacted-ip]/g' |
        os_redact_addr
}
# Per-line so a live stream is not held in pipe buffers; a final unterminated line is still emitted.
os_redact_addr_lines() (
    # shellcheck source=lib/pithead/07-support-bundle.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07-support-bundle.sh" || exit 1
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "$line" | _os_redact_addr_filter
    done
)
