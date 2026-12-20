# shellcheck shell=bash
_os_redact_addr_filter() {
    bundle_redact_log |
        sed -E -e 's/[1-9A-HJ-NP-Za-km-z]{85,}/[redacted-address]/g'
}
os_redact_addr() (
    # shellcheck source=lib/pithead/07-support-bundle.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07-support-bundle.sh"
    # shellcheck source=lib/pithead/07a-redact-patterns.sh
    source "${BASH_SOURCE[0]%/*}/../../../lib/pithead/07a-redact-patterns.sh"
    _os_redact_addr_filter
)
