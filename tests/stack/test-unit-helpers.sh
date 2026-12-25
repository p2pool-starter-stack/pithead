# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Unit-helper domain (#1105 Phase 1, appliance lane): the cluster of small helper tests that sat
# at the head of run.sh. Five of them drive a pithead function through run_sourced and assert its
# return code or its stdout — docker_boot_enabled (a systemctl stub on PATH decides which unit
# reports enabled, and docker.service or docker.socket each count on their own), config_bool (a
# config value written explicitly false must stay false rather than be coerced by jq's // default,
# the #294 regression that silently re-enabled the firewall opt-out), migrate_legacy_workers (a
# v1.x xmrig_proxy block at its reference defaults never conflicts with xvb.*, #2690), env_get_file and
# env_changed_keys (a value containing an "=" survives intact, and only the keys that differ are
# reported), and export_build_provenance (the VERSION file is read and whitespace-trimmed, and an
# absent VERSION yields an empty version rather than an error). The sixth block is a drift guard
# rather than a unit test: it pins the XvB tier thresholds in the dashboard's config.py against the
# human forms written in docs/architecture.md, so the user-facing table cannot fall out of sync
# with TIER_DEFAULTS unnoticed.
# Sourced by tests/stack/run.sh.
#
# NAMED FOR WHAT IT HOLDS. The cut map filed this range under "config-helpers"; of the five blocks
# only config_bool is a config helper, the XvB block is not a helper test at all, and
# tests/stack/test-config.sh already exists — a near-identical neighbour name would send a reader
# to the wrong file.
#
# THIS CUT REORDERS, and saying so is the point. The range is NOT contiguous: domain source
# stanzas are interleaved between these blocks, and every one of them is EXCLUDED from the cut
# rather than nested. (Nesting a stanza would leave the outer domain_ran guard reading the value
# the nested stanza set, so the extracted content would carry zero zero-assertion coverage — not
# narrowed coverage, zero.) Excluding them leaves three pieces, so one vacated position takes the
# source stanza and the others close up. The anchor is the last piece's position, chosen because it
# leaves the most sections standing: the XvB, env-helper and provenance blocks execute exactly
# where they always did, and only the docker_boot_enabled and config_bool blocks move later. They
# do not cross the same set. docker_boot_enabled now runs after test-control-upgrade.sh,
# test-release-signing.sh, test-dashboard.sh, test-dashboard-onion.sh and test-release.sh;
# config_bool after the last three of those. Every other domain file keeps its position.
#
# WHY THAT REORDER IS SAFE, argued in both directions.
#   Outward: the names these blocks assign — $BOOT, $tier_cfg, $tier_doc, $changed, $PROV, $NOVER,
#   $ver and the drift loop's own $tier, $t_name, $t_rest, $t_val and $t_human — are read nowhere
#   else, in run.sh or anywhere else under tests/stack. Swept per name over every tests/stack/*.sh
#   with comments stripped first, because a comment naming a variable is not a read and this lane
#   has been bitten by that three times; the surviving hits were then read individually rather than
#   counted. The
#   one shared name is $CB: this file's config_bool block and tests/stack/test-monero-tari.sh both
#   work in $SANDBOX/cb. That file assigns $CB, mkdir -p's it and writes its own config.json, so it
#   inherits nothing from here — and its stanza is sourced after this file's stanza both before and
#   after the cut.
#   Inward: these blocks read only $SANDBOX, $ROOT and $STACK, each assigned at COLUMN 1 at top
#   level in lib.sh, outside every function body — so none of them is the ordering dependency the
#   $WALLET case turned out to be. (Re-derive by grepping lib.sh for the assignment and reading the
#   indent, not by line number: a citation into another file is the perishable part of any claim
#   here.) The domain files the two moved blocks now run after reassign none of those three and
#   create no systemctl stub that could shadow this file's own; every PATH replacement and every cd
#   in them is confined to a subshell or to a function whose whole body is a subshell. Every path
#   this file writes or reads is anchored on $SANDBOX, $ROOT or $STACK, or is reached by an
#   explicit cd inside a command substitution, so a leaked working directory could not reach them
#   either.
#   The provider functions called are run_sourced, assert_rc, assert_eq, ok and bad.

: "${ROOT:?}" "${SANDBOX:?}" "${STACK:?}"

echo "== unit: docker_boot_enabled (#137) =="
# A systemctl stub on PATH; FAKE_BOOT picks which unit reports "enabled". Docker counts as
# boot-enabled if EITHER docker.service or docker.socket is enabled.
BOOT="$SANDBOX/boot"
mkdir -p "$BOOT/bin"
cat >"$BOOT/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "is-enabled docker.service") [ "${FAKE_BOOT:-}" = "service" ] && exit 0 || exit 1 ;;
  "is-enabled docker.socket")  [ "${FAKE_BOOT:-}" = "socket"  ] && exit 0 || exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$BOOT/bin/systemctl"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=service run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "docker.service enabled -> 0" "$?" "0"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=socket run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "docker.socket enabled -> 0" "$?" "0"
PATH="$BOOT/bin:$PATH" FAKE_BOOT=none run_sourced "$SANDBOX" docker_boot_enabled
assert_rc "neither enabled -> 1" "$?" "1"

echo "== unit: config_bool honours an explicit false (jq // false-coercion guard, #294) =="
# Regression for #294: `.x // true` returns true even when x is explicitly false (jq treats false as
# empty), which silently broke the #270 firewall opt-out (config false → .env stayed true) and
# xvb.tor=false. config_bool null-checks instead. CONFIG_FILE is the relative "config.json", so a
# fixture in the cwd is what the sourced helper reads.
CB="$SANDBOX/cb"
mkdir -p "$CB"
printf '{"network":{"tor_egress_firewall":false},"xvb":{"tor":false}}' >"$CB/config.json"
assert_eq "explicit false honoured (firewall)" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "false"
assert_eq "explicit false honoured (xvb.tor)" "$(run_sourced "$CB" config_bool '.xvb.tor' true)" "false"
printf '{"network":{"tor_egress_firewall":true}}' >"$CB/config.json"
assert_eq "explicit true honoured" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "true"
printf '{}' >"$CB/config.json"
assert_eq "absent -> default true" "$(run_sourced "$CB" config_bool '.network.tor_egress_firewall' true)" "true"
assert_eq "absent -> default false" "$(run_sourced "$CB" config_bool '.xvb.tor' false)" "false"

echo "== unit: migrate_legacy_workers drops v1.x xmrig_proxy defaults beside a customised xvb (#2690) =="
MX="$SANDBOX/mx"
mkdir -p "$MX"
printf '{"xvb":{"enabled":false,"url":"eu.xmrvsbeast.com:4247","donor_id":"mine"},"xmrig_proxy":{"enabled":true,"url":"na.xmrvsbeast.com:4247","donor_id":"auto"}}' >"$MX/config.json"
run_sourced "$MX" migrate_legacy_workers >/dev/null 2>&1
assert_rc "an editor-saved v1.x xmrig_proxy at its defaults is no conflict" "$?" "0"
assert_eq "the default block is dropped, the customised xvb kept" "$(jq -c '[has("xmrig_proxy"), .xvb]' "$MX/config.json")" '[false,{"enabled":false,"url":"eu.xmrvsbeast.com:4247","donor_id":"mine"}]'
printf '{"xvb":{"url":"eu.xmrvsbeast.com:4247"},"xmrig_proxy":{"url":"us.xmrvsbeast.com:4247"}}' >"$MX/config.json"
mx_out="$(run_sourced "$MX" migrate_legacy_workers 2>&1)"
assert_rc "a non-default xmrig_proxy.url that differs from xvb.url is refused" "$?" "1"
assert_contains "the refusal names the xvb pair" "$mx_out" "(xvb.url and xmrig_proxy.url)"

echo "== unit: migrate_xvb_na_endpoint moves a saved NA host to EU and keeps the port (#4308) =="
XN="$SANDBOX/xn"
mkdir -p "$XN"
printf '{"xvb":{"enabled":false,"url":"na.xmrvsbeast.com:5555","donor_id":"mine"},"p2pool":{"pool":"nano"}}' >"$XN/config.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_rc "an NA xvb.url migrates" "$?" "0"
assert_eq "the host moves to EU, the port and every other key are kept" "$(jq -c . "$XN/config.json")" '{"xvb":{"enabled":false,"url":"eu.xmrvsbeast.com:5555","donor_id":"mine"},"p2pool":{"pool":"nano"}}'
assert_eq "the pre-migration file is kept" "$(jq -r '.xvb.url' "$XN/config.json.bak-xvb-na")" "na.xmrvsbeast.com:5555"
cp "$XN/config.json" "$XN/before.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a second run changes nothing" "$(cmp -s "$XN/before.json" "$XN/config.json" && echo same)" "same"
printf '{"xvb":{"url":"na.xmrvsbeast.com:5555"}}' >"$XN/config.json"
xn_out="$(run_sourced "$XN" eval 'PITHEAD_DRY_RUN=1; migrate_xvb_na_endpoint' 2>&1)"
assert_contains "a dry run says the url would move" "$xn_out" "would move"
assert_eq "a dry run leaves the file alone" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com:5555"
printf '{"xvb":{"url":"us.xmrvsbeast.com:4247"}}' >"$XN/config.json"
rm -f "$XN/config.json.bak-xvb-na"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a custom non-NA url is untouched" "$(jq -r '.xvb.url' "$XN/config.json")" "us.xmrvsbeast.com:4247"
assert_eq "an untouched config leaves no backup" "$(test -e "$XN/config.json.bak-xvb-na" && echo yes || echo no)" "no"
printf '{"xvb":{"url":"na.xmrvsbeast.com.example.net:4247"}}' >"$XN/config.json"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "a host that only starts with the NA name is untouched" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com.example.net:4247"
printf '{"xmrig_proxy":{"enabled":true,"url":"na.xmrvsbeast.com:4247","donor_id":"auto"}}' >"$XN/config.json"
run_sourced "$XN" migrate_legacy_workers >/dev/null 2>&1
assert_eq "the 1.x alias is still moved to xvb.* with the NA value" "$(jq -r '.xvb.url' "$XN/config.json")" "na.xmrvsbeast.com:4247"
run_sourced "$XN" migrate_xvb_na_endpoint >/dev/null 2>&1
assert_eq "and the moved value then lands on EU" "$(jq -r '.xvb.url' "$XN/config.json")" "eu.xmrvsbeast.com:4247"

echo "== unit: migrate_removed_config_keys drops a Tor-only key and refuses a clearnet one (#4708) =="
RK="$SANDBOX/rk"
mkdir -p "$RK"
printf '{"notifications":{"webhooks":["https://h.example/x"],"tor":true},"p2pool":{"pool":"nano"}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_DRY_RUN=1; migrate_removed_config_keys' 2>&1)"
assert_rc "a dry run accepts the Tor-only value" "$?" "0"
assert_eq "a dry run leaves the key" "$(jq -r '.notifications | has("tor")' "$RK/config.json")" "true"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_rc "notifications.tor=true migrates" "$?" "0"
assert_eq "the key is dropped, everything else kept" "$(jq -c . "$RK/config.json")" '{"notifications":{"webhooks":["https://h.example/x"]},"p2pool":{"pool":"nano"}}'
assert_eq "one log line names the key" "$(printf '%s\n' "$rk_out" | grep -c 'notifications.tor was removed')" "1"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_not_contains "a second run is silent" "$rk_out" "notifications.tor"
printf '{"notifications":{"tor":false}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; migrate_removed_config_keys' 2>&1)"
assert_rc "apply refuses notifications.tor=false" "$?" "1"
assert_contains "the refusal names the key" "$rk_out" "notifications.tor was removed"
assert_contains "the refusal says why" "$rk_out" "always ride Tor"
assert_contains "the refusal says what to do" "$rk_out" "IP address instead of a hostname"
assert_contains "the refusal says to delete the key" "$rk_out" "delete the key, and give a LAN"
assert_eq "a refusal leaves the file alone" "$(jq -r '.notifications.tor' "$RK/config.json")" "false"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; PITHEAD_DRY_RUN=1; migrate_removed_config_keys' 2>&1)"
assert_rc "an apply dry run refuses it too" "$?" "1"
printf '{"notifications":{"tor":null}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'PITHEAD_STRICT_REMOVED_KEYS=1; migrate_removed_config_keys' 2>&1)"
assert_rc "apply refuses a non-boolean notifications.tor" "$?" "1"
assert_contains "the non-boolean refusal names the key" "$rk_out" "something other than true"
printf '{"notifications":{"tor":false},"p2pool":{"pool":"nano"}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" migrate_removed_config_keys 2>&1)"
assert_rc "outside apply, notifications.tor=false is dropped instead of refused" "$?" "0"
assert_eq "outside apply the key is dropped, everything else kept" "$(jq -c . "$RK/config.json")" '{"notifications":{},"p2pool":{"pool":"nano"}}'
assert_eq "outside apply one warning names the key and what to do" "$(printf '%s\n' "$rk_out" | grep -c 'WARNING.*notifications.tor was removed.*IP address instead of a hostname')" "1"
printf '{"notifications":{"tor":true}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'mv() { return 1; }; migrate_removed_config_keys' 2>&1)"
assert_rc "a config that cannot be rewritten does not fail the run" "$?" "0"
assert_contains "a failed rewrite warns to delete the key by hand" "$rk_out" "Could not drop the removed notifications.tor key"
assert_eq "a failed rewrite leaves the file and no temp copy" "$(jq -c . "$RK/config.json") $(find "$RK" -name 'config.json.*' | wc -l)" '{"notifications":{"tor":true}} 0'
printf '{"notifications":{"tor":false}}' >"$RK/config.json"
rk_out="$(run_sourced "$RK" eval 'mv() { return 1; }; migrate_removed_config_keys' 2>&1)"
assert_rc "outside apply a clearnet value that cannot be rewritten does not fail the run" "$?" "0"
assert_eq "it warns to delete it by hand and leaves the file" "$(printf '%s\n' "$rk_out" | grep -c 'Could not drop the removed notifications.tor key') $(jq -c . "$RK/config.json")" '1 {"notifications":{"tor":false}}'
printf '{"notifications":{"webhooks":[]}}' >"$RK/config.json"
run_sourced "$RK" migrate_removed_config_keys >/dev/null 2>&1
assert_rc "a config without the key is untouched" "$?" "0"

echo "== unit: boot render drops notifications.tor=false where apply refuses it (#4708) =="
RKS="$SANDBOX/rk-render"
mkdir -p "$RKS/bin"
cp "$STACK" "$RKS/pithead" && chmod +x "$RKS/pithead"
cp -R "$(dirname "$STACK")/build" "$RKS/build"
make_stubs "$RKS/bin"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false} }\n' "$VALID_PRIMARY" >"$RKS/config.json"
(cd "$RKS" && printf '\nn\n' | DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead setup --skip-deps --skip-optimize >/dev/null 2>&1)
jq '.notifications = {"webhooks":["http://192.168.1.5/hook"],"tor":false}' "$RKS/config.json" >"$RKS/c.json" && mv "$RKS/c.json" "$RKS/config.json"
rks_out=$(cd "$RKS" && DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead apply --dry-run --porcelain 2>&1)
assert_rc "apply --dry-run refuses notifications.tor=false" "$?" "1"
assert_contains "the apply refusal names the key" "$rks_out" "notifications.tor was removed"
rks_out=$(cd "$RKS" && DOCKER_LOG=/dev/null PATH="$RKS/bin:$PATH" ./pithead render 2>&1)
assert_rc "render (every appliance boot) accepts notifications.tor=false" "$?" "0"
assert_contains "render warns that it dropped the key" "$rks_out" "notifications.tor was removed"
assert_eq "render drops the key and keeps the webhook" "$(jq -c .notifications "$RKS/config.json")" '{"webhooks":["http://192.168.1.5/hook"]}'
unset RK RKS rk_out rks_out

# The XvB tier thresholds are hard-coded in config.py (TIER_DEFAULTS) and stated explicitly in
# docs/architecture.md. Drift guard: each config value must match the doc's human form, so the
# user-facing table can't silently fall out of sync if TIER_DEFAULTS ever changes.
tier_cfg="$ROOT/dashboard/mining_dashboard/config/config.py"
tier_doc="$ROOT/docs/architecture.md"
for tier in "donor:1_000:1 kH/s" "vip:10_000:10 kH/s" "whale:100_000:100 kH/s" "mega:1_000_000:1 MH/s"; do
    t_name="${tier%%:*}"
    t_rest="${tier#*:}"
    t_val="${t_rest%%:*}"
    t_human="${t_rest#*:}"
    if grep -qE ": ${t_val}[ ,]" "$tier_cfg" && grep -qF "$t_human" "$tier_doc"; then
        ok "XvB $t_name tier: config.py $t_val matches docs '$t_human'"
    else
        bad "XvB $t_name tier docs match TIER_DEFAULTS" "config $t_val / doc '$t_human' out of sync"
    fi
done

echo "== unit: env helpers =="
printf 'A=1\nB=two\nPROXY_AUTH_TOKEN=keep=me\n' >"$SANDBOX/old.env"
printf 'A=1\nB=three\nC=4\nPROXY_AUTH_TOKEN=keep=me\n' >"$SANDBOX/new.env"
assert_eq "env_get_file reads value" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/old.env" B)" "two"
assert_eq "env_get_file value with =" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/old.env" PROXY_AUTH_TOKEN)" "keep=me"
literal=$' single\'quote "double" \\path\\ $HOME\t# text\nnext '
rendered="$(run_sourced "$SANDBOX" dotenv_render_value "$literal")"
printf 'LITERAL=%s\nORDINARY=plain-value\n' "$rendered" >"$SANDBOX/literal.env"
assert_eq "dotenv literal round-trip" "$(run_sourced "$SANDBOX" env_get_file "$SANDBOX/literal.env" LITERAL)" "$literal"
assert_eq "dotenv ordinary value stays unquoted" \
    "$(run_sourced "$SANDBOX" dotenv_render_value '--mini --flag')" "--mini --flag"
changed="$(run_sourced "$SANDBOX" env_changed_keys "$SANDBOX/old.env" "$SANDBOX/new.env" | sort | tr '\n' ' ')"
assert_eq "env_changed_keys finds B and C" "$changed" "B C "

echo "== unit: export_build_provenance (Issue #58) =="
# Exports the stack version (from the top-level VERSION file, whitespace-trimmed) plus git
# branch/commit for the dashboard build args — deliberately NOT written into .env, since the
# volatile commit would otherwise churn `apply`. The sandbox isn't a git repo, so branch/commit
# come back empty here; the release/dev split is unit-tested in dashboard/tests/test_version.py.
PROV="$SANDBOX/prov"
mkdir -p "$PROV"
printf '  9.9.9 \n' >"$PROV/VERSION"
# shellcheck disable=SC1090  # STACK path is dynamic by design
ver="$(cd "$PROV" && source "$STACK" && set +e && export_build_provenance && printf '%s' "$PITHEAD_VERSION")"
assert_eq "export_build_provenance reads VERSION (trimmed)" "$ver" "9.9.9"
NOVER="$SANDBOX/nover"
mkdir -p "$NOVER"
# shellcheck disable=SC1090  # STACK path is dynamic by design
ver="$(cd "$NOVER" && source "$STACK" && set +e && export_build_provenance && printf '%s' "$PITHEAD_VERSION")"
assert_eq "export_build_provenance empty when no VERSION" "$ver" ""

echo "== unit: support-bundle archive is never exposed while it is written (#3757) =="

bundle_case() {
    local mode="$1" preexisting="${2:-}" work
    mk_tmpdir work
    chmod 755 "$work"
    if [ -n "$preexisting" ]; then
        printf old >"$work/$preexisting"
        chmod 644 "$work/$preexisting"
    fi
    (
        cd "$work" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        umask 022
        log() { :; }
        bundle_support_collect() {
            printf 'DIR:%s\n' "$(ls -ld "$1" | cut -c1-10)" >&2
            printf 'TMP:%s\n' "$1" >&2
            printf 'WINDOW:%s %s\n' "$2" "$3" >&2
            printf 'zip' >"$1/support-bundle-FIXED.zip"
            chmod 600 "$1/support-bundle-FIXED.zip"
            printf 'VISIBLE:%s\n' "$(find "$work" -maxdepth 1 -name 'support-bundle-*.zip' | wc -l | tr -d ' ')" >&2
            case "$mode" in
            fail) return 1 ;;
            term) kill -TERM "$verb_pid" ;;
            esac
            printf '%s\n' "$1/support-bundle-FIXED.zip"
        }
        verb_pid=$BASHPID
        stack_support_bundle --since 2026-11-15T10:00:00Z --until 2026-11-15T11:00:00Z
        echo "RC:$?"
    ) 2>&1
    echo "FILES:$(find "$work" -maxdepth 1 -name 'support-bundle-*.zip' | wc -l | tr -d ' ')"
    if [ -n "$preexisting" ]; then
        echo "FINAL:$(ls -l "$work/$preexisting" | cut -c1-10)"
    fi
    rm -rf "$work"
}

bundle_tmp_gone() { [ ! -e "$(printf '%s\n' "$1" | sed -n 's/^TMP://p')" ]; }

ok_out="$(bundle_case ok)"
assert_contains "the archive is built in a private directory" "$ok_out" "DIR:drwx------"
assert_contains "no archive is visible in the output directory while it is built" "$ok_out" "VISIBLE:0"
assert_contains "the CLI window reaches the collector" "$ok_out" "WINDOW:2026-11-15T10:00:00Z 2026-11-15T11:00:00Z"
assert_contains "the verb succeeds" "$ok_out" "RC:0"
assert_contains "the finished archive is published" "$ok_out" "FILES:1"
bundle_tmp_gone "$ok_out" && ok "the scratch directory is removed after success" || bad "the scratch directory is removed after success" "$ok_out"

pre_out="$(bundle_case ok support-bundle-FIXED.zip)"
assert_contains "a permissive archive already at the output path is replaced owner-only" "$pre_out" "FINAL:-rw-------"

fail_out="$(bundle_case fail)"
assert_contains "a failed collection fails the verb" "$fail_out" "RC:1"
assert_contains "a failed collection leaves no archive" "$fail_out" "FILES:0"
bundle_tmp_gone "$fail_out" && ok "a failed collection removes the scratch directory" || bad "a failed collection removes the scratch directory" "$fail_out"

term_out="$(bundle_case term)"
assert_contains "an interrupted run leaves no archive" "$term_out" "FILES:0"
assert_not_contains "an interrupted run never reaches the end of the verb" "$term_out" "RC:"
bundle_tmp_gone "$term_out" && ok "an interrupted run removes the scratch directory" || bad "an interrupted run removes the scratch directory" "$term_out"

echo "== build provenance: git is only called for verbs that need it (#4456) =="

PG="$SANDBOX/provenance-git"
mkdir -p "$PG/bin" "$PG/dev/dashboard" "$PG/rel"
cp "$STACK" "$PG/dev/pithead"
cp "$STACK" "$PG/rel/pithead"
printf '9.9.9\n' >"$PG/dev/VERSION"
printf '9.9.9\n' >"$PG/rel/VERSION"
: >"$PG/dev/dashboard/Dockerfile"
cat >"$PG/bin/git" <<'GITEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$PG_GIT_LOG"
case "$*" in
"rev-parse --short=7 HEAD") echo abc1234 ;;
"rev-parse HEAD") echo abc1234def5678901234567890abcdef1234567 ;;
"rev-parse --abbrev-ref HEAD") echo topic ;;
"diff --quiet HEAD") [ -z "${PG_DIRTY:-}" ] || exit 1 ;;
esac
exit 0
GITEOF
chmod +x "$PG/bin/git"

pg_calls() {
    local dir="$1"
    shift
    : >"$PG/git.log"
    (cd "$dir" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead "$@" >/dev/null 2>&1 || true)
    wc -l <"$PG/git.log" | tr -d ' '
}

assert_eq "provenance: egress-status makes no git call" "$(pg_calls "$PG/dev" egress-status)" "0"
assert_eq "provenance: lan-guard-check makes no git call" "$(pg_calls "$PG/dev" lan-guard-check)" "0"
assert_eq "provenance: version on a release bundle makes no git call" "$(pg_calls "$PG/rel" version)" "0"
assert_eq "provenance: version on a source checkout still calls git" "$(pg_calls "$PG/dev" version)" "5"
assert_eq "provenance: -V and --version on a release bundle make no git call" \
    "$(pg_calls "$PG/rel" -V)$(pg_calls "$PG/rel" --version)" "00"
assert_eq "provenance: version output is unchanged" \
    "$(cd "$PG/dev" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead dev (topic @ abc1234, VERSION 9.9.9)"
assert_contains "provenance: release version output is unchanged" \
    "$(cd "$PG/rel" && PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead v9.9.9 (release images v9.9.9)"
assert_eq "provenance: a dirty source checkout is still marked" \
    "$(cd "$PG/dev" && PG_DIRTY=1 PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" ./pithead version)" \
    "pithead dev (topic @ abc1234-dirty, VERSION 9.9.9)"
assert_eq "provenance: doctor computes it once, not twice" "$(pg_calls "$PG/dev" doctor)" "5"
pg_exports() {
    # shellcheck disable=SC1090
    (cd "$PG/dev" && export PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" && source "$STACK" && set +e && export_build_provenance "$1" && printf '%s@%s' "$PITHEAD_GIT_BRANCH" "$PITHEAD_GIT_COMMIT")
}
assert_eq "provenance: up exports the branch and the commit" "$(pg_exports up)" "topic@abc1234"
assert_eq "provenance: a timer verb exports them empty" "$(pg_exports egress-status)" "@"
pg_full() {
    # shellcheck disable=SC1090
    (cd "$PG/dev" && export PG_GIT_LOG="$PG/git.log" PATH="$PG/bin:$PATH" && source "$STACK" && set +e && export_build_provenance up && printf '%s|%s' "$PITHEAD_GIT_COMMIT_FULL" "$PITHEAD_BUILD_KIND")
}
assert_eq "provenance: up exports the full commit and the DIY build kind" "$(pg_full)" "abc1234def5678901234567890abcdef1234567|DIY source"
printf 'abc1234def5678901234567890abcdef12345678\n' >"$PG/BUILD_COMMIT"
printf 'root=x rauc.slot=B quiet\n' >"$PG/cmdline"
pg_appliance() {
    printf 'BUILD_BRANCH=topic\nBUILD_TIME=2026-01-02T03:04:05Z\nBUILD_KIND=%s\n' "$1" >"$PG/BUILD_INFO"
    # shellcheck disable=SC1090
    (cd "$PG/rel" && export PITHEAD_BUILD_INFO_FILE="$PG/BUILD_INFO" PITHEAD_BUILD_COMMIT_FILE="$PG/BUILD_COMMIT" PITHEAD_CMDLINE="$PG/cmdline" && source "$STACK" && set +e && export_build_provenance up && env | grep -E '^PITHEAD_(APPLIANCE_|BUILD_SLOT)' | sort | tr '\n' ' ')
}
assert_eq "provenance: an appliance debug image exports its baked record and booted slot" \
    "$(pg_appliance "appliance debug")" \
    "PITHEAD_APPLIANCE_BRANCH=topic PITHEAD_APPLIANCE_BUILD_TIME=2026-01-02T03:04:05Z PITHEAD_APPLIANCE_COMMIT=abc1234def5678901234567890abcdef12345678 PITHEAD_APPLIANCE_VERSION=9.9.9 PITHEAD_BUILD_SLOT=B "
assert_eq "provenance: an appliance release image exports no dev record" \
    "$(pg_appliance "appliance release")" \
    "PITHEAD_APPLIANCE_BRANCH= PITHEAD_APPLIANCE_BUILD_TIME= PITHEAD_APPLIANCE_COMMIT= PITHEAD_APPLIANCE_VERSION= PITHEAD_BUILD_SLOT= "
pg_kind() {
    # shellcheck disable=SC1091
    (export PITHEAD_BUILD_IMAGE_TEST=1 PITHEAD_TEST_SSH_PUBKEY="$1" && set -- && source "$ROOT/os/build-image.sh" && printf '%s' "$BUILD_KIND")
}
assert_eq "os build: without a test SSH key the kind is release" "$(pg_kind '')" "appliance release"
assert_eq "os build: the environment SSH key path is a debug kind" "$(pg_kind 'ssh-ed25519 AAAA t')" "appliance debug"
for pg_var in COMMIT BRANCH BUILD_TIME VERSION; do
    assert_contains "compose hands the dashboard PITHEAD_APPLIANCE_$pg_var" "$(cat "$ROOT/docker-compose.yml")" "- PITHEAD_APPLIANCE_$pg_var=\${PITHEAD_APPLIANCE_$pg_var:-}"
done
assert_contains "compose hands the dashboard the booted slot" "$(cat "$ROOT/docker-compose.yml")" '- PITHEAD_BUILD_SLOT=${PITHEAD_BUILD_SLOT:-}'
pg_missing=""
for verb in up apply upgrade restart setup render; do
    [ "$(pg_calls "$PG/dev" "$verb" --bogus)" -gt 0 ] || pg_missing="$pg_missing $verb"
done
assert_eq "provenance: up apply upgrade restart setup render still compute git provenance" "$pg_missing" ""
