#!/usr/bin/env bash
# Tier-4 appliance harness (#77 phase 2): boot the pithead-os image in KVM and prove EFI boot,
# first-boot wizard, and A/B update properties. It is the os-image sibling of the integration
# harness and needs a Linux host with KVM + libvirt.
#
# Phases:
#   boot    flash the image to a scratch disk, boot it, assert EFI boot + firstboot wizard up
#   update  build a v2 bundle; install, boot the spare, auto-rollback uncommitted, commit, and
#           roll back off a committed version. Also asserts /data grew to the disk (#784), then
#           drives the same A/B cycle through the DASHBOARD OS-update action end-to-end (leg 4):
#           provision, check/download (resume proven), floor + bad-signature refusals, install,
#           the explicit reboot intent, the boot-gated commit, and the persisted verdict.
#   install boot the image as removable media beside a blank disk, run the disk installer, then
#           boot from the target and prove the copied system is COMPLETE (the /var overlay made
#           an incomplete copy easy to produce and invisible to every other phase). Then the
#           reinstall leg: /data must survive a second install over the same disk.
#   provision submit a config through the wizard's real HTTP flow and require the STACK to come
#           up — wizard accepted, setup ran, images pulled and verified, containers running,
#           dashboard served. This is the phase that catches an appliance whose engine cannot
#           actually run the product (it happened: pithead speaks docker, the image had only
#           podman, and every other phase was green). Closes with a power-cut leg (M10, #2067):
#           three cuts against the LIVE provisioned stack, not a bare guest or a clean reboot.
#   rig     answer "RigForge" on the same page and prove the OTHER machine this image installs:
#           mines from the baked binary with no compile and no stack at all, and takes an A/B
#           update — install, uncommitted rollback, self-commit — exactly like a coordinator.
#           A power-cut leg (M13's rig half, #2067) proves the same "returns mining unaided" fact
#           off a real virsh destroy, not just the reboot leg's clean return. Closes with a share
#           leg (#2063): a second, concurrent guest provisioned in remote-node mode (the coordinator
#           #2062's `stack` phase boots), the rig re-pointed at its stratum, and BOTH the rig's own
#           worker and the coordinator's built-in miner showing an accepted share on
#           /api/state — a bench with no reserved node counts it a `missing` leg skip.
#   rigmedia (M14, #1829/#2069) boot the image as removable media, same as install's first leg,
#           beside a blank internal disk that must stay untouched; answer "RigForge" and never
#           install. Mines from the stick, no containers, volatile journald, an unaided reboot
#           returns it mining, and the blank disk is still blank.
#   media   physical-presence config channel (#786 sub-issue D): a removable stick applied at boot
#           shows its exact diff on the console, counts down, applies, and consumes itself; pulling
#           it mid-countdown cancels the change. A minimal stick (#965) changes only what it names;
#           dashboard login, appliance defaults and node credentials survive, old login still works.
#   fault   power cuts mid-write and mid-commit, plus a corrupt bundle. A brick is disqualifying.
#           Closes with a cut mid first-boot image load on a fresh guest (the #1029 class, #2067).
#   reset   config-reset clears config but preserves the chain and onion through reconfiguration;
#           a real A/B update then proves wizard, CLI restore and open-setup reboot recovery;
#           factory-reset's ESP marker then wipes /data and returns a FRESH machine to the wizard;
#           a corrupt /data superblock drives wedged-/data recovery.
#   image-upgrade  signed v1.20.0 -> candidate -> exact rollback on guest-local reflink XFS
#   crossupdate  a provisioned guest booted from a REAL prior build ($PITHEAD_OLD_IMAGE, bench-ci's
#           tier4-kvm options.old_image) upgraded to the candidate built from this commit, so old
#           on-disk state meets new code for real (#2056). Not run by --phase all: it needs
#           $PITHEAD_OLD_IMAGE, which only a job that asked for it carries.
#   stack   the DIY gate (tests/integration/run.sh) against a remote-node guest (#2062, § J):
#           a non-destructive --check, then --lifecycle --fault-injection --hardening
#           --auth-fail-closed on remote-main-secure-tari. A bench with no reserved node is a
#           counted `missing` phase skip; #2443 and #2444 run from neither invocation.
#   all     every phase above except crossupdate, in that order — media, fault and reset included
#           since #1064; rigmedia added since #2069; image-upgrade added for #2057; stack since #2062
#
# A failed assertion is recorded and the run continues, so one bench boot collects the whole
# battery rather than stopping at the first fault; the run exits non-zero if any assertion failed.
# --keep leaves the VM + disks for inspection.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
usage='tests/os/run.sh --image PATH [--keep] [--phase boot|update|install|provision|setup-defaults|rig|rigmedia|rigkeep|media|fault|reset|image-upgrade|crossupdate|realupgrade|realupgrade-main|realupgrade-negctl|stack|tor-heal|tor-heal-exhausted|tor-heal-dropcells|p2pool-heal|monerod-redial|api-poll|monerod-powercut|recovery|power|all]'
# shellcheck source=tests/os/hugepages-boot-verdict.sh
. "$SCRIPT_DIR/hugepages-boot-verdict.sh"
# shellcheck source=tests/os/secure-boot-boot-verdict.sh
. "$SCRIPT_DIR/secure-boot-boot-verdict.sh"
# shellcheck source=tests/os/host-egress-audit-boot-verdict.sh
. "$SCRIPT_DIR/host-egress-audit-boot-verdict.sh"
# shellcheck source=tests/os/host-egress-watchdog-boot-verdict.sh
. "$SCRIPT_DIR/host-egress-watchdog-boot-verdict.sh"
# shellcheck source=tests/os/rig-egress-audit-leg.sh
. "$SCRIPT_DIR/rig-egress-audit-leg.sh"
# shellcheck source=tests/os/failure-evidence.sh
. "$SCRIPT_DIR/failure-evidence.sh"
# shellcheck source=tests/os/staging-failure-evidence.sh
. "$SCRIPT_DIR/staging-failure-evidence.sh"
# shellcheck source=tests/os/tor-health-evidence.sh
. "$SCRIPT_DIR/tor-health-evidence.sh"
# shellcheck source=tests/os/zero-container-evidence.sh
. "$SCRIPT_DIR/zero-container-evidence.sh"
# shellcheck source=tests/os/bundle-build-evidence.sh
. "$SCRIPT_DIR/bundle-build-evidence.sh"
. "$SCRIPT_DIR/package-appliance-verdict.sh"
# shellcheck source=tests/os/kvm-preflight.sh
. "$SCRIPT_DIR/kvm-preflight.sh"
# shellcheck source=tests/os/journal-boot-verdict.sh
. "$SCRIPT_DIR/journal-boot-verdict.sh"
# shellcheck source=tests/os/restore-live-state-verdict.sh
. "$SCRIPT_DIR/restore-live-state-verdict.sh"
# shellcheck source=tests/os/reinstall-prefill-verdict.sh
. "$SCRIPT_DIR/reinstall-prefill-verdict.sh"
# shellcheck source=tests/os/provisioning-settled.sh
. "$SCRIPT_DIR/provisioning-settled.sh"
# shellcheck source=tests/os/data-floor-fallback-leg.sh
. "$SCRIPT_DIR/data-floor-fallback-leg.sh"
# shellcheck source=tests/os/aged-version.sh
. "$SCRIPT_DIR/aged-version.sh"
# shellcheck source=tests/os/rollback-verdict.sh
. "$SCRIPT_DIR/rollback-verdict.sh"
# shellcheck source=tests/os/healthgate-serial-verdict.sh
. "$SCRIPT_DIR/healthgate-serial-verdict.sh"
# shellcheck source=tests/os/require-complete-verdict.sh
. "$SCRIPT_DIR/require-complete-verdict.sh"
# shellcheck source=tests/os/provision-browser-submit.sh
. "$SCRIPT_DIR/provision-browser-submit.sh"
. "$SCRIPT_DIR/image-upgrade-certificate-leg.sh"
# shellcheck source=tests/os/image-upgrade-local-chain-leg.sh
. "$SCRIPT_DIR/image-upgrade-local-chain-leg.sh"
# shellcheck source=tests/os/appliance-hostname-leg.sh
. "$SCRIPT_DIR/appliance-hostname-leg.sh"
# shellcheck source=tests/os/appliance-diagnostics-leg.sh
. "$SCRIPT_DIR/appliance-diagnostics-leg.sh"
# shellcheck source=tests/os/appliance-recovery-bundle-leg.sh
. "$SCRIPT_DIR/appliance-recovery-bundle-leg.sh"
# shellcheck source=tests/os/paste-address-refusal-leg.sh
. "$SCRIPT_DIR/paste-address-refusal-leg.sh"
# shellcheck source=tests/os/fresh-slot-reset-leg.sh
. "$SCRIPT_DIR/fresh-slot-reset-leg.sh"
# shellcheck source=tests/os/appliance-config-approval-leg.sh
. "$SCRIPT_DIR/appliance-config-approval-leg.sh"
# shellcheck source=tests/os/appliance-earnings-leg.sh
. "$SCRIPT_DIR/appliance-earnings-leg.sh"
# shellcheck source=tests/os/appliance-tari-mode-leg.sh
. "$SCRIPT_DIR/appliance-tari-mode-leg.sh"
# shellcheck source=tests/os/caddy-failure-evidence.sh
. "$SCRIPT_DIR/caddy-failure-evidence.sh"
# shellcheck source=tests/os/appliance-egress-leg.sh
. "$SCRIPT_DIR/appliance-egress-leg.sh"
# shellcheck source=tests/os/appliance-xvb-routing-leg.sh
. "$SCRIPT_DIR/appliance-xvb-routing-leg.sh"
# shellcheck source=tests/os/appliance-xvb-short-leg.sh
. "$SCRIPT_DIR/appliance-xvb-short-leg.sh"
# shellcheck source=tests/os/appliance-address-watch-leg.sh
. "$SCRIPT_DIR/appliance-address-watch-leg.sh"
# shellcheck source=tests/os/appliance-dashboard-exposure-leg.sh
. "$SCRIPT_DIR/appliance-dashboard-exposure-leg.sh"
# shellcheck source=tests/os/appliance-lan-guard-leg.sh
. "$SCRIPT_DIR/appliance-lan-guard-leg.sh"
# shellcheck source=tests/os/appliance-monero-rpc-leg.sh
. "$SCRIPT_DIR/appliance-monero-rpc-leg.sh"
# shellcheck source=tests/os/appliance-tari-wallet-leg.sh
. "$SCRIPT_DIR/appliance-tari-wallet-leg.sh"
# shellcheck source=tests/os/appliance-chain-fault-leg.sh
. "$SCRIPT_DIR/appliance-chain-fault-leg.sh"
# shellcheck source=tests/integration/lib/mergemine-probe.sh
. "$SCRIPT_DIR/../integration/lib/mergemine-probe.sh"
# ONLY the it_skip_* vocabulary is wanted from this file (#2064): the missing/by-design/covered
# classes the integration summary already prints (#1083/#1444), reused rather than re-invented so
# the two tier-4 summaries read the same way. Its other export, assert_mining_state, is NOT for
# this harness — it calls assert_num_ge/assert_num_gt, which live in tests/integration/lib.sh and
# are deliberately not sourced here. it_warn/it_err, which the it_skip_* helpers call, are
# lib/core.sh's.
# shellcheck source=tests/integration/lib/skip-accounting.sh
. "$SCRIPT_DIR/../integration/lib/skip-accounting.sh"
# shellcheck source=tests/os/reinstall-prefill-submit-leg.sh
. "$SCRIPT_DIR/reinstall-prefill-submit-leg.sh"
# shellcheck source=tests/os/reserved-node-by-name-leg.sh
. "$SCRIPT_DIR/reserved-node-by-name-leg.sh"
# shellcheck source=tests/os/setup-failure-recovery-leg.sh
. "$SCRIPT_DIR/setup-failure-recovery-leg.sh"
# shellcheck source=tests/os/control-runner-recovery-leg.sh
. "$SCRIPT_DIR/control-runner-recovery-leg.sh"
# shellcheck source=tests/os/appliance-support-bundle-leg.sh
. "$SCRIPT_DIR/appliance-support-bundle-leg.sh"
# shellcheck source=tests/os/appliance-support-bundle-proof-leg.sh
. "$SCRIPT_DIR/appliance-support-bundle-proof-leg.sh"
# shellcheck source=tests/os/setup-again-leg.sh
. "$SCRIPT_DIR/setup-again-leg.sh"
# shellcheck source=tests/os/wizard-console-leg.sh
. "$SCRIPT_DIR/wizard-console-leg.sh"
# shellcheck source=tests/os/netwatch-window.sh
. "$SCRIPT_DIR/netwatch-window.sh"
# shellcheck source=tests/os/rig-config-meta-wait.sh
. "$SCRIPT_DIR/rig-config-meta-wait.sh"
# shellcheck source=tests/os/rig-control-off-leg.sh
. "$SCRIPT_DIR/rig-control-off-leg.sh"
# shellcheck source=tests/os/rig-update-channel-check.sh
. "$SCRIPT_DIR/rig-update-channel-check.sh"
# shellcheck source=tests/os/rig-update-leg.sh
. "$SCRIPT_DIR/rig-update-leg.sh"
# shellcheck source=tests/os/rigmedia-update-leg.sh
. "$SCRIPT_DIR/rigmedia-update-leg.sh"
# shellcheck source=tests/os/rigmedia-refusal-leg.sh
. "$SCRIPT_DIR/rigmedia-refusal-leg.sh"
# shellcheck source=tests/os/rigmedia-fallback-leg.sh
. "$SCRIPT_DIR/rigmedia-fallback-leg.sh"
# shellcheck source=tests/os/rigmedia-revoke-leg.sh
. "$SCRIPT_DIR/rigmedia-revoke-leg.sh"
# shellcheck source=tests/os/appliance-miner-recovery.sh
. "$SCRIPT_DIR/appliance-miner-recovery.sh"
# shellcheck source=tests/os/rig-share-leg.sh
. "$SCRIPT_DIR/rig-share-leg.sh"
# shellcheck source=tests/os/rig-failure-evidence.sh
. "$SCRIPT_DIR/rig-failure-evidence.sh"
. "$SCRIPT_DIR/boot-label-serial-verdict.sh"
# shellcheck source=tests/os/fault-boot-verdict.sh
. "$SCRIPT_DIR/fault-boot-verdict.sh"
# shellcheck source=tests/os/m10-height-verdict.sh
. "$SCRIPT_DIR/m10-height-verdict.sh"
# shellcheck source=tests/os/monerod-powercut-verdict.sh
. "$SCRIPT_DIR/monerod-powercut-verdict.sh"
IMAGE=""
KEEP=0
REQUIRE_COMPLETE=0
PHASE="all"
# shellcheck disable=SC2034
VM="pithead-os-test"
# shellcheck disable=SC2034
DISK="/srv/code/bench-vm/pithead-os-test.img"
# shellcheck disable=SC2034
SERIAL="/tmp/pithead-os-serial.log"
while [ $# -gt 0 ]; do
    case "$1" in
    --image)
        IMAGE="$2"
        shift 2
        ;;
    --keep)
        # shellcheck disable=SC2034
        KEEP=1
        shift
        ;;
    --require-complete)
        REQUIRE_COMPLETE=1
        shift
        ;;
    --phase)
        PHASE="$2"
        shift 2
        ;;
    -h | --help)
        printf '%s\n' "$usage"
        sed -n '2,60p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "unknown arg: $1" >&2
        exit 2
        ;;
    esac
done

PASS=0
FAIL=0

# shellcheck disable=SC2034
OS_RUN_SUITE=1
# shellcheck source=tests/os/lib/core.sh
source "$SCRIPT_DIR/lib/core.sh" || exit $?
# shellcheck source=tests/os/wizard-redirect-leg.sh
source "$SCRIPT_DIR/wizard-redirect-leg.sh" || exit $?
# shellcheck source=tests/os/phases/boot.sh
source "$SCRIPT_DIR/phases/boot.sh" || exit $?
# shellcheck source=tests/os/phases/update-spare-slot.sh
source "$SCRIPT_DIR/phases/update-spare-slot.sh" || exit $?
# shellcheck source=tests/os/phases/update.sh
source "$SCRIPT_DIR/phases/update.sh" || exit $?
# shellcheck source=tests/os/phases/update-dashboard.sh
source "$SCRIPT_DIR/phases/update-dashboard.sh" || exit $?
# shellcheck source=tests/os/phases/update-healthgate-leg.sh
source "$SCRIPT_DIR/phases/update-healthgate-leg.sh" || exit $?
# shellcheck source=tests/os/phases/update-wedged-tor-legs.sh
source "$SCRIPT_DIR/phases/update-wedged-tor-legs.sh" || exit $?
# shellcheck source=tests/os/phases/update-signing-legs.sh
source "$SCRIPT_DIR/phases/update-signing-legs.sh" || exit $?
# shellcheck source=tests/os/phases/install.sh
source "$SCRIPT_DIR/phases/install.sh" || exit $?
# shellcheck source=tests/os/phases/provision.sh
source "$SCRIPT_DIR/phases/provision.sh" || exit $?
# shellcheck source=tests/os/phases/setup-defaults.sh
source "$SCRIPT_DIR/phases/setup-defaults.sh" || exit $?
# shellcheck source=tests/os/phases/media.sh
source "$SCRIPT_DIR/phases/media.sh" || exit $?
# shellcheck source=tests/os/phases/rig.sh
source "$SCRIPT_DIR/phases/rig.sh" || exit $?
# shellcheck source=tests/os/phases/rigmedia.sh
source "$SCRIPT_DIR/phases/rigmedia.sh" || exit $?
# shellcheck source=tests/os/phases/rigkeep.sh
source "$SCRIPT_DIR/phases/rigkeep.sh" || exit $?
# shellcheck source=tests/os/phases/fault.sh
source "$SCRIPT_DIR/phases/fault.sh" || exit $?
# shellcheck source=tests/os/phases/reset.sh
source "$SCRIPT_DIR/phases/reset.sh" || exit $?
# shellcheck source=tests/os/phases/image-upgrade.sh
source "$SCRIPT_DIR/phases/image-upgrade.sh" || exit $?
# shellcheck source=tests/os/phases/crossupdate.sh
source "$SCRIPT_DIR/phases/crossupdate.sh" || exit $?
# shellcheck source=tests/os/phases/realupgrade.sh
source "$SCRIPT_DIR/phases/realupgrade.sh" || exit $?
# shellcheck source=tests/os/phases/stack.sh
source "$SCRIPT_DIR/phases/stack.sh" || exit $?
# shellcheck source=tests/os/phases/tor-heal.sh
source "$SCRIPT_DIR/phases/tor-heal.sh" || exit $?
# shellcheck source=tests/os/phases/tor-heal-exhausted.sh
source "$SCRIPT_DIR/phases/tor-heal-exhausted.sh" || exit $?
# shellcheck source=tests/os/phases/tor-heal-dropcells.sh
source "$SCRIPT_DIR/phases/tor-heal-dropcells.sh" || exit $?
# shellcheck source=tests/os/phases/pool-heal.sh
source "$SCRIPT_DIR/phases/pool-heal.sh" || exit $?
# shellcheck source=tests/os/phases/monerod-redial.sh
source "$SCRIPT_DIR/phases/monerod-redial.sh" || exit $?
# shellcheck source=tests/os/phases/api-poll.sh
source "$SCRIPT_DIR/phases/api-poll.sh" || exit $?
# shellcheck source=tests/os/phases/monerod-powercut.sh
source "$SCRIPT_DIR/phases/monerod-powercut.sh" || exit $?
# shellcheck source=tests/os/phases/recovery.sh
source "$SCRIPT_DIR/phases/recovery.sh" || exit $?
# shellcheck source=tests/os/phases/power.sh
source "$SCRIPT_DIR/phases/power.sh" || exit $?
require_owner_payouts
require_host
require_clean_bench
if [ "$PHASE" = "boot" ] || [ "$PHASE" = "all" ]; then
    PITHEAD_EXPECT_COMMIT="$(git rev-parse HEAD 2>/dev/null || true)" \
        tests/os/verify-image.sh "$IMAGE" --test || exit $?
fi

# #2356: a phase can return having recorded nothing at all — no ok/bad, no it_skip_* call of its
# own (the shape a missing bench input produces when the phase's own code only prints and returns
# rather than going through the counted skip vocabulary). Left alone, that phase is invisible to
# PASS/FAIL and to every skip bucket, and the run reads as a clean, empty pass. This wrapper is the
# one place every phase is invoked from, so it is the one place that can catch that for ALL of them
# without each phase file having to get its own accounting right: if a phase call adds nothing to
# PASS, FAIL or any skip bucket, the wrapper itself records the phase as a `missing` skip — an
# absent input is exactly what "an input would have run it" means.
_run_phase() {
    local before=$((PASS + FAIL + IT_SKIPPED + IT_SKIPPED_PHASES + IT_SKIPPED_LEGS))
    "$2"
    local after=$((PASS + FAIL + IT_SKIPPED + IT_SKIPPED_PHASES + IT_SKIPPED_LEGS))
    [ "$after" -ne "$before" ] ||
        it_skip_phase "$1" "produced no passed, failed or skipped row — a required input was likely absent" missing
}
case "$PHASE" in
boot) _run_phase boot phase_boot ;;
update) _run_phase update phase_update ;;
install) _run_phase install phase_install ;;
provision) _run_phase provision phase_provision ;;
setup-defaults) _run_phase setup-defaults phase_setup_defaults ;;
rig) _run_phase rig phase_rig ;;
rigmedia) _run_phase rigmedia phase_rigmedia ;;
rigkeep) _run_phase rigkeep phase_rigkeep ;;
media) _run_phase media phase_media ;;
fault) _run_phase fault phase_fault ;;
reset) _run_phase reset phase_reset ;;
recovery) _run_phase recovery phase_recovery ;;
image-upgrade) _run_phase image-upgrade phase_image_upgrade ;;
crossupdate) _run_phase crossupdate phase_crossupdate ;;
realupgrade) _run_phase realupgrade phase_realupgrade ;;
realupgrade-main) _run_phase realupgrade-main phase_realupgrade_main ;;
realupgrade-negctl) _run_phase realupgrade-negctl phase_realupgrade_negctl ;;
stack) _run_phase stack phase_stack ;;
tor-heal) _run_phase tor-heal phase_tor_heal ;;
tor-heal-exhausted) _run_phase tor-heal-exhausted phase_tor_heal_exhausted ;;
tor-heal-dropcells) _run_phase tor-heal-dropcells phase_tor_heal_dropcells ;;
p2pool-heal) _run_phase p2pool-heal phase_p2pool_heal ;;
monerod-redial) _run_phase monerod-redial phase_monerod_redial ;;
api-poll) _run_phase api-poll phase_api_poll ;;
monerod-powercut) _run_phase monerod-powercut phase_monerod_powercut ;;
power) _run_phase power phase_power ;;
all)
    _run_phase boot phase_boot
    _run_phase update phase_update
    _run_phase install phase_install
    _run_phase provision phase_provision
    _run_phase setup-defaults phase_setup_defaults
    _run_phase rig phase_rig
    _run_phase rigmedia phase_rigmedia
    _run_phase rigkeep phase_rigkeep
    _run_phase media phase_media
    _run_phase fault phase_fault
    _run_phase reset phase_reset
    _run_phase image-upgrade phase_image_upgrade
    _run_phase stack phase_stack
    ;;
*)
    echo "unknown phase: $PHASE" >&2
    exit 2
    ;;
esac

require_complete_row=$(require_complete_verdict "$REQUIRE_COMPLETE" "$IT_SKIPPED_MISSING") || true
[ -z "$require_complete_row" ] || bad "$require_complete_row"
printf '\nos harness: \033[1;32m%d passed\033[0m, \033[1;31m%d failed\033[0m\n' "$PASS" "$FAIL"
# The three buckets stay SEPARATE, and the breakdown under them is worded exactly as
# tests/integration/lib/run-safety.sh's summary() words it (#1083/#1365), so the two tier-4
# summaries compare line for line rather than nearly. Losing a whole phase is not the same size of
# hole as losing one leg, which is why one summed number was the wrong shape. Only "missing" is a
# gap; see skip-accounting.sh for what each class means.
printf 'skipped: %d scenarios, %d phases, %d legs\n' \
    "$IT_SKIPPED" "$IT_SKIPPED_PHASES" "$IT_SKIPPED_LEGS"
printf "  of which: %d missing (an input would have run it), %d by-design (this run's mode excludes it), %d covered elsewhere\n" \
    "$IT_SKIPPED_MISSING" "$IT_SKIPPED_BY_DESIGN" "$IT_SKIPPED_COVERED"
if [ -n "$IT_SKIPPED_NAMES" ]; then
    echo "did NOT run:" >&2
    echo -e "$IT_SKIPPED_NAMES" >&2
fi
# #2356: 0 passed and 0 failed is not a clean run, it is every requested phase skipping — the
# vacuous-success shape a bench job hit when the fleet's node provider left required inputs unset.
# A run that executed at least one row (a pass, a fail) keeps today's behaviour below; only the
# all-skipped case is new.
if [ "$PASS" -eq 0 ] && [ "$FAIL" -eq 0 ]; then
    echo "no requested phase ran (--phase $PHASE): every row was skipped" >&2
    exit 1
fi
[ "$FAIL" -eq 0 ]
