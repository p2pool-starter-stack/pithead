# Defaults an APPLIANCE should carry that a DIY host should not. Applied only where a key is
# ABSENT — an operator who wrote "false" meant it.
#
# tor.auto_heal: opt-in on DIY because restarting Tor drops every circuit, and the stack should
# not reshape an operator's privacy boundary behind their back. On an appliance there is no back
# to go behind: it is headless and unattended, and the failure it heals is SILENT — mining keeps
# working while Healthchecks, Telegram and XvB all go dark at once. Production once sat that way
# for six hours. The heal is probe-driven, rate-limited and bounded, so the risk it guards
# against does not apply the way it does interactively.
apply_appliance_defaults() { # [config, default $CONFIG_FILE]
    local config="${1:-$CONFIG_FILE}" tmp
    [ -f "$config" ] || return 0
    tmp=$(mktemp) || return 1
    if jq --argjson defaults "$(config_defaults appliance)" '
        if .dashboard.control.enabled == null and ((.dashboard.auth.password // "") != "")
          then (.dashboard //= {}) | (.dashboard.control //= {}) | .dashboard.control.enabled = $defaults.dashboard.control.enabled
          else . end' \
        "$config" >"$tmp" && mv "$tmp" "$config"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

# The one selection rule for every reader of the per-worker descriptors (#506): the descriptors
# live at workers.list[] and nowhere else. Until 2.0.0 an empty or absent workers.list fell back
# to the deprecated dashboard.workers[] (#172); that alias is gone (#1832) and a pre-2.0 config
# carrying it is MIGRATED before anything reads it, so no reader needs the fallback any more.
# A set-but-not-an-array workers.list still reaches validation under its own name.
readonly WORKER_LIST_JQ='def worker_list: ((.workers // {}) | .list // []);'

# Validate the per-worker endpoint descriptors (#506): a list of {name, host?, port?, token?, api_token?}
# objects the dashboard uses to override the fleet worker-API defaults per rig. The read-only
# api_token renders to .env bound to host+port; the writable token remains host-only. Validation
# exists to fail an apply LOUDLY on a typo instead of the dashboard silently dropping the entry
# at runtime. The `host` charset matters for #122: it must never be able to smuggle a port, path,
# or userinfo into the dashboard's probe URL.
# ORDER MATTERS (#1832): migrate_legacy_workers runs BEFORE this, so entries that arrived under
# the removed dashboard.workers[] alias are validated here under workers.list[] like any other.
# Validating first would pass an empty list and only then move unvalidated entries in.
validate_worker_endpoints() {
    local dw_err dw_dups
    dw_err=$(jq -r "$WORKER_LIST_JQ"'
        worker_list as $w
        | if (.workers // {}) | type == "object" and has("api_port") and (.api_port != null)
              and ((.api_port | type) != "number" or (.api_port | tostring | test("^[0-9]+$") | not) or .api_port < 1 or .api_port > 65535)
          then "workers.api_port must be an integer between 1 and 65535 (the fleet default worker API port)."
          elif ($w | type) != "array" then "workers.list must be an array of {name, host?, port?, token?, api_token?} objects."
          else [ $w[] |
              if type != "object" then "workers.list entries must be objects (got a \(type))."
              elif (.name | type) != "string" or (.name | test("^[!-~]{1,128}$") | not)
                then "workers.list: every entry needs a \"name\" of 1-128 printable non-space characters (its stratum worker name)."
              elif has("host") and ((.host | type) != "string" or (.host | test("^[A-Za-z0-9._-]{1,253}$") | not))
                then "workers.list[\(.name)].host must be a hostname or IPv4 address (letters, digits, and . _ - only; no port or path)."
              elif has("port") and ((.port | type) != "number" or .port != (.port | floor) or .port < 1 or .port > 65535)
                then "workers.list[\(.name)].port must be an integer between 1 and 65535."
              elif has("control_port") and ((.control_port | type) != "number" or .control_port != (.control_port | floor) or .control_port < 1 or .control_port > 65535)
                then "workers.list[\(.name)].control_port must be an integer between 1 and 65535 (the rig writable control API port, #185)."
              elif has("token") and ((.token | type) != "string" or (.token | test("^[!-~]{1,128}$") | not))
                then "workers.list[\(.name)].token must be 1-128 printable non-space characters."
              elif has("api_token") and ((.api_token | type) != "string" or (.api_token | test("^[!-~]{1,128}$") | not) or (has("host") | not))
                then "workers.list[\(.name)].api_token needs an operator-set host and 1-128 printable non-space characters."
              elif has("watts") and ((.watts | type) != "number" or .watts <= 0 or .watts >= 1000000)
                then "workers.list[\(.name)].watts must be a positive number of watts (a manual power-draw estimate for the energy calculator, #260)."
              elif has("rig_id") and ((.rig_id | type) != "string" or (.rig_id | length) != 32 or (.rig_id | test("^[0-9a-f]{32}$") | not))
                then "workers.list[\(.name)].rig_id must be a 32-character lowercase hex identity id (RigForge rig_id)."
              else empty end
          ] | first // empty end' "$CONFIG_FILE" 2>/dev/null)
    [ -z "$dw_err" ] || error "$dw_err"
    # Duplicate names are legal but only the FIRST declaration counts — surface that, once.
    dw_dups=$(jq -r "$WORKER_LIST_JQ"'[worker_list[] | .name] | group_by(.) | map(select(length > 1) | .[0]) | join(", ")' "$CONFIG_FILE" 2>/dev/null)
    [ -z "$dw_dups" ] || warn "workers.list has duplicate names ($dw_dups) — the first-declared entry wins; a renamed rig needs its config entry updated."
}

# The 1.x -> 2.0 config migration (#1832), and the ONLY code left that understands the two
# deprecated key shapes 2.0.0 removed:
#   dashboard.workers[] -> workers.list[]  (relocated in #506; the fallback read is gone)
#   xmrig_proxy.{enabled,url,donor_id} -> xvb.*  (the block was renamed; the fallback read is gone)
# Migrate once, in place, then refuse: after this runs the old names are keys nothing reads, and
# the control channel's closed-schema check (43-control-approval-and-preview.sh) refuses them like
# any other typo. On a DIY host there is no such check, which is exactly why this migration is the
# safety story and not a convenience — without it a 1.x config would be accepted and its XvB and
# per-rig settings silently ignored.
# MUST RUN BEFORE validate_worker_endpoints (parse_and_validate_config calls it first): migrating
# afterwards would move entries in that validation had already skipped over.
# REFUSES rather than guesses when an old and a new name are BOTH set to DIFFERENT values —
# silently picking one leaves the other a stale, unnoticed copy of hosts and tokens. Set to the
# SAME value they are not a conflict, and the old name is simply dropped. An empty dashboard.workers
# array is a schema default, never an operator choice (#679) — the dashboard config editor merges
# config.reference.json UNDER the operator's config — so it can never trip the refusal. For the
# same reason an xmrig_proxy.* value equal to its v1.x reference default (identical in every 1.x
# that shipped the block) never conflicts either (#2690): a v1.x editor save carries the whole
# block at those defaults beside the operator's xvb.*, and 1.x let xvb.* win anyway.
# Write-back rules follow persist_node_credentials: never on a dry run (#556) — which also covers
# every control-channel preview, since preview dry-runs a staged copy — atomic temp+mv under
# umask 077, and best-effort. The pre-migration file is kept as ${CONFIG_FILE}.bak-1x. The
# pre-migration owner is restored after the mv so a root control-runner apply (#33) cannot strand
# config.json root-owned — the #480 bug class control_reown_operator_files exists for, handled here
# because this write happens mid-apply, before that reown runs.
readonly XVB_ALIAS_KEYS_JQ='["enabled", "url", "donor_id"]'
readonly XVB_ALIAS_V1_DEFAULTS_JQ='{"enabled": true, "url": "na.xmrvsbeast.com:4247", "donor_id": "auto"}'
migrate_legacy_workers() {
    local conflict owner populated tmp="${CONFIG_FILE}.tmp"
    [ -f "$CONFIG_FILE" ] || return 0
    # The refusal is checked on EVERY run, dry or not: a config that sets an old and a new name to
    # different values must fail the apply it was handed to, not just the one that would rewrite it.
    conflict=$(jq -r --argjson ks "$XVB_ALIAS_KEYS_JQ" --argjson v1 "$XVB_ALIAS_V1_DEFAULTS_JQ" '
        [ (select(((.dashboard // {}) | .workers // []) != [] and ((.workers // {}) | .list // []) != []
                  and (.dashboard.workers != .workers.list))
           | "workers.list[] and dashboard.workers[]"),
          ($ks[] as $k | select(((.xmrig_proxy // {}) | has($k)) and ((.xvb // {}) | has($k))
                                and (.xmrig_proxy[$k] != .xvb[$k]) and (.xmrig_proxy[$k] != $v1[$k]))
           | "xvb.\($k) and xmrig_proxy.\($k)") ] | join("; ")' "$CONFIG_FILE" 2>/dev/null)
    if [ -n "$conflict" ]; then
        error "config.json sets both a removed 1.x key and its replacement to different values ($conflict). The 1.x names were removed in 2.0.0; keep the replacement, delete the old key, and re-run."
    fi
    [ "$PITHEAD_DRY_RUN" -eq 1 ] && return 0
    # Nothing to move is the common case — do not touch the file, and do not leave a backup.
    jq -e 'has("xmrig_proxy") or ((.dashboard // {}) | has("workers"))' "$CONFIG_FILE" >/dev/null 2>&1 || return 0
    # Is there 1.x DATA here, or only names to drop? An empty dashboard.workers[] and an
    # xmrig_proxy block xvb already mirrors lose nothing if the move fails. Populated ones are
    # lost SILENTLY once the fallback reads are gone: the validator sees an empty workers.list[]
    # and passes, render reads .xvb.* and falls back to defaults, and the apply REPORTS SUCCESS
    # while dropping the operator's XvB endpoint and per-rig hosts and tokens. So the two
    # best-effort branches below fail CLOSED whenever losing the move would lose settings, and
    # stay best-effort when it would not — a blanket error would break `backup` and
    # `release-verify`, which call parse_and_validate_config on paths that write nothing. The
    # same answer picks the success line: only a populated config had anything to migrate.
    populated=1
    jq -e --argjson ks "$XVB_ALIAS_KEYS_JQ" '. as $r
        | (((.dashboard // {}) | .workers // []) != [])
          or ([ $ks[] as $k | select((($r.xmrig_proxy // {}) | has($k))
                                     and ((($r.xvb // {}) | has($k)) | not)) ] | length > 0)' \
        "$CONFIG_FILE" >/dev/null 2>&1 || populated=0
    if ! cp -p "$CONFIG_FILE" "${CONFIG_FILE}.bak-1x" 2>/dev/null; then
        if [ "$populated" -eq 1 ]; then
            error "Could not back up $CONFIG_FILE before migrating its 1.x config keys, and it carries 1.x settings 2.0.0 no longer reads. Refusing: applying now would report success while dropping your XvB settings and per-rig hosts and tokens. Free space or fix the permissions on the config directory, then re-run."
        fi
        warn "Could not back up $CONFIG_FILE before migrating the 1.x config keys — leaving them in place; they are no longer read."
        return 0
    fi
    owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
    if (
        umask 077
        jq --argjson ks "$XVB_ALIAS_KEYS_JQ" '
            (if ((.dashboard // {}) | .workers // []) != []
             then .workers = ((.workers // {}) + {list: .dashboard.workers}) else . end)
            | (if (.dashboard | type) == "object" then .dashboard |= del(.workers) else . end)
            | reduce $ks[] as $k (.;
                if ((.xmrig_proxy // {}) | has($k)) and (((.xvb // {}) | has($k)) | not)
                then (.xvb //= {}) | .xvb[$k] = .xmrig_proxy[$k] else . end)
            | del(.xmrig_proxy)' "$CONFIG_FILE" >"$tmp" 2>/dev/null
    ); then
        mv "$tmp" "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
        if [ -n "$owner" ]; then chown "$owner" "$CONFIG_FILE" 2>/dev/null || true; fi
        if [ "$populated" -eq 1 ]; then
            log "Migrated the 1.x config keys (dashboard.workers[] to workers.list[], xmrig_proxy.* to xvb.*) — the old copy is at ${CONFIG_FILE}.bak-1x."
        else
            log "Deleted the empty 1.x config keys — they carried nothing to move. The old copy is at ${CONFIG_FILE}.bak-1x."
        fi
    else
        rm -f "$tmp"
        if [ "$populated" -eq 1 ]; then
            error "Could not migrate the 1.x config keys in $CONFIG_FILE, and it carries 1.x settings 2.0.0 no longer reads. Refusing: applying now would report success while dropping your XvB settings and per-rig hosts and tokens. The pre-migration copy is at ${CONFIG_FILE}.bak-1x."
        fi
        warn "Could not migrate the 1.x config keys in $CONFIG_FILE — they are no longer read (backup left at ${CONFIG_FILE}.bak-1x)."
    fi
}

# telegram.control (#338) was removed in #2076: the bot is read-only, so /restart and /apply are
# gone and a config commit no longer asks for a Telegram approval. The key renders no env var, and
# the control gate's closed-schema guard refuses any STAGED config carrying a path that is not in
# config.reference.json — so a leftover block would strand the dashboard config editor on every
# commit. Drop it here, on the apply an upgrade already runs, before the dashboard serves the
# config back to the browser. Nothing is lost: the block held only a toggle, an allow-list and a
# timeout for a feature that no longer exists, so unlike migrate_legacy_workers this needs no
# backup and never fails the apply.
# The `if … type == "object"` wrapper below looks redundant against the `has("control")`
# guard, and is not: #561's config-read extractor is fixed-shape and FAILS LOUD on a shape it
# does not recognise, so the bare `.telegram |= del(.control)` form reds that gate.
migrate_removed_telegram_control() {
    local owner tmp="${CONFIG_FILE}.tmp"
    [ -f "$CONFIG_FILE" ] || return 0
    jq -e '(.telegram // {}) | has("control")' "$CONFIG_FILE" >/dev/null 2>&1 || return 0
    [ "$PITHEAD_DRY_RUN" -eq 1 ] && return 0
    if [ "$(jq -r '(.telegram.control.enabled // false) | tostring' "$CONFIG_FILE" 2>/dev/null)" == "true" ]; then
        warn "telegram.control was removed: the Telegram bot is read-only now. /restart and /apply are gone, and configuration changes no longer ask for an approval in Telegram — confirm them in the dashboard instead. Dropping the key from $CONFIG_FILE."
    fi
    owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
    if (
        umask 077
        jq 'if (.telegram | type) == "object" then .telegram |= del(.control) else . end' \
            "$CONFIG_FILE" >"$tmp" 2>/dev/null
    ); then
        mv "$tmp" "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
        if [ -n "$owner" ]; then chown "$owner" "$CONFIG_FILE" 2>/dev/null || true; fi
    else
        rm -f "$tmp"
        warn "Could not drop the removed telegram.control key from $CONFIG_FILE — it is no longer read, but the dashboard config editor will refuse commits until it is deleted by hand."
    fi
}

TELEGRAM_LEVEL_MIGRATION_JQ='
  def optional: ["node_down","node_recovered","container_unhealthy","db_unhealthy","disk_space","hashrate_loss",
    "worker_offline","worker_recovered","sync_finished","db_reset","xvb_no_share","xvb_registration","hashrate_low",
    "high_reject_rate","hugepages","low_ram","payout_found","payout_confirmed","raffle_win",
    "worker_joined","worker_left","stack_online","daily_summary","block_found","new_release"];
  def levels: [
    {name:"off", set:[]},
    {name:"critical", set:optional[0:6]},
    {name:"important", set:optional[0:19]},
    {name:"all", set:optional}];
  (.telegram // {}) as $t
  | (($t.events | if type == "object" then . else {} end)) as $ev
  | ((($t.bot_token // "") | tostring | gsub("^\\s+|\\s+$"; "")) != "" and (($t.chat_id // "") | tostring | gsub("^\\s+|\\s+$"; "")) != "") as $creds
  | ($creds and (($t.enabled // false) | tostring) == "true") as $sending
  | (if $sending then [optional[] | select($ev[.] != false)] else [] end) as $old
  | (reduce levels[] as $l ({best: null};
      ([($l.set - $old)[], ($old - $l.set)[]] | length) as $d
      | if .best == null or $d <= .best.d then .best = {d: $d, level: $l} else . end)
    | .best.level) as $pick
  | (if ($t.level // "") != "" then ($t.level | tostring) else $pick.name end) as $level
  | (levels | map(select(.name == $level)) | first // levels[3]).set as $new
  | (if $creds then ($new - $old) else [] end) as $started
  | (if $creds then ($old - $new) else [] end) as $stopped
  | (if $creds then [ ["wallet_changed", ($sending and $ev.wallet_changed != false)],
      ["clearnet_exposed", ($sending and $ev.clearnet_exposed != false)],
      ["payout_wallet_down", $sending] | select(.[1] | not) | .[0] ] else [] end) as $always
  | {level: $level, started: $started, stopped: $stopped, always: $always,
     tamper_off: ($ev.wallet_changed == false or $ev.clearnet_exposed == false),
     commands_off: ($creds and ($sending | not) and ($t.commands.enabled == true))}'

migrate_telegram_alert_level() {
    local owner tmp="${CONFIG_FILE}.tmp" plan level msg
    [ -f "$CONFIG_FILE" ] || return 0
    jq -e '(.telegram // {}) | (type == "object") and (has("enabled") or has("events"))' "$CONFIG_FILE" >/dev/null 2>&1 || return 0
    [ "$PITHEAD_DRY_RUN" -eq 1 ] && return 0
    plan=$(jq -c "$TELEGRAM_LEVEL_MIGRATION_JQ" "$CONFIG_FILE" 2>/dev/null) || plan=""
    if [ -z "$plan" ]; then
        warn "Could not map the removed telegram.enabled and telegram.events keys in $CONFIG_FILE to telegram.level — leaving them in place; they are no longer read and the dashboard config editor will refuse commits until they are deleted."
        return 0
    fi
    level=$(jq -r '.level' <<<"$plan")
    owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
    if (
        umask 077
        jq --arg level "$level" --argjson commands_off "$(jq '.commands_off' <<<"$plan")" '.telegram |= (del(.enabled, .events) | .level = $level | if $commands_off then .commands.enabled = false else . end)' "$CONFIG_FILE" >"$tmp" 2>/dev/null
    ); then
        mv "$tmp" "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
        if [ -n "$owner" ]; then chown "$owner" "$CONFIG_FILE" 2>/dev/null || true; fi
    else
        rm -f "$tmp"
        warn "Could not write telegram.level to $CONFIG_FILE — the removed telegram.enabled and telegram.events keys are no longer read, and the dashboard config editor will refuse commits until they are deleted."
        return 0
    fi
    if jq -e '(.started | length) + (.stopped | length) + (.always | length) > 0 or .tamper_off or .commands_off' <<<"$plan" >/dev/null; then
        msg="Telegram alert level set to \"$level\" (telegram.enabled and telegram.events were removed)."
        jq -e '.started | length > 0' <<<"$plan" >/dev/null && msg="$msg Alerts that start: $(jq -r '.started | join(", ")' <<<"$plan")."
        jq -e '.stopped | length > 0' <<<"$plan" >/dev/null && msg="$msg Alerts that stop: $(jq -r '.stopped | join(", ")' <<<"$plan")."
        jq -e '.always | length > 0' <<<"$plan" >/dev/null && msg="$msg Always-on alarms that start: $(jq -r '.always | join(", ")' <<<"$plan")."
        jq -e '.tamper_off' <<<"$plan" >/dev/null && msg="$msg The wallet-change and clearnet-exposure tamper alarms are now always on."
        jq -e '.commands_off' <<<"$plan" >/dev/null && msg="$msg telegram.commands.enabled was set to false because Telegram was disabled; set it to true to use the command bot."
        warn "$msg"
    fi
}

readonly REMOVED_CONFIG_KEYS=(
    'notifications.tor|true|webhook and ntfy alerts always ride Tor, except to a private IP literal, which is posted directly|give a LAN webhook or ntfy target as an IP address instead of a hostname'
)
migrate_removed_config_keys() {
    local entry key tor_only why instead path owner tmp note say
    [ -f "$CONFIG_FILE" ] || return 0
    for entry in "${REMOVED_CONFIG_KEYS[@]}"; do
        IFS='|' read -r key tor_only why instead <<<"$entry"
        path=$(jq -cn --arg k "$key" '$k | split(".")')
        jq -e --argjson p "$path" 'any(paths; . == $p)' "$CONFIG_FILE" >/dev/null 2>&1 || continue
        note="$key was removed ($why); dropped it from $CONFIG_FILE." say=log
        if ! jq -e --argjson p "$path" --argjson v "$tor_only" 'getpath($p) == $v' "$CONFIG_FILE" >/dev/null 2>&1; then
            [ "${PITHEAD_STRICT_REMOVED_KEYS:-0}" -eq 1 ] &&
                error "$key was removed: $why. $CONFIG_FILE sets it to something other than $tor_only; delete the key, and $instead."
            note="$key was removed: $why. $CONFIG_FILE set it to something other than $tor_only; dropped it, so $instead." say=warn
        fi
        [ "$PITHEAD_DRY_RUN" -eq 1 ] && continue
        owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
        tmp=$(umask 077 && mktemp "${CONFIG_FILE}.XXXXXX") || tmp=""
        if [ -n "$tmp" ] &&
            jq --argjson p "$path" 'delpaths([$p])' "$CONFIG_FILE" >"$tmp" 2>/dev/null &&
            { [ -z "$owner" ] || chown "$owner" "$tmp" 2>/dev/null || true; } &&
            mv "$tmp" "$CONFIG_FILE"; then
            "$say" "$note"
        else
            [ -z "$tmp" ] || rm -f "$tmp"
            warn "Could not drop the removed $key key from $CONFIG_FILE — delete it by hand; the dashboard config editor refuses commits until then."
        fi
    done
}

readonly XVB_NA_URL_JQ='(.xvb | objects | .url | strings) | test("^na\\.xmrvsbeast\\.com(:[0-9]+)?$"; "i")'
migrate_xvb_na_endpoint() {
    local owner tmp="${CONFIG_FILE}.tmp"
    [ -f "$CONFIG_FILE" ] || return 0
    jq -e "$XVB_NA_URL_JQ" "$CONFIG_FILE" >/dev/null 2>&1 || return 0
    if [ "$PITHEAD_DRY_RUN" -eq 1 ]; then
        log "xvb.url would move from na.xmrvsbeast.com to eu.xmrvsbeast.com on apply."
        return 0
    fi
    if ! cp -p "$CONFIG_FILE" "${CONFIG_FILE}.bak-xvb-na" 2>/dev/null; then
        warn "Could not back up $CONFIG_FILE before moving xvb.url off na.xmrvsbeast.com — leaving it; change it to eu.xmrvsbeast.com by hand."
        return 0
    fi
    owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
    if (
        umask 077
        jq 'if (.xvb | type) == "object" then .xvb.url |= sub("^na\\.xmrvsbeast\\.com"; "eu.xmrvsbeast.com"; "i") else . end' "$CONFIG_FILE" >"$tmp" 2>/dev/null
    ); then
        mv "$tmp" "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
        if [ -n "$owner" ]; then chown "$owner" "$CONFIG_FILE" 2>/dev/null || true; fi
        log "XvB retired its NA servers: xvb.url moved to eu.xmrvsbeast.com (same port) — the old copy is at ${CONFIG_FILE}.bak-xvb-na."
    else
        rm -f "$tmp"
        warn "Could not move xvb.url off na.xmrvsbeast.com in $CONFIG_FILE — change it to eu.xmrvsbeast.com by hand."
    fi
}

# Validate the dashboard.energy block for the energy/profit calculator (#260). Like the worker
# descriptors, this renders nothing to .env — the dashboard reads it off the read-only config.json
# bind mount — so validation exists only to fail an apply loudly on a typo. Prices are operator-set
# non-negative numbers and the currency a short label; price_feed (#520) opts into fetching both
# prices live from CoinGecko over Tor instead (the static numbers stay as the fallback).
validate_energy_config() {
    local en_err
    en_err=$(jq -r '
        (.dashboard.energy // {}) as $e
        | if ($e | type) != "object" then "dashboard.energy must be an object {cost_per_kwh, currency?, xmr_price?, tari_price?, price_feed?}."
          elif (($e | keys) - ["cost_per_kwh", "currency", "xmr_price", "tari_price", "price_feed"]) != []
            then "dashboard.energy has an unknown key (\(($e | keys) - ["cost_per_kwh", "currency", "xmr_price", "tari_price", "price_feed"] | join(", "))). Only cost_per_kwh, currency, xmr_price, tari_price and price_feed are allowed."
          elif ($e | has("cost_per_kwh")) and (($e.cost_per_kwh | type) != "number" or $e.cost_per_kwh < 0)
            then "dashboard.energy.cost_per_kwh must be a non-negative number (your electricity price per kWh; 0 or unset hides the profit math)."
          elif ($e | has("xmr_price")) and (($e.xmr_price | type) != "number" or $e.xmr_price < 0)
            then "dashboard.energy.xmr_price must be a non-negative number (the fiat price of 1 XMR in your currency; 0 or unset hides net profit)."
          elif ($e | has("tari_price")) and (($e.tari_price | type) != "number" or $e.tari_price < 0)
            then "dashboard.energy.tari_price must be a non-negative number (the fiat price of 1 XTM in your currency; 0 or unset excludes Tari from net profit)."
          elif ($e | has("currency")) and (($e.currency | type) != "string" or ($e.currency | test("^[!-~]{1,128}$") | not))
            then "dashboard.energy.currency must be a short currency label (e.g. USD, EUR)."
          elif ($e | has("price_feed")) and (($e.price_feed | type) != "boolean")
            then "dashboard.energy.price_feed must be true or false (fetch live XMR/XTM prices from CoinGecko over Tor; default false, no clearnet egress)."
          else empty end' "$CONFIG_FILE" 2>/dev/null)
    [ -z "$en_err" ] || error "$en_err"
}

validate_webhook_config() {
    local hook_error
    if ! hook_error=$(jq -r '
        .notifications.webhooks as $hooks
        | if $hooks == null then empty
          elif ($hooks | type) != "array" then "notifications.webhooks must be an array of URL strings."
          else $hooks | to_entries | map(select((.value | type) != "string")) | first
            | select(. != null) | "notifications.webhooks[\(.key)] must be a URL string; null and other non-string members are not allowed."
          end' "$CONFIG_FILE" 2>/dev/null); then
        error "Could not validate notifications.webhooks."
    fi
    [ -z "$hook_error" ] || error "$hook_error"
}
