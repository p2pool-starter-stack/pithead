#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1 SCRIPT_DIR="$HERE"
source "$HERE/lib/recovery-invariants.sh"
head_sha=$(printf '%040d' 1)
snapshot=$(
    cat <<JSON
B|candidate|$head_sha
A_OK=1
A_TRY=0
B_OK=1
B_TRY=0
ORDER=B A
{"booted":"B","boot_primary":"rootfs.1","slots":[{"rootfs.0":{"boot_status":"good"}},{"rootfs.1":{"boot_status":"good"}}]}
JSON
)
recovery_slot_matches "$snapshot" B candidate "$head_sha"
for change in 'B|candidate|/B|previous|' 'A_OK=1/A_OK=0' 'A_TRY=0/A_TRY=1' 'B_OK=1/B_OK=0' 'B_TRY=0/B_TRY=1' 'ORDER=B A/ORDER=A B' 'rootfs.1/rootfs.0' 'good/bad'; do
    mutant=${snapshot/"${change%%/*}"/"${change#*/}"}
    if recovery_slot_matches "$mutant" B candidate "$head_sha"; then
        printf 'FAIL: slot invariant accepted %s\n' "$change" >&2
        exit 1
    fi
done
if recovery_slot_matches "$snapshot" B candidate "$(printf '%040d' 2)"; then exit 1; fi
if recovery_slot_matches '' B candidate "$head_sha"; then exit 1; fi
unmarked=${snapshot/B|candidate|/B||}
recovery_slot_matches "$unmarked" B '' "$head_sha"
if recovery_slot_matches "$unmarked" B '' "$(printf '%040d' 2)"; then exit 1; fi
if recovery_slot_matches "${snapshot%%\{*}{invalid}" B candidate "$head_sha"; then exit 1; fi
a=$(printf '%064d' 1) b=$(printf '%064d' 2) c=$(printf '%064d' 3)
recovery_ids_disjoint "$a" "$b"
recovery_ids_disjoint "$a" ''
if recovery_ids_disjoint "$a" "$a"; then exit 1; fi
if recovery_ids_disjoint "$a" "$b"$'\n'"$a"; then exit 1; fi
if recovery_ids_disjoint '' "$b"; then exit 1; fi
if recovery_ids_disjoint error "$b"; then exit 1; fi
if recovery_ids_disjoint "$a" error; then exit 1; fi
recovery_ids_disjoint "$a"$'\n'"$b" "$c"
(
    _ssh() { bash -c "podman() { case \" \$* \" in *' -a '*) printf '%s\\n' $a $b ;; *) printf '%s\\n' $a ;; esac; }; $1"; }
    census=$(_recovery_project_ids)
    if recovery_ids_disjoint "$b" "$census"; then
        echo 'FAIL: a retained stopped container passed the census' >&2
        exit 1
    fi
    _ssh() { return 125; }
    if _recovery_project_ids >/dev/null; then exit 1; fi
)
for census in retained-once unreadable-once; do
    (
        polls=0 passes=0 failures=0
        counter=$(mktemp)
        trap 'rm -f "$counter"' EXIT
        ok() { passes=$((passes + 1)); }
        bad() { failures=$((failures + 1)); }
        sleep() { SECONDS=$((SECONDS + $1)); }
        _recovery_project_ids() {
            printf x >>"$counter"
            polls=$(wc -c <"$counter")
            if [ "$polls" -eq 1 ]; then
                [ "$census" = retained-once ] || return 125
                printf '%s' "$a"
            fi
        }
        if [ "$census" = retained-once ]; then
            if _recovery_post_op fixture "$a" 2>/dev/null; then
                echo 'FAIL: a survivor that later cleared passed' >&2
                exit 1
            fi
            [ "$passes:$failures" = 0:1 ]
        else
            _recovery_post_op fixture "$a"
            [ "$passes:$failures" = 1:0 ]
        fi
    )
done
identity=$(printf '%064d\n%064d' 1 2)
recovery_identity_matches "$identity" "$identity"
if recovery_identity_matches "$identity" "$(printf '%064d\n%064d' 1 3)"; then exit 1; fi
if recovery_identity_matches '' ''; then exit 1; fi
if recovery_identity_matches invalid invalid; then exit 1; fi
if recovery_identity_matches "$a" "$a"; then exit 1; fi
(
    identity_dir=$(mktemp -d)
    trap 'rm -rf "$identity_dir"' EXIT
    mkdir -p "$identity_dir/tor/monero"
    printf fixture-machine >"$identity_dir/machine-id"
    for name in hostname hs_ed25519_public_key hs_ed25519_secret_key; do
        printf fixture >"$identity_dir/tor/monero/$name"
    done
    _ssh() {
        local command="$1"
        command=${command//\/etc\/machine-id/$identity_dir/machine-id}
        command=${command//\/var\/lib\/tor/$identity_dir/tor}
        command=${command/podman exec tor sh -c/bash -c}
        bash -c "$command"
    }
    original=$(_recovery_identity)
    recovery_identity_matches "$original" "$original"
    for file in machine-id tor/monero/hostname tor/monero/hs_ed25519_public_key tor/monero/hs_ed25519_secret_key; do
        printf changed >>"$identity_dir/$file"
        if recovery_identity_matches "$original" "$(_recovery_identity)"; then exit 1; fi
        original=$(_recovery_identity)
    done
    rm "$identity_dir/tor/monero/hs_ed25519_secret_key"
    if _recovery_identity >/dev/null 2>&1; then exit 1; fi
)
for fault in none reboot-1 reboot-2 commit-1 commit-2; do
    (
        RECOVERY_HEAD=$head_sha
        reboots=0 commits=0 passes=0 failures=0
        _reboot_wait() {
            reboots=$((reboots + 1))
            [ "$fault" != "reboot-$reboots" ]
        }
        _recovery_wait_slot() {
            commits=$((commits + 1))
            [ "$fault" != "commit-$commits" ]
        }
        ok() { passes=$((passes + 1)); }
        bad() { failures=$((failures + 1)); }
        if [ "$fault" = none ]; then
            _slot_invariant_reboot fixture
            [ "$reboots,$commits,$passes,$failures" = 2,2,1,0 ]
        else
            if _slot_invariant_reboot fixture; then exit 1; fi
            [ "$passes:$failures" = 0:1 ]
        fi
    )
done
(
    root=$(mktemp -d)
    trap 'rm -rf "$root"' EXIT
    source "$HERE/phases/recovery.sh"
    mkdir -p "$root/etc/rauc" "$root/usr/lib/systemd/system"
    printf 'release-cert\n' >"$root/etc/rauc/keyring.pem"
    printf 'test-cert\n' >"$root/cert"
    printf 'test-key\n' >"$root/key"
    if recovery_patch_root "$root" "$root/cert" "$root/key" 2>/dev/null; then exit 1; fi
    : >"$root/usr/lib/systemd/system/ssh.service"
    recovery_patch_root "$root" "$root/cert" "$root/key"
    grep -qx release-cert "$root/etc/rauc/keyring.pem"
    grep -qx test-cert "$root/etc/rauc/keyring.pem"
    cmp -s "$root/key" "$root/root/.ssh/authorized_keys"
    [ -L "$root/etc/systemd/system/multi-user.target.wants/ssh.service" ]
    grep -qx debug "$root/etc/pithead-variant"
)
echo 'recovery invariants: PASS (slot/source/TRY/fallback controls, census controls, two observed reboots)'
