# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: doctor on a DIY host: engine version and dashboard-host drift =="
printf '#!/usr/bin/env bash\n[ "$*" != "version --format {{.Server.Version}}" ] || echo "$FAKE_ENGINE_VERSION"\n' >"$DOC/bin/docker"
out="$(cd "$DOC" && FAKE_ENGINE_VERSION=27.5.1 PATH="$DOC/bin:$PATH" ./pithead doctor 2>&1)"
assert_contains "doctor warns on a Docker Engine older than 28" "$out" "Docker Engine 27.5.1 is older than 28"
out="$(cd "$DOC" && FAKE_ENGINE_VERSION=28.0.4 PATH="$DOC/bin:$PATH" ./pithead doctor 2>&1)"
assert_not_contains "doctor accepts Docker Engine 28" "$out" "is older than 28"
out="$(cd "$DOC" && FAKE_ENGINE_VERSION='' PATH="$DOC/bin:$PATH" ./pithead doctor 2>&1)"
assert_not_contains "an unreadable engine version is not called old" "$out" "is older than 28"

echo "== unit: DIY dashboard-host drift warning (#3810) =="
drift_run() {
    (
        cd "$SANDBOX" || exit 1
        # shellcheck source=/dev/null
        source "$STACK"
        set +e
        is_appliance() { [ "${FAKE_APPLIANCE:-0}" = 1 ]; }
        config_get() { printf '%s' "${FAKE_CFG_HOST-auto}"; }
        env_get() { printf '%s' "${FAKE_ENV_HOST-old-box}"; }
        hostname() { printf '%s' "${FAKE_OS_HOST-new-box}"; }
        check_dashboard_host_drift
    ) 2>&1
}
out="$(drift_run)"
assert_contains "auto + drift warns with the apply hint" "$out" "run './pithead apply'"
assert_contains "the warning names both the hostname and the stale address" "$out" "'new-box' but .env still advertises 'old-box'"
assert_eq "an explicit dashboard.host pin stays quiet" "$(FAKE_CFG_HOST=garden-box drift_run)" ""
assert_eq "no drift stays quiet" "$(FAKE_ENV_HOST=new-box drift_run)" ""
assert_eq "the appliance reconciles instead of warning" "$(FAKE_APPLIANCE=1 drift_run)" ""
