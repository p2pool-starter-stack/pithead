# shellcheck shell=bash
readonly BUNDLE_REDACT_SED='s/(--rpc-login|--http-access-token|--tls-fingerprint)[= ][^ ]+/\1 [redacted]/g
s/(--wallet[ =])[^-[:space:]][^[:space:]]*/\1[redacted-address]/g
s/(--merge-mine[ =][^[:space:]]+[[:space:]]+)[^-[:space:]][^[:space:]]*/\1[redacted-address]/g
s/[a-z2-7]{56}\.onion/[redacted].onion/g
s/(^|[^0-9A-Za-z])([48][1-9A-HJ-NP-Za-km-z]{94}([1-9A-HJ-NP-Za-km-z]{11})?)([^0-9A-Za-z]|$)/\1[redacted-address]\4/g
s/(^|[^0-9A-Za-z])([48][1-9A-HJ-NP-Za-km-z]{94}([1-9A-HJ-NP-Za-km-z]{11})?)([^0-9A-Za-z]|$)/\1[redacted-address]\4/g
s/(^|[^A-Za-z0-9_])([A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|TOKENS|LOGIN|USERNAME|USER|KEY|WALLET|WALLET_ADDRESS|PING_URL|EXPLORER_URL|NTFY_URL|WEBHOOK_URLS|HASH_B64|PW_FP|DONOR_ID|SOURCE))=(.*[^]},"\\[:space:]])?([]},"\\[:space:]]*)$/\1\2=[redacted]\5/g'
