#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/chain-keep.sh
source "$HERE/../lib/chain-keep.sh"

quote_free_dir() {
    local d
    d="$(mktemp -d)" || return 1
    case "$d" in *"'"*)
        rmdir "$d"
        d="$(mktemp -d /tmp/chain-read.XXXXXX)" || return 1
        ;;
    esac
    printf '%s\n' "$d"
}

echo "== chain-safe read lease =="
before=$'monerod m1 T1 sha256:m\ntari t1 T1 sha256:t\ntor o1 T1 sha256:o'
E2E_DIR=/e2e RESTORE_DIR=/base CHAIN_BEFORE="$before" CHAIN_SERVICES='monerod tari'
chain_snapshot() { printf '%s\n' "${NOW:-$before}"; }
chain_fingerprint() { [ "$1:$2" = "/e2e:${CHANGED:-none}" ] && echo 'config=changed files=f' || echo 'config=c files=f'; }
chain_image_of() { case "$2" in monerod) echo sha256:m ;; tari) echo sha256:t ;; tor) echo sha256:o ;; esac }
chain_baseline_current() { echo yes; }
warn() { :; }

chain_read_unchanged
assert_rc "unchanged nodes and Tor pass the late check" "$?" 0
CHANGED=tari chain_read_unchanged
assert_rc "changed Tari definition refuses the late operation" "$?" 1
CHANGED=tor chain_read_unchanged
assert_rc "changed Tor definition refuses the late operation" "$?" 1
NOW=$'monerod m1 T2 sha256:m\ntari t1 T1 sha256:t\ntor o1 T1 sha256:o' chain_read_unchanged
assert_rc "restarted monerod refuses restore" "$?" 1
NOW=$'monerod m1 T2 sha256:m\ntari t1 T1 sha256:t\ntor o1 T1 sha256:o' chain_read_restore_prepare
assert_rc "late restart refuses restore before upgrade" "$?" 1
chain_read_restore_prepare
assert_rc "unchanged restore preparation succeeds" "$?" 0

CI_CHAIN_SAFE_READ=1
commands="$(mktemp)"
trap 'rm -f "$commands"' EXIT
on_bench() { printf '%s\n' "$1" >>"$commands"; }
chain_read_unchanged() { [ "${LATE_OK:-yes}" = yes ]; }
deploy_keeping_chain
assert_rc "read guarded deploy succeeds when unchanged" "$?" 0
assert_contains "upgrade holds both nodes and Tor" "$(cat "$commands")" "CI_CHAIN_SAFE_READ=1 PITHEAD_KEEP_RUNNING='monerod tari tor' ./pithead upgrade"
assert_eq "no second up under a read lease" "$(grep -c './pithead up$' "$commands")" 0
: >"$commands"
LATE_OK=no deploy_keeping_chain
assert_rc "late difference fails before a second up" "$?" 1
assert_eq "late difference does not recreate" "$(grep -c './pithead up$' "$commands")" 0

(
    # shellcheck source=lib/pithead/32-onion-provisioning.sh
    source "$HERE/../../../lib/pithead/32-onion-provisioning.sh"
    error() { exit 1; }
    compose_up() { echo touched >>"$commands"; }
    MONERO_MODE=local MONERO_ONION=placeholder TARI_MODE=remote TARI_ONION=placeholder
    PITHEAD_KEEP_RUNNING='monerod tari tor'
    provision_node_onions
)
assert_rc "read guarded upgrade refuses missing onion before Tor up" "$?" 1
assert_eq "onion refusal leaves Tor alone" "$(grep -c touched "$commands")" 0

(
    source "$HERE/../../../lib/pithead/01-lifecycle.sh"
    PITHEAD_KEEP_RUNNING='monerod tari tor' CI_CHAIN_SAFE_READ=1
    docker() { printf '%s\n' dashboard tor tari; }
    container_is_running() { return 0; }
    warn() { :; }
    remove_deactivated_profile_containers() { echo touched >>"$commands"; }
    compose_up() { echo touched >>"$commands"; }
    compose_up_checked -d
)
assert_rc "inactive held node refuses before profile removal" "$?" 1
assert_eq "inactive node refusal touches no container" "$(grep -c touched "$commands")" 0
(
    source "$HERE/../../../lib/pithead/01-lifecycle.sh"
    PITHEAD_KEEP_RUNNING='monerod tari tor' CI_CHAIN_SAFE_READ=0
    docker() { printf '%s\n' dashboard tor tari; }
    container_is_running() { return 0; }
    resolve_pull_policy() { echo never; }
    log() { :; }
    remove_deactivated_profile_containers() { echo touched >>"$commands"; }
    compose_up() { echo touched >>"$commands"; }
    compose_up_checked -d
)
assert_rc "write path still reconciles inactive profile" "$?" 0
assert_eq "write path reaches normal remove and up" "$(grep -c touched "$commands")" 2
: >"$commands"

main_source="$(sed -n '/^main() {$/,/^}$/p' "$HERE/../e2e.sh")"
(
    eval "$main_source"
    # shellcheck disable=SC2034
    MODE=chain-safe CI_CHAIN_SAFE_READ=1 KEEP=0 BRANCH=test BENCH_HOST=test E2E_DIR=/e2e
    log() { :; }
    ok() { :; }
    preflight() { :; }
    provision() { :; }
    backup_stack() { echo backup >>"$commands"; }
    wallet_fixture_capture() { :; }
    borrow_miner() { :; }
    deploy_branch() { :; }
    run_harness() { :; }
    main
)
assert_rc "read guarded main completes without a stopping backup" "$?" 0
assert_eq "read guarded main never invokes backup" "$(grep -c backup "$commands")" 0

restore_source="$(sed -n '/^restore_all() {$/,/^}$/p' "$HERE/../e2e.sh")"
: >"$commands"
(
    eval "$restore_source"
    # shellcheck disable=SC2034
    MODE=chain-safe CI_CHAIN_SAFE_READ=1 RESTORED=0 KEEP=0 MINER_CFG_BACKUP=''
    # shellcheck disable=SC2034
    RESTORE_DIR=/base BENCH_HOST=test SAFETY_ARCHIVE=''
    drain_harness_or_refuse() { :; }
    step() { :; }
    wallet_fixture_restore() { :; }
    parent_lock_checkpoint() { :; }
    parent_lock_miner_restore() { :; }
    log() { :; }
    chain_read_unchanged() { return 1; }
    on_bench() { printf '%s\n' "$1" >>"$commands"; }
    restore_all
)
assert_rc "late difference exits the real restore trap" "$?" 1
assert_eq "late difference invokes no restore command" "$(grep -c "cd '/base'" "$commands")" 0

: >"$commands"
(
    eval "$restore_source"
    # shellcheck disable=SC2034
    MODE=chain-safe CI_CHAIN_SAFE_READ=1 RESTORED=0 KEEP=0 MINER_CFG_BACKUP=''
    # shellcheck disable=SC2034
    RESTORE_DIR=/base BENCH_HOST=test SAFETY_ARCHIVE=''
    drain_harness_or_refuse() { :; }
    step() { :; }
    CHAIN_READ_UPGRADED=1
    wallet_fixture_restore() { echo wallet >>"$commands"; }
    parent_lock_checkpoint() { :; }
    parent_lock_miner_restore() { :; }
    log() { :; }
    chain_read_unchanged() { return 1; }
    on_bench() { printf '%s\n' "$1" >>"$commands"; }
    restore_all
)
assert_eq "the refused restore still restores the wallet fixture" "$(grep -c wallet "$commands")" "1"
assert_eq "the refused restore runs no stack command" "$(grep -c "cd '/base'" "$commands")" "0"

: >"$commands"
(
    eval "$restore_source"
    # shellcheck disable=SC2034
    MODE=chain-safe CI_CHAIN_SAFE_READ=1 RESTORED=0 KEEP=0 MINER_CFG_BACKUP=''
    # shellcheck disable=SC2034
    RESTORE_DIR=/base BENCH_HOST=test SAFETY_ARCHIVE='' RESTORE_PROOF_FAILED=0
    drain_harness_or_refuse() { :; }
    step() { :; }
    warn() { :; }
    log() { :; }
    parent_lock_checkpoint() { :; }
    parent_lock_miner_restore() { :; }
    chain_restore_prepare() { :; }
    control_units_verdict() { echo on-target; }
    wallet_fixture_restore() { :; }
    on_bench() { case "$1" in *"./pithead upgrade; }"*) echo restore >>"$commands" ;; esac }
    recreate_test_checkout_containers() { echo cleanup >>"$commands"; }
    chain_read_restore_proof() { echo identities >>"$commands"; }
    wait_synced() { return 1; }
    verify_restore_proof() { :; }
    wallet_fixture_verify() { :; }
    cleanup_rotate_onion_fixture() { exit 0; }
    restore_all
)
assert_eq "the read-lease restore checks all three identities after the checkout cleanup" \
    "$(tr '\n' ' ' <"$commands")" "restore cleanup identities "

echo "== the read lease refuses a checkout cleanup that would recreate a held service =="
cleanup_run() {
    (
        # shellcheck source=tests/integration/lib/restore-proof.sh
        source "$HERE/../lib/restore-proof.sh"
        clean="$(quote_free_dir)"
        trap 'rm -rf "$clean"' EXIT
        mkdir -p "$clean/bin" "$clean/base"
        printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in' \
            '"ps -aq") printf "%s\n" tor-cid gone-cid ;;' \
            '"inspect --format") [ "${*: -1}" = tor-cid ] && echo "tor|$E2E_DIR" || echo "gone|$E2E_DIR" ;;' \
            '"compose config") printf "%s\n" tor monerod tari ;;' \
            '*) echo "$*" >>"$CLEAN_LOG" ;;' 'esac' >"$clean/bin/docker"
        chmod +x "$clean/bin/docker"
        export CLEAN_LOG="$clean/log" PATH="$clean/bin:$PATH"
        # shellcheck disable=SC2034
        CI_CHAIN_SAFE_READ="$1" RESTORE_DIR="$clean/base" E2E_DIR=/srv/e2e CHAIN_SERVICES='monerod tari'
        on_bench() { bash -c "$1"; }
        recreate_test_checkout_containers >/dev/null 2>&1
        echo "rc=$? $(tr '\n' ' ' 2>/dev/null <"$CLEAN_LOG")"
    )
}
assert_eq "a held Tor carrying the test checkout's label is refused before any removal" "$(cleanup_run 1)" "rc=1 "
assert_eq "without the lease the cleanup still removes and recreates from the baseline" \
    "$(cleanup_run 0)" "rc=0 rm -f gone-cid compose up -d --no-deps --force-recreate tor "

echo "== the read lease over real fingerprints: provision leaves the e2e checkout unrendered =="
fp_counts="$(mktemp)"
(
    read_work="$(quote_free_dir)"
    trap 'chmod -R u+rwX "$read_work" 2>/dev/null; rm -rf "$read_work"' EXIT
    mkdir -p "$read_work/bin"
    cat >"$read_work/bin/docker" <<'RSTUB'
#!/usr/bin/env bash
svc=""
for a in "$@"; do case "$a" in label=com.docker.compose.service=*) svc="${a#*=}" ;; esac; done
case "$1 $2" in
"compose config")
    [ "${3:-}" != --hash ] || { echo "$4 h-${STACK_VERSION:-unset}"; exit 0; }
    [ -f compose.json ] || exit 1
    cat compose.json ;;
"image inspect")
    case "${*: -1}" in
    reg/m:dev) echo sha-m ;; reg/t:tag) echo sha-t ;; reg/o:dev) echo sha-o ;; *) exit 1 ;; esac ;;
"ps -q")
    [ -n "$svc" ] || exit 0
    late=""
    [ "$svc" = tari ] && [ -e "${READ_LATE:-/nonexistent}" ] && late=2
    printf '%s-cid%s\n' "$svc" "$late" ;;
"inspect --format")
    case "$3" in
    *config-hash*) echo "h-dev" ;;
    *StartedAt*)
        s="${3%% *}"
        late=""
        [ "$s" = tari ] && [ -e "${READ_LATE:-/nonexistent}" ] && late=2
        printf '%s %s-cid%s %s %s\n' "$s" "$s" "$late" "$RS_START" "$(eval echo "\"\$RS_IMG_$s\"")" ;;
    *) exit 1 ;;
    esac ;;
*) exit 1 ;;
esac
RSTUB
    chmod +x "$read_work/bin/docker"
    export READ_LATE="$read_work/late" RS_START=2026-01-01T00:00:00Z RS_IMG_monerod=sha-m RS_IMG_tari=sha-t RS_IMG_tor=sha-o

    rs_checkout() {
        mkdir -p "$1/build/tari" "$1/build/monero" "$1/build/tor" "$1/dashboard"
        : >"$1/dashboard/Dockerfile"
        printf 'template\n' >"$1/build/monero/bitmonero.conf.template"
        printf 'torrc\n' >"$1/build/tor/torrc"
        printf 'tmpl %s\n' "$3" >"$1/build/tari/config.toml.template"
        [ "$2" = yes ] && printf '%s\n' "$3" >"$1/build/tari/config.toml"
        jq -n --arg d "$1" '{name: "pithead", services: {
          monerod: {image: "reg/m:dev", networks: {mining_net: {}},
            volumes: [{type: "bind", source: ($d + "/build/monero/bitmonero.conf.template"),
              target: "/home/ubuntu/bitmonero.conf.template", read_only: true}]},
          tari: {image: "reg/t:tag", networks: {mining_net: {}},
            volumes: [{type: "bind", source: ($d + "/build/tari"), target: "/var/tari/config"}]},
          tor: {image: "reg/o:dev", networks: {mining_net: {}},
            volumes: [{type: "bind", source: ($d + "/build/tor"), target: "/etc/tor"}]}},
          networks: {mining_net: {name: "mining_net", ipam: {}}}}' >"$1/compose.json"
    }
    rs_deploy() {
        rm -rf "$read_work/base" "$read_work/e2e"
        rm -f "$read_work/late" "$read_work/cmds"
        rs_checkout "$read_work/base" yes "$2"
        rs_checkout "$read_work/e2e" no "$3"
        : >"$read_work/cmds"
        [ -n "$1" ] && : >"$read_work/e2e/$1"
        printf '#!/usr/bin/env bash\ncase "$*" in *upgrade*)\n  [ -f ./make-late ] && touch "$READ_LATE"\n  [ -f build/tari/config.toml ] || sed "s/^tmpl //" build/tari/config.toml.template >build/tari/config.toml ;;\nesac\n' \
            >"$read_work/e2e/pithead"
        chmod +x "$read_work/e2e/pithead"
        (
            # shellcheck disable=SC2034
            PATH="$read_work/bin:$PATH" E2E_DIR="$read_work/e2e" RESTORE_DIR="$read_work/base"
            CI_CHAIN_SAFE_READ=1 MODE=chain-safe CHAIN_KEPT="" CHAIN_BEFORE="" read_work="$read_work"
            export read_work
            on_bench() {
                printf '%s\n' "$1" >>"$read_work/cmds"
                bash -c "$1"
            }
            # shellcheck source=tests/integration/lib/chain-keep.sh
            source "$HERE/../lib/chain-keep.sh"
            deploy_keeping_chain
            echo "rc=$?"
            cat "$read_work/cmds"
            echo "KEPT=$CHAIN_KEPT"
            echo "secondups=$(grep -c './pithead up$' "$read_work/cmds" || true)"
            echo "rendered=$([ -f "$read_work/e2e/build/tari/config.toml" ] && echo yes || echo no)"
        )
    }
    out="$(rs_deploy "" v1 v1)"
    assert_contains "an unrendered e2e checkout deploys once the held upgrade renders it" "$out" "rc=0"
    assert_eq "one held upgrade runs" "$(printf '%s\n' "$out" | grep -c "CI_CHAIN_SAFE_READ=1 PITHEAD_KEEP_RUNNING='monerod tari tor' ./pithead upgrade")" "1"
    assert_eq "both chain nodes kept" "$(printf '%s\n' "$out" | sed -n 's/^KEPT=//p')" "monerod tari"
    assert_eq "the held upgrade rendered the checkout" "$(printf '%s\n' "$out" | sed -n 's/^rendered=//p')" "yes"
    out="$(rs_deploy "" v1 v2)"
    assert_contains "a branch that edits a rendered mounted file is refused after the render" "$out" "rc=1"
    assert_eq "the refusal recreates nothing" "$(printf '%s\n' "$out" | sed -n 's/^secondups=//p')" "0"
    assert_eq "the refusal keeps nothing" "$(printf '%s\n' "$out" | sed -n 's/^KEPT=//p')" ""
    out="$(rs_deploy make-late v1 v1)"
    assert_contains "a node restarted during the held upgrade is refused late" "$out" "rc=1"
    printf '%s %s\n' "$IT_PASS" "$IT_FAIL" >"$fp_counts"
)
read -r IT_PASS IT_FAIL <"$fp_counts"
rm -f "$fp_counts"

printf 'chain read self-test: %s passed, %s failed\n' "$IT_PASS" "$IT_FAIL"
[ "$IT_FAIL" -eq 0 ]
