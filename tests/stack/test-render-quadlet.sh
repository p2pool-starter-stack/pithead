# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

: "${ROOT:?}" "${SANDBOX:?}"

echo "== unit: render-quadlet parity vs os/quadlet fixtures (#77 phase 1) =="
# The renderer must reproduce the spike-proven unit set byte-for-byte from the fixture env — the
# os/quadlet files ran live in the #78 spike, so any drift here needs a bench re-proof, not just
# an updated fixture.
QOUT="$SANDBOX/quadlet-out"
# shellcheck disable=SC2034
QUADLET_COMPOSE_FILE="$ROOT/docker-compose.yml"
run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/fixture.env" "$QOUT" >/dev/null
assert_contains "remote Quadlet Tor receives P2Pool onion port (#2936)" \
    "$(sed -n 's/^Environment=//p' "$QOUT/tor.container")" '"P2POOL_PORT=37888"'
for f in mining.network proxy.network tor.container p2pool.container xmrig-proxy.container \
    caddy.container docker-proxy.container docker-control.container dashboard.container; do
    assert_eq "quadlet parity: $f" "$(diff -u "$ROOT/os/quadlet/$f" "$QOUT/$f" 2>&1 | head -c 300)" ""
done
assert_eq "quadlet p2pool disables its persistent file log (#1989)" "$(grep -c '^Exec=--no-log-file ' "$QOUT/p2pool.container")" "1"
compose_caddy=$(awk '/^  caddy:/{f=1;next} f&&/^  [a-z]/{f=0} f&&/^    image:/{print $2; exit}' "$ROOT/docker-compose.yml")
assert_eq "compose builds caddy as a pithead image (control)" \
    "$compose_caddy" '${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-caddy:${STACK_VERSION:-dev}'
assert_eq "quadlet caddy image is the pithead registry image (#2630)" \
    "$(sed -n 's|^Image=||p' "$QOUT/caddy.container")" "ghcr.io/p2pool-starter-stack/pithead-caddy:v1.14.0"
for img in caddy socket-proxy; do
    for pkg in busybox busybox-binsh ssl_client; do
        assert_contains "build/$img requires $pkg 1.37.0-r32 or later" "$(cat "$ROOT/build/$img/Dockerfile")" "\"$pkg>=1.37.0-r32\""
    done
done
assert_contains "build/caddy replaces golang.org/x/net" "$(cat "$ROOT/build/caddy/Dockerfile")" '--replace "golang.org/x/net=golang.org/x/net@${X_NET_VERSION}"'
assert_contains "build/caddy reads the module list of the built binary" "$(cat "$ROOT/build/caddy/Dockerfile")" 'go version -m /usr/bin/caddy > /tmp/modules'
assert_contains "build/caddy checks the x/net version in the built binary" "$(cat "$ROOT/build/caddy/Dockerfile")" 'grep -Eq "^[[:space:]]+=>[[:space:]]+golang.org/x/net[[:space:]]+${X_NET_VERSION}[[:space:]]+h1:" /tmp/modules'
assert_contains "build/caddy replaces klauspost/compress" "$(cat "$ROOT/build/caddy/Dockerfile")" '--replace "github.com/klauspost/compress=github.com/klauspost/compress@${COMPRESS_VERSION}"'
assert_contains "build/caddy checks the compress version in the built binary" "$(cat "$ROOT/build/caddy/Dockerfile")" 'grep -Eq "^[[:space:]]+=>[[:space:]]+github.com/klauspost/compress[[:space:]]+${COMPRESS_VERSION}[[:space:]]+h1:" /tmp/modules'
assert_contains "build/caddy fetches modules only through the Go proxy and checksum database" "$(cat "$ROOT/build/caddy/Dockerfile")" 'ENV GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org'
assert_contains "build/caddy checks the caddy module version in the built binary" "$(cat "$ROOT/build/caddy/Dockerfile")" 'grep -Eq "^[[:space:]]+dep[[:space:]]+github.com/caddyserver/caddy/v2[[:space:]]+${CADDY_VERSION}[[:space:]]+h1:" /tmp/modules'
assert_contains "build/caddy lets the copied binary bind low ports" "$(cat "$ROOT/build/caddy/Dockerfile")" '&& setcap cap_net_bind_service=+ep /usr/bin/caddy'
assert_contains "build/caddy checks the binary against the runtime image version" "$(cat "$ROOT/build/caddy/Dockerfile")" '&& caddy version | grep -q "^${CADDY_VERSION} "'
assert_contains "build/socket-proxy keeps Podman's own API out of the allow rules" "$(cat "$ROOT/build/socket-proxy/Dockerfile")" "&& sed -i 's|(/libpod)?||g' /usr/local/etc/haproxy/haproxy.cfg.template"
assert_contains "build/socket-proxy fails when an allow rule still names Podman's API" "$(cat "$ROOT/build/socket-proxy/Dockerfile")" "&& ! grep -E '^[[:space:]]*(http-request allow|use_backend).*libpod' /usr/local/etc/haproxy/haproxy.cfg.template"
assert_contains "build/socket-proxy checks haproxy still runs" "$(cat "$ROOT/build/socket-proxy/Dockerfile")" '&& haproxy -v >/dev/null'
for pair in caddy:caddy docker-proxy:socket-proxy docker-control:socket-proxy; do
    assert_eq "compose builds ${pair%%:*} as pithead-${pair##*:}" \
        "$(awk -v s="  ${pair%%:*}:" '$0==s{f=1;next} f&&/^  [a-z]/{f=0} f&&/^    (image|build):/{printf "%s %s ", $1, $2}' "$ROOT/docker-compose.yml")" \
        "image: \${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}/pithead-${pair##*:}:\${STACK_VERSION:-dev} build: ./build/${pair##*:} "
done
QNOAUTH="$SANDBOX/quadlet-no-auth-out"
sed -E 's/^MONERO_NODE_(USERNAME|PASSWORD)=.*/MONERO_NODE_\1=/' "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/no-auth.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/no-auth.env" "$QNOAUTH" >/dev/null
assert_eq "remote node without RPC auth omits --rpc-login (#2278)" \
    "$(sed -n '/^Exec=/p' "$QNOAUTH/p2pool.container")" \
    "Exec=--no-log-file --host 192.168.1.243 --rpc-port 18081 --zmq-port 18083 --wallet your_monero_wallet_address --merge-mine tari://192.168.1.243:18142 your_tari_wallet_address --onion-address rendered-p2pool-onion.onion --local-api --stratum 0.0.0.0:3333 --p2p 0.0.0.0:37888 --data-api /stats"
QEMPTY_PASSWORD="$SANDBOX/quadlet-empty-password-out"
sed -E 's/^MONERO_NODE_PASSWORD=.*/MONERO_NODE_PASSWORD=/' "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/empty-password.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/empty-password.env" "$QEMPTY_PASSWORD" >/dev/null
assert_eq "remote node with an empty password keeps --rpc-login (#2278)" \
    "$(sed -n '/^Exec=/p' "$QEMPTY_PASSWORD/p2pool.container")" \
    'Exec=--no-log-file --host 192.168.1.243 --rpc-port 18081 --rpc-login "rendered-node-user:" --zmq-port 18083 --wallet your_monero_wallet_address --merge-mine tari://192.168.1.243:18142 your_tari_wallet_address --onion-address rendered-p2pool-onion.onion --local-api --stratum 0.0.0.0:3333 --p2p 0.0.0.0:37888 --data-api /stats'
# Exec= is parsed by systemd, not a shell. Keep the whole login in one quoted argument and escape
# systemd's own $ variable and % specifier syntax; otherwise a credential containing spaces can
# append flags to P2Pool's command line.
QLOGIN="$SANDBOX/quadlet-login-out"
awk '
    /^MONERO_NODE_USERNAME=/ { print "MONERO_NODE_USERNAME=rendered node \"user\\name"; next }
    /^MONERO_NODE_PASSWORD=/ { print "MONERO_NODE_PASSWORD=pass $HOME --wallet INJECTED %H"; next }
    { print }
' "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/login.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/login.env" "$QLOGIN" >/dev/null
assert_eq "node RPC login stays one systemd argument (#2333)" \
    "$(sed -n '/^Exec=/p' "$QLOGIN/p2pool.container")" \
    'Exec=--no-log-file --host 192.168.1.243 --rpc-port 18081 --rpc-login "rendered node \"user\\name:pass $$HOME --wallet INJECTED %%H" --zmq-port 18083 --wallet your_monero_wallet_address --merge-mine tari://192.168.1.243:18142 your_tari_wallet_address --onion-address rendered-p2pool-onion.onion --local-api --stratum 0.0.0.0:3333 --p2p 0.0.0.0:37888 --data-api /stats'
assert_eq "remote render emits no node units" "$(find "$QOUT" -name 'monerod.container' -o -name 'tari.container' | wc -l | tr -d ' ')" "0"
assert_contains "remote render passes TARI_MODE to the dashboard" \
    "$(sed -n 's/^Environment=//p' "$QOUT/dashboard.container")" '"TARI_MODE=remote"'
assert_contains "quadlet dashboard carries the stratum bind (#3384)" \
    "$(sed -n 's/^Environment=//p' "$QOUT/dashboard.container")" '"STRATUM_BIND=0.0.0.0"'
# The two render targets share one dashboard, and a variable added to the compose service can be
# left off the quadlet unit with nothing red (#1896: the three DASHBOARD_ONION_* values the header
# reads reached compose in #1880 and the unit not at all). Pin the DASHBOARD_* cluster, the keys
# the two paths are meant to share, as compose ⊆ quadlet, read off the compose file itself (no
# docker) and the rendered unit. Not the whole set: compose also carries the DIY channel's
# notification and XVB surface the appliance does not, so equality would be red by design. The
# first row is the parse's own control: a broken awk yields an empty set and a vacuous pass.
compose_dash_keys=$(awk '/^  dashboard:/{f=1;next} f&&/^  [a-z]/{f=0} f' "$ROOT/docker-compose.yml" | sed -nE 's/^ +- ([A-Z_]+)=.*/\1/p' | grep '^DASHBOARD_' | sort -u)
# Read the KEY out of each quoted assignment rather than splitting the line on spaces: since
# \#2040 every value is emitted as "KEY=VALUE", and a value may itself hold a space, so a
# space-split no longer yields one token per assignment.
quadlet_dash_keys=$(sed -n 's/^Environment=//p' "$QOUT/dashboard.container" | grep -oE '"DASHBOARD_[A-Za-z0-9_]+=' | sed -E 's/^"//; s/=$//' | sort -u)
assert_eq "compose parse sees the dashboard service's own keys (control)" "$(printf '%s\n' "$compose_dash_keys" | grep -c '^DASHBOARD_CONTROL_ENABLED$')" "1"
assert_eq "every DASHBOARD_* key compose gives the dashboard is on the quadlet unit (#1896)" "$(comm -23 <(printf '%s\n' "$compose_dash_keys") <(printf '%s\n' "$quadlet_dash_keys") | tr '\n' ' ')" ""
compose_donation_keys=$(awk '/^  dashboard:/{f=1;next} f&&/^  [a-z]/{f=0} f' "$ROOT/docker-compose.yml" | sed -nE 's/^ +- ([A-Z_]+)=.*/\1/p' | grep '^DONATION_' | sort -u)
quadlet_donation_keys=$(sed -n 's/^Environment=//p' "$QOUT/dashboard.container" | grep -oE '"DONATION_[A-Za-z0-9_]+=' | sed -E 's/^"//; s/=$//' | sort -u)
assert_eq "compose parse sees the three DONATION_* keys (control)" "$(printf '%s\n' "$compose_donation_keys" | wc -l | tr -d ' ')" "3"
assert_eq "every DONATION_* key compose gives the dashboard is on the quadlet unit (#3694)" "$(comm -23 <(printf '%s\n' "$compose_donation_keys") <(printf '%s\n' "$quadlet_donation_keys") | tr '\n' ' ')" ""
QDON="$SANDBOX/quadlet-donation-out"
sed -E 's|^DONATION_ENABLED=.*|DONATION_ENABLED=true|; s|^DONATION_PERCENT=.*|DONATION_PERCENT=5|; s|^DONATION_TOR_ENABLED=.*|DONATION_TOR_ENABLED=false|' \
    "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/donation.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/donation.env" "$QDON" >/dev/null
qdon_line=$(sed -n 's/^Environment=//p' "$QDON/dashboard.container")
assert_contains "#3694: DONATION_ENABLED=true reaches the dashboard unit" "$qdon_line" '"DONATION_ENABLED=true"'
assert_contains "#3694: DONATION_PERCENT=5 reaches the dashboard unit" "$qdon_line" '"DONATION_PERCENT=5"'
assert_contains "#3694: DONATION_TOR_ENABLED=false reaches the dashboard unit" "$qdon_line" '"DONATION_TOR_ENABLED=false"'
# systemd.exec reads Environment= as a SPACE-separated list of KEY=VALUE, so an unquoted value
# holding a space ends its assignment and systemd drops the remainder as malformed — silently: the
# unit starts and the container simply runs without the flags it was configured with (#2040).
# P2POOL_FLAGS is the value that shows it, being a flags string that legitimately holds spaces.
QFLAGS="$SANDBOX/quadlet-flags-out"
sed -E 's|^P2POOL_FLAGS=.*|P2POOL_FLAGS=--mini --socks5-proxy-type tor|' \
    "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/flags.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/flags.env" "$QFLAGS" >/dev/null
qflags_line=$(sed -n 's/^Environment=//p' "$QFLAGS/p2pool.container")
# Arming: without a genuinely multi-token value in the .env the row below passes on a value that
# never had a space in it, which is the shape this whole test exists to catch.
assert_eq "#2040 arming: the rendered value really carries three tokens" \
    "$(grep -c '^P2POOL_FLAGS=--mini --socks5-proxy-type tor$' "$SANDBOX/flags.env")" "1"
assert_eq "#2040: a P2POOL_FLAGS holding spaces renders ONE quoted assignment, not three" \
    "$qflags_line" '"P2POOL_FLAGS=--mini --socks5-proxy-type tor"'
# The counter-control: systemd only strips quotes it sees, so the assignment has to be quoted as a
# WHOLE — Environment=P2POOL_FLAGS="--mini ..." would leave the trailing tokens loose again.
assert_contains "#2040: the quotes wrap the whole assignment, key included" \
    "$qflags_line" '"P2POOL_FLAGS='
# systemd expands % specifiers inside unit files, so a literal % has to be doubled or it is
# rewritten: %H becomes the hostname. An operator-supplied flag or password is where this lands.
QPCT="$SANDBOX/quadlet-pct-out"
sed -E 's|^P2POOL_FLAGS=.*|P2POOL_FLAGS=--x 50% --host %H|' \
    "$ROOT/os/quadlet/fixture.env" >"$SANDBOX/pct.env"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/pct.env" "$QPCT" >/dev/null
qpct_line=$(sed -n 's/^Environment=//p' "$QPCT/p2pool.container")
assert_eq "#2040 arming: the fixture really carries a literal % and a %H specifier" \
    "$(grep -c '^P2POOL_FLAGS=--x 50% --host %H$' "$SANDBOX/pct.env")" "1"
assert_eq "#2040: literal % is doubled so systemd does not expand %H to the hostname" \
    "$qpct_line" '"P2POOL_FLAGS=--x 50%% --host %%H"'

for qcase in 'WALLET_RPC_PASSWORD|pass\nwanted-by=nobody|LF' 'WALLET_RPC_PASSWORD|pass\rwanted-by=nobody|CR' 'P2POOL_URL|p2pool\nPodmanArgs=--privileged|raw-interpolated LF'; do
    IFS='|' read -r qk qv ql <<<"$qcase"
    QCTL="$SANDBOX/quadlet-ctl-out"
    rm -rf "$QCTL"
    {
        grep -v "^$qk=" "$ROOT/os/quadlet/payout/fixture.env"
        printf '%s="%s"\n' "$qk" "$qv"
    } >"$SANDBOX/ctl.env"
    assert_eq "#4176 arming ($ql): the env file really carries the escaped control character" \
        "$(grep -cxF "$qk=\"$qv\"" "$SANDBOX/ctl.env")" "1"
    QCTLRC=0
    QCTLOUT=$(run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/ctl.env" "$QCTL" 2>&1) || QCTLRC=$?
    assert_eq "#4176 ($ql): a decoded control character in $qk exits non-zero" "$QCTLRC" "1"
    assert_contains "#4176 ($ql): the refusal names the key" "$QCTLOUT" "$qk"
    assert_eq "#4176 ($ql): the refusal happens before any unit file is created" \
        "$(find "$QCTL" 2>/dev/null | wc -l | tr -d ' ')" "0"
done

for qvar in PITHEAD_REGISTRY STACK_VERSION; do
    QCTL="$SANDBOX/quadlet-ctl-out"
    rm -rf "$QCTL"
    grep -v "^$qvar=" "$ROOT/os/quadlet/payout/fixture.env" >"$SANDBOX/ctl-nofallback.env"
    QCTLRC=0
    QCTLOUT=$(
        export "$qvar=reg.example"$'\nPodmanArgs=--privileged'
        run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/ctl-nofallback.env" "$QCTL" 2>&1
    ) || QCTLRC=$?
    assert_eq "#4176: a newline in the $qvar process fallback exits non-zero" "$QCTLRC" "1"
    assert_contains "#4176: the refusal names $qvar" "$QCTLOUT" "$qvar"
    assert_eq "#4176: the $qvar fallback refusal happens before any unit file is created" \
        "$(find "$QCTL" 2>/dev/null | wc -l | tr -d ' ')" "0"
done

# The local-node variant (bench-proven 2026-07-24): profiles on, 11 files, node units included.
QLOCAL="$SANDBOX/quadlet-local-out"
run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/local/fixture.env" "$QLOCAL" >/dev/null
assert_contains "local Quadlet Tor receives P2Pool onion port (#2936)" \
    "$(sed -n 's/^Environment=//p' "$QLOCAL/tor.container")" '"P2POOL_PORT=37888"'
for f in mining.network proxy.network tor.container monerod.container tari.container \
    p2pool.container xmrig-proxy.container caddy.container docker-proxy.container \
    docker-control.container dashboard.container; do
    assert_eq "quadlet local parity: $f" "$(diff -u "$ROOT/os/quadlet/local/$f" "$QLOCAL/$f" 2>&1 | head -c 300)" ""
done
# #2627: the node must not be PID 1 — a zombie PID 1 cannot be signalled, so a stop fails.
assert_eq "#2627: tari runs under podman's init (RunInit)" "$(grep -c '^RunInit=true$' "$QLOCAL/tari.container")" "1"
assert_contains "local render passes TARI_MODE to the dashboard" \
    "$(sed -n 's/^Environment=//p' "$QLOCAL/dashboard.container")" '"TARI_MODE=local"'
# The payout-confirm variant (bench-proven 2026-07-24): both wallet profiles, 13 files, the
# dashboard gains the payout env keys only in this set (the others stay byte-identical).
QPAY="$SANDBOX/quadlet-payout-out"
run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/payout/fixture.env" "$QPAY" >/dev/null
for f in mining.network proxy.network tor.container monerod.container tari.container \
    wallet-rpc.container tari-wallet.container p2pool.container xmrig-proxy.container \
    caddy.container docker-proxy.container docker-control.container dashboard.container; do
    assert_eq "quadlet payout parity: $f" "$(diff -u "$ROOT/os/quadlet/payout/$f" "$QPAY/$f" 2>&1 | head -c 300)" ""
done
(
    cat "$ROOT/os/quadlet/payout/fixture.env"
    echo MONERO_VIEW_KEY=sentinel-view-key
) >"$SANDBOX/view-key.env"
QVK="$SANDBOX/quadlet-viewkey-out"
run_sourced "$SANDBOX" render_quadlet_units "$SANDBOX/view-key.env" "$QVK" >/dev/null
assert_eq "#4198: no quadlet unit carries the Monero view key" "$(grep -rl sentinel-view-key "$QVK" || true)" ""
assert_contains "#4198: wallet-rpc mounts the view key file read-only" "$(cat "$QVK/wallet-rpc.container")" "Volume=/opt/pithead/data/monero-view-key.secret:/run/secrets/monero_view_key:ro"
wallet_rpc_block="$(awk '/^  wallet-rpc:/{f=1;next} f&&/^  [a-z]/{f=0} f' "$ROOT/docker-compose.yml")"
assert_not_contains "#4198: compose wallet-rpc never carries the view key in its environment" "$wallet_rpc_block" "MONERO_VIEW_KEY"
assert_contains "#4198: compose wallet-rpc mounts the view key as a secret" "$wallet_rpc_block" "- monero_view_key"
compose_control_env=$(awk '/^  docker-control:/{f=1;next} f&&/^  [a-z]/{f=0} f&&/^    environment:/{e=1;next} e&&/^      - /{sub(/^      - /,"");print;next} e{exit}' "$ROOT/docker-compose.yml" | sort | tr '\n' ' ')
assert_eq "compose parse finds the docker-control environment (control)" "$compose_control_env" "ALLOW_START=1 ALLOW_STOP=1 POST=1 "
assert_eq "quadlet remote docker-control Environment matches compose's (#4769)" \
    "$(sed -n 's/^Environment=//p' "$QOUT/docker-control.container" | tr ' ' '\n' | sort | tr '\n' ' ')" "$compose_control_env"
assert_eq "quadlet local docker-control Environment matches compose's (#4769)" \
    "$(sed -n 's/^Environment=//p' "$QLOCAL/docker-control.container" | tr ' ' '\n' | sort | tr '\n' ' ')" "$compose_control_env"
assert_eq "quadlet payout docker-control Environment matches compose's (#4769)" \
    "$(sed -n 's/^Environment=//p' "$QPAY/docker-control.container" | tr ' ' '\n' | sort | tr '\n' ' ')" "$compose_control_env"
assert_eq "#2657: tari-wallet runs under podman's init (RunInit)" "$(grep -c '^RunInit=true$' "$QPAY/tari-wallet.container")" "1"
assert_eq "#2919: tari-wallet has the same 60 s container stop timeout as Compose" "$(awk '/^\[Container\]$/{in_container=1;next} /^\[/{in_container=0} in_container && /^StopTimeout=60$/{n++} END{print n+0}' "$QPAY/tari-wallet.container")" "1"
assert_eq "payout profiles keep Tor's quadlet unchanged (#2859)" "$(diff -u "$QLOCAL/tor.container" "$QPAY/tor.container" 2>&1)" ""
compose_tari=$(for svc in tari tari-wallet; do
    awk -v s="  $svc:" '$0==s{f=1;next} f&&/^  [a-z]/{f=0} f&&/^    image:/{print $2;exit}' "$ROOT/docker-compose.yml"
done)
assert_eq "compose parse finds both Tari images (control)" "$(grep -c '^ghcr.io/tari-project/minotari_' <<<"$compose_tari")" "2"
assert_eq "quadlet Tari node and wallet images match compose (#2624)" \
    "$(sed -n 's/^Image=//p' "$QPAY/tari.container" "$QPAY/tari-wallet.container")" "$compose_tari"
assert_eq "tari-wallet quadlet can repair and drop uid (#2454)" "$(grep -Ec '^(User=0:0|AddCapability=CHOWN DAC_OVERRIDE SETUID SETGID KILL)$' "$QPAY/tari-wallet.container")" "2"
assert_contains "tari-wallet healthcheck probes gRPC (#2498)" "$(cat "$QPAY/tari-wallet.container")" "HealthCmd=/wallet-config/wallet-healthcheck.sh"
assert_eq "local render emits no wallet units" "$(find "$QLOCAL" -name 'wallet-rpc.container' -o -name 'tari-wallet.container' | wc -l | tr -d ' ')" "0"
compose_control_env=$(awk '/^  docker-control:/{f=1;next} f&&/^  [a-z]/{f=0} f' "$ROOT/docker-compose.yml" | sed -nE 's/^ +- ([A-Z_]+=[^ ]*)$/\1/p' | paste -sd ' ' -)
assert_eq "compose parse finds the docker-control switches (control)" "$(grep -oE 'POST=1|ALLOW_START=1|ALLOW_STOP=1' <<<"$compose_control_env" | wc -l | tr -d ' ')" "3"
assert_eq "quadlet docker-control carries exactly the compose switches in all three renders" \
    "$(sed -n 's/^Environment=//p' "$QOUT/docker-control.container" "$QLOCAL/docker-control.container" "$QPAY/docker-control.container")" \
    "$(printf '%s\n' "$compose_control_env" "$compose_control_env" "$compose_control_env")"

QBUMP="$SANDBOX/quadlet-compose-bump-out"
sed -E 's|^    image: ghcr.io/tari-project/minotari_console_wallet:[^ ]+$|    image: ghcr.io/tari-project/minotari_console_wallet:v9.9.9@sha256:0000000000000000000000000000000000000000000000000000000000000000|' \
    "$ROOT/docker-compose.yml" >"$SANDBOX/compose-bump.yml"
assert_eq "#4252 arming: the compose copy really carries the bumped wallet ref" \
    "$(grep -c '^    image: ghcr.io/tari-project/minotari_console_wallet:v9.9.9@sha256:0000000000000000000000000000000000000000000000000000000000000000$' "$SANDBOX/compose-bump.yml")" "1"
(QUADLET_COMPOSE_FILE="$SANDBOX/compose-bump.yml" \
    run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/payout/fixture.env" "$QBUMP" >/dev/null)
assert_eq "#4252: a bumped compose wallet ref renders unedited" \
    "$(sed -n 's/^Image=//p' "$QBUMP/tari-wallet.container")" \
    "ghcr.io/tari-project/minotari_console_wallet:v9.9.9@sha256:0000000000000000000000000000000000000000000000000000000000000000"
assert_eq "pithead-built services render the registry image, not a compose pin" \
    "$(sed -n 's/^Image=//p' "$QBUMP/caddy.container" "$QBUMP/docker-proxy.container" "$QBUMP/docker-control.container" | sort | tr '\n' ' ')" \
    "ghcr.io/p2pool-starter-stack/pithead-caddy:v1.14.0 ghcr.io/p2pool-starter-stack/pithead-socket-proxy:v1.14.0 ghcr.io/p2pool-starter-stack/pithead-socket-proxy:v1.14.0 "
QREL="$SANDBOX/quadlet-release-pins-out"
pinned_compose_fixture "$SANDBOX"
(QUADLET_COMPOSE_FILE="$SANDBOX/docker-compose.yml" \
    run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/payout/fixture.env" "$QREL" >/dev/null)
assert_eq "a release compose renders caddy and both socket proxies with its digests (#2630)" \
    "$(sed -n 's/^Image=//p' "$QREL/caddy.container" "$QREL/docker-proxy.container" "$QREL/docker-control.container" | sort | tr '\n' ' ')" \
    "$(printf 'ghcr.io/p2pool-starter-stack/pithead-%s:v1.14.0@sha256:'"$(printf 'c%.0s' {1..64})"' ' caddy socket-proxy socket-proxy)"
rm -f "$SANDBOX/docker-compose.yml"
QNOIMG="$SANDBOX/quadlet-compose-no-img-out"
sed '/^    image: ghcr.io\/tari-project\/minotari_console_wallet:/d' "$ROOT/docker-compose.yml" >"$SANDBOX/compose-noimg.yml"
assert_eq "#4252 arming: the compose copy really lost the wallet image line" \
    "$(grep -c '^    image: ghcr.io/tari-project/minotari_console_wallet:' "$SANDBOX/compose-noimg.yml")" "0"
QNOIMGRC=0
QNOIMGOUT=$( (QUADLET_COMPOSE_FILE="$SANDBOX/compose-noimg.yml" \
    run_sourced "$SANDBOX" render_quadlet_units "$ROOT/os/quadlet/payout/fixture.env" "$QNOIMG" 2>&1)) || QNOIMGRC=$?
assert_eq "#4252: a compose file without the service pin exits non-zero" "$QNOIMGRC" "1"
assert_contains "#4252: the refusal names the service and the compose file" "$QNOIMGOUT" "no image for service tari-wallet"
assert_eq "#4252: the refusal happens before any unit file is created" \
    "$(find "$QNOIMG" 2>/dev/null | wc -l | tr -d ' ')" "0"
