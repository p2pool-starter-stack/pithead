# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== unit: status holds the miner only on the dashboard's global syncing gate (#3351) =="
# `pithead status` must agree with /api/state.syncing: a Tari row stuck at "loading" while Tari is
# off (TARI_REQUIRED=false) is passive and never reads as a miner hold.
mk_tmpdir SH
mkdir -p "$SH/bin"
cat >"$SH/bin/curl" <<'CURL'
#!/usr/bin/env bash
printf '%s' "$CURL_BODY"
CURL
chmod +x "$SH/bin/curl"
sh_tari_off='{"syncing":false,"sync":{"monero":{"state":"done"},"tari":{"state":"loading","percent":0,"current":0,"target":0,"remaining":0}}}'
assert_eq "tari loading with syncing=false -> no hold message" \
    "$(CURL_BODY="$sh_tari_off" PATH="$SH/bin:$PATH" run_sourced "$SANDBOX" dashboard_sync_progress 2>&1)" ""
sh_mixed='{"syncing":true,"sync":{"monero":{"state":"syncing","percent":42,"current":100,"target":238,"remaining":138},"tari":{"state":"loading"}}}'
printf 'TARI_REQUIRED=false\n' >"$SH/env"
out="$(PITHEAD_ENV_FILE="$SH/env" CURL_BODY="$sh_mixed" PATH="$SH/bin:$PATH" run_sourced "$SANDBOX" dashboard_sync_progress 2>&1)"
assert_contains "monero syncing still holds" "$out" "held until it completes"
assert_not_contains "non-required tari row is not listed" "$out" "tari"
sh_rows="$(awk '$2 == "monero" || $2 == "tari" {print $2}' <<<"$out" | paste -sd , -)"
assert_eq "non-required Tari leaves only the Monero sync row" "$sh_rows" "monero"
sh_guide="$(awk '/^### 1\.6 / {section=1; next} section && /^### / {exit} section {print}' "$ROOT/docs/dev/manual-qa/diy/01-fresh-install.md")"
assert_contains "fresh-install step 1.6 agrees with the non-required Tari fixture" \
    "$sh_guide" "Sync-hold rows: \`$sh_rows\` in both fresh runs (default and beta opt-in)."
unset sh_rows sh_guide
printf 'TARI_REQUIRED=true\n' >"$SH/env"
out="$(PITHEAD_ENV_FILE="$SH/env" CURL_BODY="$sh_mixed" PATH="$SH/bin:$PATH" run_sourced "$SANDBOX" dashboard_sync_progress 2>&1)"
assert_contains "required tari row is listed" "$out" "tari"
sh_refused='{"syncing":true,"sync":{"monero":{"state":"unavailable","percent":null,"current":null,"target":null,"remaining":null},"tari":{"state":"syncing","percent":42,"current":100,"target":238,"remaining":138}}}'
out="$(PITHEAD_ENV_FILE="$SH/env" CURL_BODY="$sh_refused" PATH="$SH/bin:$PATH" run_sourced "$SANDBOX" dashboard_sync_progress 2>&1)"
assert_contains "required tari still holds beside a refused monero node" "$out" "42% (100 / 238 blocks, 138 to go)"
assert_not_contains "a refused monero node is not listed as syncing" "$out" "monero"
rm -rf "$SH"
