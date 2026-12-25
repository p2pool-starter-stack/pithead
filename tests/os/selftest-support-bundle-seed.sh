#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "  ok   — $1"
    else
        echo "  FAIL — $1 (expected $3, got $2)"
        fails=$((fails + 1))
    fi
}

real_grep=$(command -v grep)
real_mv=$(command -v mv)
mkdir -p "$td/bin" "$td/tor" "$td/caddy"
printf 'TOR_DATA_DIR=%s\nCADDY_LOG_DIR=%s\n' "$td/tor" "$td/caddy" >"$td/env"
cat >"$td/bin/podman" <<EOF
#!/bin/sh
echo "\$*" >>"$td/podman-calls"
case "\$1" in
inspect) case "\$*" in *LogConfig*) echo json-file ;; "inspect monerod "*) echo monerod.service ;; *) echo tor.service ;; esac ;;
exec) case "\$*" in *tor-healthcheck.sh) [ "\${SB_TOR_UP:-}" = 1 ]; exit ;; esac
    printf '%s\n' "\$5" | sed -n "s/^echo '\(.*\)' >.*/\1/p" >"$td/container-line" ;;
ps) [ "\${SB_MONEROD:-}" != up ] || echo 0123abcd ;;
logs) [ "\${SB_CTR_IN:-}" != podman ] || cat "$td/container-line" ;;
esac
EOF
cat >"$td/bin/journalctl" <<EOF
#!/bin/sh
case "\$1" in
-t) cat "$td/journal" ;;
-u) [ "\${SB_CTR_IN:-}" != unit ] || cat "$td/container-line" ;;
esac
EOF
cat >"$td/bin/systemd-cat" <<EOF
#!/bin/sh
sed "/^sbproof-\${SB_JOURNAL_DROP:-none}-/d" >>"$td/journal"
EOF
cat >"$td/bin/systemctl" <<EOF
#!/bin/sh
echo "\$*" >>"$td/systemctl-calls"
[ "\${SB_UNIT_BREAK:-}" != 1 ]
EOF
printf '#!/bin/sh\nexit 0\n' >"$td/bin/sleep"
cat >"$td/bin/grep" <<EOF
#!/bin/sh
if [ "\${SB_GREP_BREAK:-}" = 1 ] && [ "\$1" = -vF ]; then
    head -n1 "\$4"
    exit 2
fi
exec "$real_grep" "\$@"
EOF
cat >"$td/bin/mv" <<EOF
#!/bin/sh
[ "\${SB_MV_BREAK:-}" != 1 ] || exit 1
exec "$real_mv" "\$@"
EOF
chmod +x "$td"/bin/*
seed() { SBPROOF_ENV="$td/env" SBPROOF_RUN="$td" PATH="$td/bin:$PATH" bash "$HERE/support-bundle-guest-seed.sh" T1 "$1"; }

echo "== the seeded window is accepted only when every seeded line can be read back =="
window_case() {
    local rc=0
    rm -f "$td/podman-calls" "$td/tor/state" "$td"/caddy/*
    : >"$td/journal"
    : >"$td/container-line"
    case "$2" in
    tor-state) ln -s /dev/null "$td/tor/state" ;;
    caddy) ln -s /dev/null "$td/caddy/access-sbproof-T1.log" ;;
    esac
    SB_CTR_IN="$1" SB_JOURNAL_DROP="$2" seed window >"$td/window" 2>"$td/window-err" || rc=$?
    printf '%s %s' "$rc" "$(sed -n 's/^CTRDIAG .*driver=/driver=/p' "$td/window")"
}
seeded_secrets() {
    local secret
    sed -n 's/^CANARY //p' "$td/window" | while IFS= read -r secret; do
        if cat "$td/journal" "$td/container-line" "$td/tor/state" "$td"/caddy/* | grep -cF -- "$secret" >/dev/null; then echo written; else echo absent; fi
    done | sort | uniq -c | tr -s ' '
}
check "a container line that only podman logs shows is accepted" "$(window_case podman none)" "0 driver=json-file unit_journal=no podman_logs=yes"
since=$(sed -n 's/^WINDOW \([^ ]*\) .*/\1/p' "$td/window")
check "podman logs is read once, from the start of the window" "$(grep '^logs' "$td/podman-calls")" "logs --since ${since:-none} tor"
check "each of the seven declared secrets is written to the guest" "$(seeded_secrets)" " 7 written"
check "a container line that only the unit journal shows is accepted" "$(window_case unit none)" "0 driver=json-file unit_journal=yes podman_logs=no"
check "a container line shown nowhere fails the seed" "$(window_case nowhere none)" "12 driver=json-file unit_journal=no podman_logs=no"
check "a journal that drops the line inside the window fails the seed" "$(window_case podman in)" "11 "
check "a journal that drops the line before the window fails the seed" "$(window_case podman before)" "11 "
check "a journal that drops the line after the window fails the seed" "$(window_case podman after)" "15 driver=json-file unit_journal=no podman_logs=yes"
check "a seed that fails last still prints no window" "$(grep -c '^WINDOW' "$td/window" || true)" 0
check "a Tor state that does not keep the line fails the seed" "$(window_case podman tor-state)" "13 driver=json-file unit_journal=no podman_logs=yes"
check "a Caddy log that does not keep the line fails the seed" "$(window_case podman caddy)" "14 driver=json-file unit_journal=no podman_logs=yes"
rm -f "$td/tor/state" "$td"/caddy/*

echo "== the seed cleanup never publishes a partial Tor state =="
cleanup_case() {
    local rc=0
    printf '%s' "$2" >"$td/tor/state"
    chmod 640 "$td/tor/state"
    : >"$td/caddy/access-sbproof-T1.log"
    : >"$td/podman-calls"
    SB_GREP_BREAK="$([ "$1" != filter ] || echo 1)" SB_MV_BREAK="$([ "$1" != replace ] || echo 1)" seed cleanup 2>/dev/null || rc=$?
    printf '%s|%s|%s' "$rc" "$(find "$td/tor" "$td/caddy" -type f | wc -l | tr -d ' ')" "$(cat "$td/tor/state")"
}
full=$'Guard in=real\nTorKey sbproofkey-T1\nGuard in=sbproof bridge_addr=sbproofkey-T1\nVersion 1\n'
check "a filter that writes one line and exits 2 leaves only the unchanged state" "$(cleanup_case filter "$full")" "21|1|${full%$'\n'}"
check "a replacement that fails leaves only the unchanged state" "$(cleanup_case replace "$full")" "22|1|${full%$'\n'}"
check "a clean filter removes only the seeded lines and the seeded Caddy log" "$(cleanup_case none "$full")" $'0|1|Guard in=real\nVersion 1'
check "a state holding only seeded lines becomes empty" "$(cleanup_case none $'TorKey sbproofkey-T1\n')" "0|1|"
check "the cleanup continues a Tor left stopped" "$(grep -c '^kill -s CONT tor$' "$td/podman-calls")" 1
check "the replaced state keeps the original mode" "$(stat -c %a "$td/tor/state")" 640

echo "== the Tor wedge stops the process and counts as undone only when the healthcheck passes again =="
seed wedge-tor
check "the wedge stops the Tor process" "$(tail -n1 "$td/podman-calls")" "kill -s STOP tor"
: >"$td/podman-calls"
release_case() {
    local rc=0
    SB_TOR_UP="$1" seed release-tor || rc=$?
    echo "$rc"
}
check "a Tor whose healthcheck passes is released" "$(release_case 1)" 0
check "the release continues the Tor process first" "$(head -n1 "$td/podman-calls")" "kill -s CONT tor"
check "a Tor whose healthcheck never passes fails the release" "$(release_case 0)" 1
seed reseed-tor-state
seed reseed-tor-state
check "a Tor state that lost the seeded lines gets both back once" "$(grep -c sbproofkey-T1 "$td/tor/state")" 2

echo "== the monerod steps report what the guest did =="
monerod_case() {
    local rc=0
    : >"$td/systemctl-calls"
    SB_MONEROD="$2" SB_UNIT_BREAK="${3:-}" seed "$1" 2>/dev/null || rc=$?
    printf '%s|%s' "$rc" "$(cat "$td/systemctl-calls")"
}
check "a running monerod is found" "$(monerod_case has-monerod up)" "0|"
check "a guest without monerod is reported" "$(monerod_case has-monerod down)" "1|"
check "monerod is stopped through its unit" "$(monerod_case stop-monerod up)" "0|stop monerod.service"
check "a unit that does not stop fails the step" "$(monerod_case stop-monerod up 1)" "1|stop monerod.service"
check "monerod is started through the same unit" "$(monerod_case start-monerod up)" "0|start monerod.service"
check "a monerod that never comes back fails the step" "$(monerod_case start-monerod down)" "1|start monerod.service"

[ "$fails" -eq 0 ] || exit 1
echo "support bundle seed selftest: ok"
