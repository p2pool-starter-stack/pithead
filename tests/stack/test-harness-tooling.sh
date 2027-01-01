# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Repo-tooling self-tests (#1105 Phase 1 domain: harness core). Sourced by tests/stack/run.sh
# after lib.sh — the harness (ok/bad/assert_*, SANDBOX) is already loaded.
echo "== unit: lint-docs-voice self-test (#1441) =="
# An empty `git ls-files '*.md'` enumeration (broken glob, over-matching filter, run outside a
# checkout) used to read as a clean scan — rc 0 either way. Its --self-test runs the real script
# end to end in a throwaway repo with no tracked .md files and fails unless it refuses instead.
bash "$ROOT/scripts/lint/lint-docs-voice.sh" --self-test >/dev/null 2>&1
assert_rc "docs-voice guard self-test passes" "$?" "0"

# The assertion above only proves anything if the script still RECOGNISES --self-test: a revert
# that drops the flag along with the guard (i.e. exactly the pre-#1441 script) makes the flag a
# silent no-op — it just runs the ordinary scan against this real checkout, which has real
# tracked docs and no banned words, and exits 0 regardless of the missing guard. That reverted
# script would pass the assertion above. So drive the guard directly too, with no dependence on
# the script knowing its own flag: an empty-enumeration repo must make the UNFLAGGED script
# refuse, not pass.
empty_repo="$SANDBOX/lint-docs-voice-empty"
mkdir -p "$empty_repo"
git init -q "$empty_repo" >/dev/null
out=$(cd "$empty_repo" && bash "$ROOT/scripts/lint/lint-docs-voice.sh" 2>&1) && rc=0 || rc=$?
assert_rc "docs-voice guard refuses an empty prose-doc enumeration directly" "$rc" "1"
assert_contains "docs-voice refusal names the empty enumeration" "$out" "prose-doc enumeration returned zero files"

echo "== unit: lint-operator-strings self-test (#755) =="
# The operator-strings guard's frontend scanner is non-trivial awk (comment-stripping + CSS-hex-colour
# skip); a silent break would make it stop catching leaks. Its --self-test drives fixtures through the
# real scanners and fails if a planted #NNN is missed or a hex colour/comment is wrongly flagged.
bash "$ROOT/scripts/lint/lint-operator-strings.sh" --self-test >/dev/null 2>&1
assert_rc "operator-strings guard self-test passes" "$?" "0"

echo "== unit: pin-watch self-test (#1128) =="
# Drives the real pin spellings and failed lookups: unreachable must never read as current.
bash "$ROOT/scripts/watch/pin-watch.sh" --self-test >/dev/null 2>&1
assert_rc "pin-watch self-test passes" "$?" "0"
go_watch_out=$(bash "$ROOT/scripts/watch/go-raise-watch.sh" --self-test 2>&1)
assert_rc "Go module raise watch self-test passes" "$?" "0"
assert_contains "Go module raise watch self-test prints its OK verdict" "$go_watch_out" "go-raise-watch self-test OK"
mkdir -p "$SANDBOX/no-go-bin" "$SANDBOX/old-go-bin"
ln -sf "$(command -v dirname)" "$SANDBOX/no-go-bin/dirname"
ln -sf "$(command -v dirname)" "$SANDBOX/old-go-bin/dirname"
printf '#!/bin/sh\necho "go version go1.19.8 linux/amd64"\n' >"$SANDBOX/old-go-bin/go"
chmod +x "$SANDBOX/old-go-bin/go"
go_watch_out=$(PATH="$SANDBOX/no-go-bin" "$BASH" "$ROOT/scripts/watch/go-raise-watch.sh" --self-test 2>&1)
assert_rc "Go module raise watch self-test fails without go" "$?" "1"
assert_contains "Go module raise watch self-test names the missing go tool" "$go_watch_out" "needs go 1.21 or newer"
go_watch_out=$(PATH="$SANDBOX/old-go-bin" "$BASH" "$ROOT/scripts/watch/go-raise-watch.sh" --self-test 2>&1)
assert_rc "Go module raise watch self-test fails on a Go older than 1.21" "$?" "1"
assert_contains "Go module raise watch self-test reports the old Go version" "$go_watch_out" "found: go version go1.19.8"

echo "== unit: the sudo fence no-ops host firewall and systemd verbs (#3442) =="
FENCE="$SANDBOX/sudo-fence"
mkdir -p "$FENCE"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$FENCE_LOG"\n' >"$FENCE/real-sudo"
chmod +x "$FENCE/real-sudo"
make_host_sudo_fence "$FENCE/bin" "$FENCE/real-sudo"
export FENCE_LOG="$FENCE/log"
: >"$FENCE_LOG"
fence_rc=0
printf 'a\n' | "$FENCE/bin/sudo" -n iptables-restore -w --noflush || fence_rc=$?
for fence_cmd in "iptables -N DOCKER-USER" "iptables-save -t filter" "ip6tables -S" "nft delete table inet pithead_egress" "systemctl enable pithead-tor-egress.service"; do
    # shellcheck disable=SC2086
    "$FENCE/bin/sudo" -n $fence_cmd </dev/null || fence_rc=$?
done
assert_rc "firewall and systemctl verbs succeed through the fence" "$fence_rc" "0"
assert_eq "none of them reaches the real sudo" "$(cat "$FENCE_LOG")" ""
"$FENCE/bin/sudo" -n tee /etc/pithead-fixture </dev/null
"$FENCE/bin/sudo" rm -f /etc/pithead-fixture
assert_eq "any other command reaches the real sudo with its arguments" "$(cat "$FENCE_LOG")" $'-n tee /etc/pithead-fixture\nrm -f /etc/pithead-fixture'
unset FENCE_LOG

echo "== unit: the PATH stubs hold on every route a fixture takes to a firewall or systemd tool (#3442) =="
STUBS="$SANDBOX/tool-stubs"
assert_eq "the fence covers the iptables family, nft and systemctl" "$HOST_FENCED_TOOLS" \
    "iptables iptables-save iptables-restore ip6tables ip6tables-save ip6tables-restore nft systemctl"
# shellcheck disable=SC2086
make_host_tool_stubs "$STUBS" "$STUBS.log" $HOST_FENCED_TOOLS
mkdir -p "$STUBS-shim"
printf '#!/usr/bin/env bash\nexec "$@"\n' >"$STUBS-shim/sudo"
chmod +x "$STUBS-shim/sudo"
for stub_tool in $HOST_FENCED_TOOLS; do
    (
        PATH="$STUBS:$PATH"
        hash -r
        "$stub_tool" --route-bare </dev/null
    )
    (
        PATH="$STUBS-shim:$STUBS:$PATH"
        hash -r
        sudo "$stub_tool" --route-shim </dev/null
    )
    if sudo -n true 2>/dev/null; then
        sudo -n env PATH="$STUBS-shim:$STUBS:$PATH" "$stub_tool" --route-real-sudo </dev/null
    fi
done
stub_count=$(printf '%s\n' $HOST_FENCED_TOOLS | wc -l | tr -d ' ')
assert_eq "every tool answers a bare PATH lookup from its stub" "$(grep -c -e '--route-bare' "$STUBS.log")" "$stub_count"
assert_eq "every tool answers a fixture's pass-through sudo from its stub" "$(grep -c -e '--route-shim' "$STUBS.log")" "$stub_count"
if sudo -n true 2>/dev/null; then
    assert_eq "every tool answers the real sudo's env PATH from its stub" "$(grep -c -e '--route-real-sudo' "$STUBS.log")" "$stub_count"
else
    echo "  SKIP: passwordless sudo is unavailable, so the real-sudo route did not run"
fi
printf '#!/bin/sh\nexit 0\n' >"$STUBS-shim/iptables"
chmod +x "$STUBS-shim/iptables"
assert_eq "a stub ahead of the host's tools leaks nothing" \
    "$(HOST_FENCE_DIR="$STUBS" PATH="$STUBS:$STUBS-shim:$PATH" host_fence_leaks)" ""
assert_eq "a host tool ahead of its stub is named" \
    "$(HOST_FENCE_DIR="$STUBS" PATH="$STUBS-shim:$STUBS:$PATH" host_fence_leaks)" "iptables"
unset STUBS stub_tool stub_count

echo "== unit: no test or script requires a GitHub-only variable (#3442) =="
assert_eq "no test or script needs RUNNER_* or GITHUB_* to be set" \
    "$(grep -rnE 'RUNNER_[A-Z_]+:[?]|GITHUB_[A-Z_]+:[?]' --include='*.sh' --include='*.py' "$ROOT/tests" "$ROOT/scripts")" ""

echo "== unit: #4938 images drop developer files =="
trim="$SANDBOX/trim"
mkdir -p "$trim/rf"/{.github,docs,images,scripts,tests,tools,systemd,util}
touch "$trim/rf"/{.gitignore,AGENTS.md,CHANGELOG.md,LICENSE,Makefile,README.md,VERSION,config.minimal.json,config.reference.json,package.json,package-lock.json,rigforge.sh}
cmd=$(grep -o 'rm -rf /tmp/rigforge\.tar\.gz [^\\]*' "$ROOT/os/rootfs/Dockerfile" | sed "s|/tmp/rigforge.tar.gz|$trim/rf.tgz|; s|/opt/rigforge|$trim/rf|g")
bash -c "$cmd"
assert_eq "the appliance keeps only RigForge's runtime files and licence" "$(find "$trim/rf" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | xargs)" \
    "LICENSE VERSION config.minimal.json config.reference.json rigforge.sh systemd util"
mkdir -p "$trim/app/mining_dashboard"/{sim,client/tari/proto,client/tari/generated}
cmd=$(sed -n '/ AS production$/,$s/^RUN chmod 755 entrypoint\.sh healthcheck\.sh && //p' "$ROOT/dashboard/Dockerfile")
(cd "$trim/app" && bash -c "$cmd")
assert_eq "the dashboard image drops the simulator and the protos, keeping the generated stubs" \
    "$(cd "$trim/app/mining_dashboard" && find . -type d | LC_ALL=C sort | xargs)" ". ./client ./client/tari ./client/tari/generated"
unset trim cmd

echo "== unit: #2879 rootfs dependency refresh =="
dockerfile="$ROOT/os/rootfs/Dockerfile"
tools="$ROOT/os/rootfs/tools"
assert_eq "Compose release pin" "$("$tools/module-version.sh" "$tools/compose/go.mod" github.com/docker/compose/v5)" "v5.8.1"
assert_eq "Compose commit pin" "$(sed -n 's/^ARG COMPOSE_COMMIT=//p' "$dockerfile")" "60046ef6022f64924562cb01806aaee0353ea5a1"
assert_eq "Compose raises x/net and containerd" "$(sed -n 's/^ARG COMPOSE_GO_RAISES=//p' "$dockerfile")" \
    '"golang.org/x/net@v0.64.0 github.com/containerd/containerd/v2@v2.4.4"'
assert_eq "Cosign release pin" "$("$tools/module-version.sh" "$tools/cosign/go.mod" github.com/sigstore/cosign/v3)" "v3.1.7"
assert_eq "Cosign compress floor is past CVE-2026-116591" "$("$tools/module-version.sh" "$tools/cosign/go.mod" github.com/klauspost/compress)" "v1.20.3"
assert_eq "the rootfs Dockerfile keeps no version ARG beside the tools modules" \
    "$(grep -cE '^ARG (COMPOSE|COSIGN)_VERSION=' "$dockerfile" || true)" "0"
assert_eq "Cosign commit pin" "$(sed -n 's/^ARG COSIGN_COMMIT=//p' "$dockerfile")" "b885999ed48e497e2d8992e9bb89a3b69eedf687"
assert_eq "Cosign declares that it needs no raise" "$(sed -n 's/^ARG COSIGN_GO_RAISES=//p' "$dockerfile")" '""'
assert_contains "a Cosign raise is applied when one is declared" "$(cat "$dockerfile")" '[ -z "${COSIGN_GO_RAISES}" ] || go -C /src/cosign get ${COSIGN_GO_RAISES}; }'
tree_state_cmd=$(grep -F 'version.gitTreeState=' "$dockerfile" | sed -n 's/.*gitTreeState=\$(//; s/)" *\\$//; p')
assert_eq "an empty Cosign raise list stamps the tree clean" "$(COSIGN_GO_RAISES='' eval "$tree_state_cmd")" "clean"
assert_eq "a declared Cosign raise stamps the tree dirty" "$(COSIGN_GO_RAISES='golang.org/x/net@v0.64.0' eval "$tree_state_cmd")" "dirty"
unset tree_state_cmd
assert_eq "no Trivy exception remains" "$(grep -vE '^(#|$)' "$ROOT/.config/trivyignore")" ""
assert_contains "the dashboard image drops the base's setuptools and wheel" "$(cat "$ROOT/dashboard/Dockerfile")" '&& python -m pip uninstall -y --root-user-action=ignore setuptools wheel'

echo "== unit: resolve-pins self-test (#1137) =="
bash "$ROOT/scripts/release/resolve-pins.sh" --self-test >/dev/null 2>&1
assert_rc "resolve-pins self-test passes" "$?" "0"

echo "== unit: verify-healthcheck-scripts self-test (#1098) =="
# #1098: docker-compose.yml named a healthcheck script (xmrig-proxy-healthcheck.sh) that the
# pinned appliance images predated — the container reported unhealthy forever with nothing
# actually broken. This is the narrower, permanent guard: does each service's OWN Dockerfile
# actually place a file where compose's healthcheck looks for it. The self-test drives the
# parsers (WORKDIR resolution, COPY --from=, multi-source directory COPYs) against fixtures and
# reproduces the issue's own named mutation end to end: rename the script in a Dockerfile without
# touching compose, and the check must go red.
bash "$ROOT/scripts/lint/verify-healthcheck-scripts.sh" --self-test >/dev/null 2>&1
assert_rc "verify-healthcheck-scripts self-test passes" "$?" "0"

echo "== unit: verify-healthcheck-scripts against the real tree (#1098) =="
# The self-test above proves the parsers; this proves the CURRENT docker-compose.yml and build/*
# Dockerfiles actually agree right now — the same real-tree pass release.sh and CI both get, so a
# healthcheck rename that forgets the compose side (or vice versa) fails here before it ever
# reaches an appliance.
bash "$ROOT/scripts/lint/verify-healthcheck-scripts.sh" >/dev/null 2>&1
assert_rc "every real healthcheck script exists where its own Dockerfile promises (#1098)" "$?" "0"

echo "== unit: image builds retry apt update (#1802) =="
for image in monero p2pool xmrig-proxy; do assert_contains "image build retries apt update with delayed, bounded backoff (#1802)" "$(cat "$ROOT/build/$image/Dockerfile")" 'for attempt in 1 2 3; do apt-get update && break || { [ "$attempt" = 3 ] && exit 1; sleep "$((attempt * 5))"; }; done'; done
echo "== unit: image builds pull base security fixes past the digest pin (#3923, #3929) =="
for image in monero p2pool xmrig-proxy; do assert_contains "ubuntu image build lists login and passwd to pull the shadow-utils security build past the digest pin (#4828)" "$(cat "$ROOT/build/$image/Dockerfile")" 'login passwd \'; done
for image in monero p2pool xmrig-proxy; do assert_contains "ubuntu image build lists dpkg and perl-base, fixed after the pinned base was built (#5068)" "$(cat "$ROOT/build/$image/Dockerfile")" 'dpkg perl-base \'; done
for alpine_image in build/tor tests/integration/tor-client tests/netwatch; do assert_contains "alpine image build pulls the base's busybox and musl past the digest pin with the openssl libs (#3929, #4676)" "$(cat "$ROOT/$alpine_image/Dockerfile")" 'apk add --no-cache --upgrade busybox busybox-binsh ssl_client libcrypto3 libssl3 musl musl-utils'; done
assert_contains "tor image pins the apk tor package to an explicit version (#4125)" "$(cat "$ROOT/build/tor/Dockerfile")" '"tor=${TOR_VERSION}"'
assert_contains "tor image build fails unless the installed tor reports the pinned version (#4125)" "$(cat "$ROOT/build/tor/Dockerfile")" 'tor --version | grep -F "Tor version ${TOR_VERSION%-r*}."'
assert_contains "tor image names the upstream version floor its build must not go below (#4263)" "$(cat "$ROOT/build/tor/Dockerfile")" 'ARG TOR_MIN_VERSION=0.4.9.17'
assert_contains "tor image build refuses a pin below the floor before apk runs (#4263)" "$(cat "$ROOT/build/tor/Dockerfile")" '"${TOR_VERSION%-r*}" "$TOR_MIN_VERSION" | sort -V'
assert_eq "the pinned tor version satisfies its own floor (#4263)" \
    "$(printf '%s\n%s\n' "$(sed -n 's/^ARG TOR_VERSION=//p' "$ROOT/build/tor/Dockerfile" | head -1 | sed 's/-r[0-9]*$//')" "$(sed -n 's/^ARG TOR_MIN_VERSION=//p' "$ROOT/build/tor/Dockerfile" | head -1)" | sort -V | head -1)" \
    "$(sed -n 's/^ARG TOR_MIN_VERSION=//p' "$ROOT/build/tor/Dockerfile" | head -1)"
assert_contains "tor image creates tor as 100:101 before apk can hand those ids to another package" "$(cat "$ROOT/build/tor/Dockerfile")" $'RUN addgroup -S -g 101 tor \\\n    && adduser -S -D -H -h /var/lib/tor -s /sbin/nologin -u 100 -G tor -g tor tor \\\n    && apk add '
assert_contains "tor image build fails unless tor is 100:101, the owner pithead gives the tor data folder" "$(cat "$ROOT/build/tor/Dockerfile")" '[ "$(id -u tor):$(id -g tor)" = 100:101 ]'
assert_contains "pithead hands the tor data folder to the same 100:101" "$(cat "$ROOT/lib/pithead/29-preserved-state-and-dirs.sh")" 'chown -R 100:101 "$TOR_DATA_DIR"'
assert_contains "netwatch build pulls the base's zlib with the rest (#3929)" "$(cat "$ROOT/tests/netwatch/Dockerfile")" 'musl musl-utils zlib'
for debian_image in dashboard os/rootfs; do assert_contains "debian image build lists zlib1g to pull its security build (#3923)" "$(cat "$ROOT/$debian_image/Dockerfile")" 'zlib1g'; done
for glibc_image in dashboard build/monero build/p2pool build/xmrig-proxy os/rootfs; do
    assert_contains "glibc image build lists libc-bin to pull its security build past the digest pin" "$(cat "$ROOT/$glibc_image/Dockerfile")" 'libc-bin'
    assert_contains "glibc image build lists libc6 to pull its security build past the digest pin" "$(cat "$ROOT/$glibc_image/Dockerfile")" 'libc6'
done
echo "== unit: patch-coverage overlap self-test (#1000) =="
bash "$ROOT/scripts/lint/patch-coverage.sh" --self-test >/dev/null 2>&1
assert_rc "patch-coverage wrapper self-test passes" "$?" "0"

echo "== unit: shipped-image sweep report self-test (#1313) =="
# The weekly sweep of the PUBLISHED images renders its tracking-issue body with this script, and
# its whole job is refusing to call an image clean when it was never scanned. Every refusal —
# a missing leg, an unparseable report, an artifact that is a tag rather than a digest — is
# driven through fixtures here, with no network, no docker and no gh.
bash "$ROOT/scripts/watch/shipped-image-sweep-report.sh" --self-test >/dev/null 2>&1
assert_rc "shipped-image sweep report self-test passes" "$?" "0"

echo "== unit: #1059 watch-report discrimination =="
# The restore leg's config.json watcher reports on PASSING runs, so its SILENCE is the load-bearing
# output — and five ways of collecting no evidence (guest unreadable, watcher never started,
# watcher killed mid-window, watch window expired) must not print what a genuinely clean window
# prints. Its --self-test drives all six outcomes, asserts each on the one sentence only it writes
# AND on the absence of the others, and runs the shipped watcher body for real against a sandbox
# file so the watcher and the report are proven against each other rather than each against an
# assumption. Lives in tests/os/ (appliance lane); driven here because tier 1 is the lowest tier
# that proves it and it needs no KVM.
bash "$ROOT/tests/os/failure-evidence.sh" --self-test >/dev/null 2>&1
assert_rc "#1059 watch-report self-test passes" "$?" "0"

# The #2043 dump: five legs report a zero-container stack and none of them captured anything,
# so the probe SET is the part that must not rot. Same reasoning as above — no KVM needed.
bash "$ROOT/tests/os/zero-container-evidence.sh" --self-test >/dev/null 2>&1
assert_rc "#2043 zero-container evidence self-test passes" "$?" "0"

echo "== unit: #2871 serial verdict self-test =="
bash "$ROOT/tests/os/selftest-serial-has.sh" >/dev/null 2>&1
assert_rc "#2871 serial match survives a large log under pipefail" "$?" "0"
echo "== unit: #3049 floor-fallback staging self-test =="
bash "$ROOT/tests/os/selftest-floor-staging.sh" >/dev/null 2>&1
assert_rc "#3049 failed bundle staging never invokes os-update; success still does" "$?" "0"
echo "== unit: #3299 floor-fallback host-cleanup self-test =="
bash "$ROOT/tests/os/selftest-floor-cleanup.sh" >/dev/null 2>&1
assert_rc "#3299 floor-fallback leg leaves no bundle, build log or rootfs tag on the host" "$?" "0"
echo "== unit: #1676 version-aging helper self-test =="
# tests/os/run.sh's leg 4 must make the guest claim a version OLDER than the bundle it is about to
# install, and every minor release-prep tip is x.y.0 — the shape the helper used to refuse, which
# reddened the release gate with seven reds for one cause. Its --self-test drives the three
# step-down shapes, the one version with nothing below it, and the malformed inputs it must refuse,
# each aged value checked against an independent ordering. Lives in tests/os/ (appliance lane);
# driven here because tier 1 is the lowest tier that proves it and it needs no KVM.
bash "$ROOT/tests/os/aged-version.sh" --self-test >/dev/null 2>&1
assert_rc "#1676 aged-version self-test passes" "$?" "0"
echo "== unit: #1936 wizard-state-poll self-test =="
bash "$ROOT/tests/os/provision-browser-submit.sh" --self-test >/dev/null 2>&1
assert_rc "#1936 wizard-state-poll self-test passes" "$?" "0"
bash "$ROOT/tests/os/selftest-control-admission.sh" >/dev/null 2>&1
assert_rc "control POST admission distinguishes connection refusal from a lost reply" "$?" "0"
bash "$ROOT/tests/os/selftest-run-modules.sh" >/dev/null
assert_rc "the OS runner module and control lifecycle guard self-test passes" "$?" "0"
bash "$ROOT/tests/os/selftest-install-rig.sh" >/dev/null
assert_rc "internal-disk rig lifecycle and verdict self-test passes" "$?" "0"
bash "$ROOT/tests/os/selftest-install-rig-dispatch.sh" >/dev/null
assert_rc "rig install dispatch preserves card-before-erase and bare keep" "$?" "0"
bash "$ROOT/tests/os/selftest-restore-p2pool-startup.sh" >/dev/null 2>&1
assert_rc "restore startup rejects P2Pool crashes across its bounded window" "$?" "0"
env -u TMPDIR -u RUNNER_TEMP bash "$ROOT/tests/os/selftest-tor-heal.sh" >/dev/null
assert_rc "Tor heal guest and offline-image harness controls pass" "$?" "0"
bash "$ROOT/tests/os/appliance-hostname-leg.sh" --self-test >/dev/null 2>&1
assert_rc "#1966 appliance hostname verdict self-test passes" "$?" "0"
bash "$ROOT/tests/os/appliance-diagnostics-leg.sh" --self-test >/dev/null 2>&1
assert_rc "#1966 appliance diagnostics verdict self-test passes" "$?" "0"
# #2059: drives what keeps the Tor-egress backstop REACHABLE past a provision abort. Why: the leg file.
bash "$ROOT/tests/os/appliance-egress-leg.sh" --self-test >/dev/null 2>&1
assert_rc "#2059 appliance Tor-egress backstop self-test passes" "$?" "0"
# #2219: drives the control-runner recovery leg's assertion logic against a fully stubbed guest —
# a runner that never retries must be caught, and the recovered path must report cleanly. Lives in
# tests/os/ (appliance lane); driven here because tier 1 is the lowest tier that proves it and it
# needs no KVM (the retry itself is only provable on a real systemd, in the tier4-kvm leg).
bash "$ROOT/tests/os/control-runner-recovery-leg.sh" --self-test >/dev/null 2>&1
assert_rc "#2219 control-runner recovery leg self-test passes" "$?" "0"
bash -c 'PITHEAD_OS_VM_DESTROY_SELF_TEST=1 exec bash "$1"' _ "$ROOT/tests/os/kvm-preflight.sh"
assert_rc "the OS battery refuses a VM that survives teardown" "$?" "0"

echo "== unit: tor healthcheck command-dependency self-test (#1372) =="
# #1372: run the Tor healthcheck on exactly the commands its image ships.
# Its self-test drops each command, so a leaking PATH cannot pass it.
bash "$ROOT/build/tor/healthcheck-selftest.sh" --self-test >/dev/null 2>&1
assert_rc "tor healthcheck runs on the commands its own image ships (#1372)" "$?" "0"

echo "== unit: wait_while_alive polls on liveness, not a tick count (#1495) =="
# The #1342 fixed tick budget gives up on a delayed live holder; liveness polling does not.
whwa_flag="$SANDBOX/whwa-ready"
whwa_ready() { [ -e "$whwa_flag" ]; }
whwa_old_wait() { # <pid> <check-fn> <ticks> -- the fixed-budget shape #1495 removed
    local i=0
    while [ "$i" -lt "$3" ]; do
        "$2" && return 0
        sleep 0.05
        i=$((i + 1))
    done
    return 1
}
rm -f "$whwa_flag"
(
    sleep 0.4
    : >"$whwa_flag"
    sleep 2
) &
whwa_pid=$!
whwa_old_wait "$whwa_pid" whwa_ready 4 # ~0.2s budget: exhausts before the 0.4s delay lands
assert_rc "the fixed-budget shape this replaced gives up on a delayed-but-live holder" "$?" "1"
wait_while_alive "$whwa_pid" whwa_ready
assert_rc "wait_while_alive rides out the same delay because the holder is still alive" "$?" "0"
kill "$whwa_pid" 2>/dev/null
wait "$whwa_pid" 2>/dev/null

# A holder that exits without satisfying CHECK must be reported as gone immediately.
rm -f "$whwa_flag" # the first case's holder left this behind; a stale flag would satisfy CHECK for free
whwa_start="$SECONDS"
(exit 1) &
whwa_pid=$!
wait_while_alive "$whwa_pid" whwa_ready
assert_rc "gives up the moment a holder that never checks in has already died" "$?" "1"
assert_rc "and does so in under a second, not a fixed wait" \
    "$([ "$((SECONDS - whwa_start))" -lt 2 ] && echo 0 || echo 1)" "0"
# Force the holder to succeed and exit after CHECK returns false, before liveness is read.
whwa_go="$SANDBOX/whwa-go"
rm -f "$whwa_flag" "$whwa_go"
whwa_succeeds_on_exit() {
    [ -e "$whwa_flag" ] && return 0
    : >"$whwa_go"
    wait "$whwa_pid"
    return 1
}
(
    while [ ! -e "$whwa_go" ]; do sleep 0.01; done
    : >"$whwa_flag"
) &
whwa_pid=$!
wait_while_alive "$whwa_pid" whwa_succeeds_on_exit
assert_rc "wait_while_alive rechecks a holder that succeeded as it exited" "$?" "0"
unset -f whwa_ready whwa_old_wait whwa_succeeds_on_exit
rm -f "$whwa_flag" "$whwa_go"

echo "== unit: every run.sh fragment refuses a direct run (#1657) =="
# A direct fragment run can exit 0 after missing assertion primitives and can write fixtures.
# Enumerate all fragments so new ones cannot evade the guard. STACK_SUITE remains unexported:
# exporting it would disarm every child-bash refusal.
frag_probe="$SANDBOX/fragment-refusal"
mkdir -p "$frag_probe"
frag_bad=""
while IFS= read -r frag; do
    frag_out=$(cd "$frag_probe" && bash "$frag" 2>&1) &&
        frag_bad="$frag_bad $(basename "$frag"):exited-0"
    case "$frag_out" in
    *"tests/stack/run.sh"*) ;;
    *) frag_bad="$frag_bad $(basename "$frag"):refusal-does-not-name-run.sh" ;;
    esac
done < <(find "$ROOT/tests/stack" -type f -name 'test-*.sh' | sort)
assert_eq "every tests/stack test fragment refuses a direct run, naming run.sh" "$frag_bad" ""
# The row above asserts the exit status; this one asserts the consequence that status exists to
# prevent. They are not the same arm: a guard moved below a fixture-building line would still
# refuse, and only this row would notice the files it wrote on the way there.
assert_eq "no fragment writes into the caller's directory before refusing" "$(ls -A "$frag_probe")" ""

echo "== unit: verdict-line determinism — no random/measured value in a PASS line (#1325) =="
# The domain-split multiset proof diffs the sorted verdict lines of two suite runs to show a move
# changed nothing; that proof only holds if a PASSING line reads the same every run. Two did not:
# the ssh-host-keys PASS line embedded ssh-keygen's own random ed25519 fingerprint, and the
# load_baked_images heartbeat PASS line embedded a $(date +%s) measurement (seen as (1s) vs (2s)
# across two runs, same PASS both times). Each domain file runs for real below — a fresh key, a
# fresh timing — and the captured PASS text is asserted to carry neither value. The capture keeps
# only the ✓ line, and the arming row before each check asserts it is there: an empty capture (a
# domain that died before its PASS line, a renamed label, a FAIL on that row) contains neither
# value either, and would read as clean without it.
vd_id_out=$(bash -c 'set -uo pipefail; source "'"$HERE"'/lib.sh" >/dev/null 2>&1; source "'"$HERE"'/appliance/test-appliance-identity-boot.sh" 2>&1' | grep "✓.*loadable ed25519 key" | head -1)
assert_contains "the ed25519-key PASS line was captured at all (arming)" "$vd_id_out" "the generated key is a loadable ed25519 key"
assert_not_contains "the ed25519-key PASS line carries no fingerprint bytes" "$vd_id_out" "SHA256:"

vd_hb_out=$(bash -c 'set -uo pipefail; source "'"$HERE"'/lib.sh" >/dev/null 2>&1; source "'"$HERE"'/appliance/test-appliance-boot.sh" 2>&1' | grep "✓.*does not wait on the heartbeat interval")
assert_contains "the heartbeat PASS line was captured at all (arming)" "$vd_hb_out" "a fast load does not wait on the heartbeat interval"
case "$vd_hb_out" in
*[0-9]s\)*) bad "the heartbeat PASS line carries no measured elapsed value" "$vd_hb_out" ;;
*) ok "the heartbeat PASS line carries no measured elapsed value" ;;
esac
unset vd_id_out vd_hb_out

echo "== unit: scheduled-run watch self-test (#1377, #1418) =="
# The Monday CVE sweep's reader. Its red path CANNOT be exercised live — staging it would mean
# making the default branch's CI genuinely fail — so the fixtures here are the only place the
# failure branch runs at all. They also pin the distinction the watcher exists for: a sweep that
# FAILED is reported and exits 0 (a finding), while a sweep it could not read exits 1 (UNCHECKED).
bash "$ROOT/scripts/watch/scheduled-run-watch.sh" --self-test >/dev/null 2>&1
assert_rc "scheduled-run watch self-test passes" "$?" "0"
# shellcheck source=tests/stack/lib/verdict-label-determinism.sh
source "$HERE/lib/verdict-label-determinism.sh"

# The soak's canned readings and stubbed driver are pure shell; no SSH or containers run here.
bash "$ROOT/tests/os/soak-probe.sh" --self-test >"$SANDBOX/soak-selftest.log" 2>&1
assert_rc "soak probe selftest passes" "$?" "0"
