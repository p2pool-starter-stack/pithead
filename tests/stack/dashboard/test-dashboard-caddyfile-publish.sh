# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: generate_caddyfile publishes by replacement (#3418) =="
CADDY_PUB="$SANDBOX/caddy-publish"
mkdir -p "$CADDY_PUB/bin"
cat >"$CADDY_PUB/bin/chmod" <<'STUB'
#!/usr/bin/env bash
last="${*: -1}"
[ -z "${CHMOD_LOG:-}" ] || { stat -c '%a' "$last" 2>/dev/null || stat -f '%Lp' "$last"; } >>"$CHMOD_LOG"
case "$last" in
${CHMOD_REFUSE:-//}) echo "chmod: Operation not permitted" >&2; exit 1 ;;
esac
exec /bin/chmod "$@"
STUB
/bin/chmod 755 "$CADDY_PUB/bin/chmod"

caddy_publish() {
    (
        cd "$CADDY_PUB" || exit 99
        # shellcheck disable=SC1090
        source "$STACK" 2>/dev/null
        trap cleanup_env_staging EXIT
        umask 0002
        PATH="$CADDY_PUB/bin:$PATH" DASHBOARD_SECURE=true HOST_IP=box.lan DASHBOARD_AUTH_HASH_B64="" \
            generate_caddyfile >/dev/null 2>&1
    )
}
caddy_stages() { find "$CADDY_PUB" -name 'Caddyfile.pithead.*' | wc -l | tr -d ' '; }

CHMOD_LOG="$CADDY_PUB/chmod.log" caddy_publish
assert_rc "a fresh Caddyfile renders" "$?" 0
assert_eq "a fresh Caddyfile ends 0644 under a group-writable umask" "$(file_mode "$CADDY_PUB/Caddyfile")" 644
assert_eq "a fresh Caddyfile is never group or world writable before its mode is set" "$(cat "$CADDY_PUB/chmod.log")" 600

echo old-config >"$CADDY_PUB/Caddyfile"
/bin/chmod 664 "$CADDY_PUB/Caddyfile"
exec 7>>"$CADDY_PUB/Caddyfile"
caddy_publish
assert_rc "a render over a 0664 Caddyfile succeeds" "$?" 0
echo planted-by-open-writer >&7
exec 7>&-
assert_not_contains "a descriptor opened before the render cannot change the new Caddyfile" \
    "$(cat "$CADDY_PUB/Caddyfile")" planted-by-open-writer
assert_eq "a render over a 0664 Caddyfile ends 0644" "$(file_mode "$CADDY_PUB/Caddyfile")" 644

/bin/chmod 444 "$CADDY_PUB/Caddyfile"
caddy_publish
assert_rc "a render replaces a read-only Caddyfile" "$?" 0
assert_eq "a replaced read-only Caddyfile ends 0644" "$(file_mode "$CADDY_PUB/Caddyfile")" 644

/bin/chmod 664 "$CADDY_PUB/Caddyfile"
CHMOD_REFUSE='Caddyfile' caddy_publish
assert_rc "a Caddyfile whose mode the operator may not change still renders" "$?" 0

echo kept-config >"$CADDY_PUB/Caddyfile"
CHMOD_REFUSE='*Caddyfile.pithead.*' caddy_publish
assert_rc "a failed mode change fails the render" "$?" 1
assert_eq "a failed mode change keeps the previous Caddyfile" "$(cat "$CADDY_PUB/Caddyfile")" kept-config
assert_eq "a failed render leaves no staged copy" "$(caddy_stages)" 0

rm -f "$CADDY_PUB/Caddyfile"
echo private-config >"$CADDY_PUB/private"
/bin/chmod 600 "$CADDY_PUB/private"
ln -s private "$CADDY_PUB/Caddyfile"
caddy_publish
assert_rc "a linked Caddyfile is refused" "$?" 1
assert_eq "a refused link leaves its private target's contents" "$(cat "$CADDY_PUB/private")" private-config
assert_eq "a refused link leaves its private target's mode" "$(file_mode "$CADDY_PUB/private")" 600
assert_eq "a refused link leaves no staged copy" "$(caddy_stages)" 0

rm -f "$CADDY_PUB/Caddyfile"
mkdir "$CADDY_PUB/Caddyfile"
caddy_publish
assert_rc "a directory at the Caddyfile path is refused" "$?" 1
assert_eq "nothing is moved into the refused directory" "$(find "$CADDY_PUB/Caddyfile" -type f | wc -l | tr -d ' ')" 0
rm -rf "$CADDY_PUB"
