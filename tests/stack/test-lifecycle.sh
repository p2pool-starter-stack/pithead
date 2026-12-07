# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Lifecycle suite split at its existing recovery, pull policy, lock primitive, verb wiring, and
# appliance seams.
# shellcheck source=tests/stack/lifecycle/recovery.sh
source "$HERE/lifecycle/recovery.sh" || return $?
# caddy-pending.sh reuses the sandbox recovery.sh leaves converged, so it must source right after it.
# shellcheck source=tests/stack/lifecycle/caddy-pending.sh
source "$HERE/lifecycle/caddy-pending.sh" || return $?
# shellcheck source=tests/stack/lifecycle/restart-order.sh
source "$HERE/lifecycle/restart-order.sh" || return $?
# shellcheck source=tests/stack/lifecycle/pull-policy.sh
source "$HERE/lifecycle/pull-policy.sh" || return $?
# shellcheck source=tests/stack/lifecycle/lock-core.sh
source "$HERE/lifecycle/lock-core.sh" || return $?
# shellcheck source=tests/stack/lifecycle/lock-wiring.sh
source "$HERE/lifecycle/lock-wiring.sh" || return $?
# shellcheck source=tests/stack/lifecycle/apply-config-revision.sh
source "$HERE/lifecycle/apply-config-revision.sh" || return $?
# shellcheck source=tests/stack/lifecycle/appliance-lock.sh
source "$HERE/lifecycle/appliance-lock.sh" || return $?
# shellcheck source=tests/stack/lifecycle/recreate-names.sh
source "$HERE/lifecycle/recreate-names.sh" || return $?
# shellcheck source=tests/stack/lifecycle/keep-running.sh
source "$HERE/lifecycle/keep-running.sh" || return $?
# shellcheck source=tests/stack/lifecycle/tari-upgrade-space.sh
source "$HERE/lifecycle/tari-upgrade-space.sh" || return $?
# shellcheck source=tests/stack/lifecycle/root-step-links.sh
source "$HERE/lifecycle/root-step-links.sh" || return $?
# shellcheck source=tests/stack/lifecycle/os-versions.sh
source "$HERE/lifecycle/os-versions.sh" || return $?
