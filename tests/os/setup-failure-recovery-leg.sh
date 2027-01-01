# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
#
# The post-validation setup-failure leg for phase_provision (#1955/#1966). Sourced by
# tests/os/run.sh; driven at tier 1 through provision-browser-submit.sh's `--self-test`, which
# sources this file the same way it already sources the approval leg.
#
# A sibling rather than more lines in provision-browser-submit.sh, which sat exactly on the
# 400-line target: that file's subject is what a browser SENDS, this one's is what the machine
# does when provisioning fails after the answers were accepted. Both are read by the same phase.
# `failed`, not `setup`. The two are a real distinction the wizard makes and this verdict had it
# backwards: a preflight refusal keeps the operator ON the form (`setup`, which
# node_preflight_refused asserts and which passes), while a setup that failed after the
# answers were accepted reopens the page as `failed`. The dashboard pins that vocabulary in its own
# tier 1 (`dashboard/tests/web/test_wizard_recovery.py` asserts `stage == "failed"` twice, and
# `wizard_recovery.py` branches on it), so this was checkable without a guest all along.
#
# It survived because the fixture below was written from THIS function's assumption instead of
# from a real page — it asserted that `failed` must be REJECTED — so the control was green by
# construction and pinned the wrong word. The row was also unreachable until the fault was armed
# where it could actually reach setup (#2050), so nothing else contradicted it. Measured on a kept
# guest 2026-09-11: stage `failed`, the error text, the submitted wallet and tari.mode `local`.
setup_failure_state_retained() { # <wizard-state-json> <expected-wallet>
    printf '%s' "$1" | jq -e --arg m "$2" '
        .stage == "failed" and (.error | type == "string" and length > 0) and
        .config.monero.wallet_address == $m and .config.tari.mode == "local"' >/dev/null
}
# THE ARMING (#2061, replacing #2050's). The old stub replaced docker-compose.yml wholesale with
# an unparseable file (keeping only the caddy image line, for caddy_hash_password_b64), so it broke
# EVERY `docker compose` call, including the tor-only one `provision_tor` runs at
# 38-setup-command.sh:43 — three lines before DEPLOYMENT_COMPLETED=true (:44) and the render_env
# that commits it (:45). Measured on a kept guest 2026-09-11: `setup` died at provision_tor's Tor
# hidden-service wait, .env still carrying the bootstrap render_env's DEPLOYMENT_COMPLETED=false —
# the marker was never set, so #2054's clear of it was never exercised.
#
# This arming instead retags ONLY the dashboard service's image to one that cannot exist or
# verify, leaving every other service — "tor" included — untouched and the file still valid
# Compose. `provision_tor` brings up `-d tor` alone and never looks at the dashboard's image, so it
# succeeds and setup reaches both render_env calls and DEPLOYMENT_COMPLETED=true. The dashboard's
# image is not needed again until stack_up's `docker compose up -d` (01-lifecycle.sh), well past
# the marker: on a signed release build verify_release_images finds it no longer digest-pinned and
# refuses before any pull; on an unsigned build the pull itself 404s. Either way stack_up's
# `error()` is what actually fails the (setup) subshell the wizard is running — a post-marker
# setup failure, which is what this leg is now named for.
SETUP_FAULT_MARK=pithead-os-2061-nonexistent-tag
# THE ARMING's retag, as one definition: the SED PROGRAM the remote arm below runs on the live
# Compose file, and what the self-test pins directly (`_dashboard_retag`) without a guest. Matches
# only the dashboard's own image line — "pithead-dashboard:" is not a substring of "pithead-tor:"
# or any other first-party name, so provision_tor's target service is never touched.
DASHBOARD_RETAG_SED="s#pithead-dashboard:.*#pithead-dashboard:$SETUP_FAULT_MARK#"
_dashboard_retag() { sed "$DASHBOARD_RETAG_SED"; } # stdin -> stdout; the self-test drives this
# The fault_report line the arming loop below prints ("seen=0|1 at_failure=DEPLOYMENT_COMPLETED=...")
# parsed here, once, so the self-test can pin both fields against synthetic reports without a guest.
_fault_report_marker_seen() { printf '%s' "$1" | grep -oE 'seen=[01]' | cut -d= -f2; }
_fault_report_marker_at_failure() { printf '%s' "$1" | sed -n 's/.*at_failure=DEPLOYMENT_COMPLETED=//p' | tr -d '\r'; }
restore_setup_fault() { _ssh "mv -f /run/pithead-os-1966-docker-compose.yml /data/pithead/docker-compose.yml &&
    test -s /data/pithead/docker-compose.yml && test ! -e /run/pithead-os-1966-docker-compose.yml &&
    ! grep -q $SETUP_FAULT_MARK /data/pithead/docker-compose.yml"; }
provision_setup_failure_recovery() { # <ip> <authenticated-cookie-jar> <old-token>
    local ip="$1" jar="$2" old_token="$3" handoff="" state code new_token="" tries=0
    local live=/data/pithead/docker-compose.yml backup=/run/pithead-os-1966-docker-compose.yml
    if _ssh "test -s '$live' && test ! -e '$backup' && cp '$live' '$backup' && test -s '$backup' && sed -i '$DASHBOARD_RETAG_SED' '$live' && grep -q '$SETUP_FAULT_MARK' '$live' && grep -qE 'caddy:[0-9.]+@sha256:[a-f0-9]+' '$live'"; then
        ok "post-marker setup fault is armed: the dashboard image cannot be pulled, but tor still starts"
    else
        # Restore only over an absent file or our OWN edit — never over a file we did not touch,
        # which is what a stale backup from an earlier run would otherwise be written onto.
        _ssh "test -e '$backup' && { test ! -s '$live' || grep -q $SETUP_FAULT_MARK '$live'; } && mv -f '$backup' '$live'" || true
        bad "could not arm the disposable post-marker setup fault"
        return 1
    fi
    code=$(provision_browser_submit "$ip" "$jar")
    if [ "$code" = "200" ]; then
        ok "the valid setup is accepted before the host-side fault fires"
    else
        restore_setup_fault || bad "post-marker fault cleanup failed after submit refusal"
        bad "faulted setup was not accepted for host processing (HTTP ${code:-none})"
        return 1
    fi
    while [ "$tries" -lt 24 ]; do
        handoff=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/handoff" 2>/dev/null)
        printf '%s' "$handoff" | jq -e '.password' >/dev/null 2>&1 && break
        sleep 5
        tries=$((tries + 1))
    done
    if [ "$tries" -ge 24 ]; then
        restore_setup_fault || bad "post-marker fault cleanup failed after handoff timeout"
        bad "faulted setup never reached its credentials handoff"
        stack_never_up_evidence
        return 1
    fi
    assert_wizard_name_held "${PROVISION_DASHBOARD_HOST:-pithead}"
    if ! curl -fsSk -b "$jar" -X POST "https://$ip/handoff-ack" -o /dev/null 2>/dev/null; then
        restore_setup_fault || bad "post-marker fault cleanup failed after handoff refusal"
        bad "faulted setup credentials could not be acknowledged"
        return 1
    fi
    # 25 minutes (seq 1500 x 1s), not the old leg's 5: the fault now fires deep into setup — after
    # Tor is fully provisioned, the Caddyfile and control-runner units are written, and stack_up has
    # started pulling every first-party image — not at provision_tor's early 60s Tor timeout, and
    # this same suite already budgets 1500s elsewhere (provision-initial.sh) for a first-time image
    # pull to finish. 1s granularity, not 5s: the marker's whole "true" window — from provision_tor's
    # success to the (setup) subshell's exit — measured under a minute on the bench (#2061), so a
    # coarser poll risked landing entirely between samples.
    #
    # THE DISCRIMINATING ASSERTION (#2061, the operator's return on this leg): the row above just
    # proves the guest recorded SOME failure — it read exactly the same whether the fault fired
    # before DEPLOYMENT_COMPLETED was ever set (the #2050 regression this leg replaced) or after.
    # This loop instead watches .env on every poll and remembers whether it ever caught the marker
    # `true`, then — at the exact instant it also sees the recorded failure — reads .env's CURRENT
    # value. A fault that regressed to firing at provision_tor's Tor-hidden-service wait (like the
    # #2050 stub) leaves .env at the bootstrap render_env's DEPLOYMENT_COMPLETED=false the entire
    # time — `seen` stays 0 and this turns the row red, rather than printing the same green message
    # the old arming did on a claim it never actually exercised.
    local envf=/data/pithead/.env marker_seen="" marker_at_failure="" fault_report=""
    if ! fault_report=$(_ssh "seen=0
        for i in \$(seq 1500); do
            grep -q '^DEPLOYMENT_COMPLETED=true\$' '$envf' 2>/dev/null && seen=1
            if test -s /data/pithead/data/firstboot/error.txt && test -s '$backup' && grep -q '$SETUP_FAULT_MARK' '$live'; then
                printf 'seen=%s at_failure=%s\n' \"\$seen\" \"\$(grep '^DEPLOYMENT_COMPLETED=' '$envf' 2>/dev/null)\"
                exit 0
            fi
            sleep 1
        done
        exit 1"); then
        restore_setup_fault || bad "post-marker fault cleanup failed after setup timeout"
        bad "the armed host setup fault never returned a recorded failure"
        return 1
    fi
    marker_seen=$(_fault_report_marker_seen "$fault_report")
    marker_at_failure=$(_fault_report_marker_at_failure "$fault_report")
    if [ "$marker_seen" != "1" ]; then
        restore_setup_fault || bad "post-marker fault cleanup failed after setup timeout"
        bad "DEPLOYMENT_COMPLETED was never observed true before the recorded failure — the fault fired before the marker was ever set (a #2050-style regression), not after it (raw: '$fault_report')"
        return 1
    fi
    if [ "$marker_at_failure" != "false" ]; then
        restore_setup_fault || bad "post-marker fault cleanup failed after setup timeout"
        bad "DEPLOYMENT_COMPLETED was not cleared by the time the failure was recorded (read '${marker_at_failure:-unset}') — #2054's clear did not run on this fault"
        return 1
    fi
    ok "DEPLOYMENT_COMPLETED was observed true before the fault fired, and false by the time the failure was recorded — the marker was set, then cleared, not skipped (#2054, #2061)"
    if restore_setup_fault; then
        ok "post-marker setup fault cleanup restores the exact Compose file"
    else
        bad "post-marker setup fault cleanup did not restore the Compose file"
        return 1
    fi
    tries=0
    while [ "$tries" -lt 40 ]; do
        new_token=$(tr -d '\r' <"$SERIAL" | grep -oE 'pit-[A-Z0-9]{6}' | tail -1)
        [ -n "$new_token" ] && [ "$new_token" != "$old_token" ] && break
        sleep 3
        tries=$((tries + 1))
    done
    [ "$tries" -lt 40 ] && _wait_setup_page 120 || {
        bad "failed setup did not reopen the token-gated page"
        return 1
    }
    : >"$jar"
    curl -fsSk -c "$jar" -d "token=$new_token" "https://$ip/auth" -o /dev/null 2>/dev/null || {
        bad "failed setup's fresh token was not accepted"
        return 1
    }
    state=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/wizard-state" 2>/dev/null)
    if grep -q "wizard_session" "$jar" && setup_failure_state_retained "$state" "$HARNESS_WALLET"; then
        ok "host setup failure reopens with a useful error and the safe values retained"
    else
        # The red carried no payload, and reading the page off a kept guest is what finally said
        # which clause was wrong (#2050: it was this verdict's, not the product's). Name the
        # fields the verdict reads so the next failure is diagnosable from the log alone.
        bad "host setup failure did not reopen a useful retained form (stage=$(printf '%s' "$state" | jq -rc '.stage // "none"' 2>/dev/null) error=$(printf '%s' "$state" | jq -rc '.error // ""' 2>/dev/null | os_redact_addr | cut -c1-60) wallet_match=$(printf '%s' "$state" | jq -rc --arg w "$HARNESS_WALLET" '(.config.monero.wallet_address // "") == $w' 2>/dev/null) tari.mode=$(printf '%s' "$state" | jq -rc '.config.tari.mode // "none"' 2>/dev/null))"
        return 1
    fi
}

# --- self-test ---------------------------------------------------------------------------------
#
# The retention verdict, and one control per field it reads: a stage that is not `setup`, an empty
# error, and a wallet that is not the submitted one must each redden it on their own. Without the
# three negatives "it returned 0" would also be true of a verdict that tested nothing.
_setup_failure_self_test() {
    # The shape a real reopened page serves, read off a kept guest rather than re-derived from the
    # assertion: stage `failed`, the setup log's last [ERROR], and the submitted answers back.
    local failed='{"stage":"failed","error":"[ERROR] Timed out waiting for the P2Pool Tor hidden-service hostname.","config":{"monero":{"wallet_address":"wallet"},"tari":{"mode":"local"}}}'
    setup_failure_state_retained "$failed" wallet || return 1
    # `setup` is the PREFLIGHT refusal's stage — still on the form, nothing attempted. Accepting it
    # here would let a leg that never reached setup pass as if a setup had failed and recovered.
    ! setup_failure_state_retained "${failed/\"failed\"/\"setup\"}" wallet || return 1
    ! setup_failure_state_retained "${failed/\[ERROR\] Timed out waiting for the P2Pool Tor hidden-service hostname./}" wallet || return 1
    ! setup_failure_state_retained "${failed/\"wallet\"/\"lost\"}" wallet || return 1
    # tari.mode had no negative case: replacing the clause with `true` left this self-test green
    # (measured). `remote` is the near-miss that matters — it is what the preflight leg submits
    # earlier in this same phase, so a page that handed back THAT attempt instead of the accepted
    # one would otherwise pass.
    ! setup_failure_state_retained "${failed/\"local\"/\"remote\"}" wallet || return 1

    # THE RETAG (#2061): a fixture Compose fragment with three services, so the pattern's specificity
    # is pinned, not just its match — "pithead-dashboard:" sharing no substring with "pithead-tor:"
    # is what keeps provision_tor's own target untouched, and a sed pattern that regressed to
    # matching too broadly (e.g. a bare "image:.*") would retag tor here and redden this row.
    local compose_fixture got
    compose_fixture='  tor:
    image: ghcr.io/x/pithead-tor:dev
  dashboard:
    image: ghcr.io/x/pithead-dashboard:dev
  caddy:
    image: caddy:2.11.4@sha256:deadbeef'
    got=$(printf '%s\n' "$compose_fixture" | _dashboard_retag)
    printf '%s' "$got" | grep -q "pithead-dashboard:$SETUP_FAULT_MARK" || return 1
    printf '%s' "$got" | grep -q "pithead-tor:dev" || return 1
    printf '%s' "$got" | grep -q "caddy:2.11.4@sha256:deadbeef" || return 1
    ! printf '%s' "$got" | grep -q "pithead-dashboard:dev$" || return 1

    # THE DISCRIMINATING ASSERTION's parsing (#2061): both fields, and the two negatives that must
    # each turn the row red on their own — a fault that never saw the marker true (the #2050-style
    # regression), and one that saw it true but never cleared it (#2054's clear not running).
    [ "$(_fault_report_marker_seen 'seen=1 at_failure=DEPLOYMENT_COMPLETED=false')" = "1" ] || return 1
    [ "$(_fault_report_marker_at_failure 'seen=1 at_failure=DEPLOYMENT_COMPLETED=false')" = "false" ] || return 1
    [ "$(_fault_report_marker_seen 'seen=0 at_failure=DEPLOYMENT_COMPLETED=false')" = "0" ] || return 1
    [ "$(_fault_report_marker_at_failure 'seen=1 at_failure=DEPLOYMENT_COMPLETED=true')" = "true" ] || return 1

    echo "setup-failure-recovery self-test: failed-page retention, retag and marker-parsing controls passed"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ] && [ "${1:-}" = "--self-test" ]; then
    set -uo pipefail # what tests/os/run.sh runs the helpers under
    _setup_failure_self_test
    exit $?
fi
