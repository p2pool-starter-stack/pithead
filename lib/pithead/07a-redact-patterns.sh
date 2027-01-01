# shellcheck shell=bash
readonly BUNDLE_REDACT_SED='s/(^|[^A-Za-z0-9_])([A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|TOKENS|LOGIN|USERNAME|USER|KEY|WALLET|WALLET_ADDRESS|PING_URL|EXPLORER_URL|NTFY_URL|WEBHOOK_URLS|HASH_B64|PW_FP|DONOR_ID|SOURCE))=[^"\\]*(\\.[^"\\]*)*/\1\2=[redacted]/g
/^[[:space:]]*([{[]|"[^"\\]*(\\.[^"\\]*)*")([][{}:,.+[:space:]0-9-]|[0-9][eE][+-]?[0-9]|true|false|null|"[^"\\]*(\\.[^"\\]*)*")*$/!s/(^|[^A-Za-z0-9_])([A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|TOKENS|LOGIN|USERNAME|USER|KEY|WALLET|WALLET_ADDRESS|PING_URL|EXPLORER_URL|NTFY_URL|WEBHOOK_URLS|HASH_B64|PW_FP|DONOR_ID|SOURCE))=.*/\1\2=[redacted]/
/^[[:space:]]*([{[]|"[^"\\]*(\\.[^"\\]*)*")([][{}:,.+[:space:]0-9-]|[0-9][eE][+-]?[0-9]|true|false|null|"[^"\\]*(\\.[^"\\]*)*")*$/s/(^|[^A-Za-z0-9_])([A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|TOKENS|LOGIN|USERNAME|USER|KEY|WALLET|WALLET_ADDRESS|PING_URL|EXPLORER_URL|NTFY_URL|WEBHOOK_URLS|HASH_B64|PW_FP|DONOR_ID|SOURCE))=\[redacted\]"[[:space:]]*[^]},:[:space:]].*/\1\2=[redacted]/
s/(--rpc-login|--http-access-token|--tls-fingerprint)[= ][^ ]+/\1 [redacted]/g
s/(--wallet[ =])[^-[:space:]][^[:space:]]*/\1[redacted-address]/g
s/(--merge-mine[ =][^[:space:]]+[[:space:]]+)[^-[:space:]][^[:space:]]*/\1[redacted-address]/g
s/[a-z2-7]{56}\.onion/[redacted].onion/g
s/(][[:space:]]{2,}password: )[^[:space:]]+/\1[redacted]/g
s/(One-time token: )[^[:space:]]+/\1[redacted]/g
s/(^|[^0-9A-Za-z])([48][1-9A-HJ-NP-Za-km-z]{94}([1-9A-HJ-NP-Za-km-z]{11})?)([^0-9A-Za-z]|$)/\1[redacted-address]\4/g
s/(^|[^0-9A-Za-z])([48][1-9A-HJ-NP-Za-km-z]{94}([1-9A-HJ-NP-Za-km-z]{11})?)([^0-9A-Za-z]|$)/\1[redacted-address]\4/g'
