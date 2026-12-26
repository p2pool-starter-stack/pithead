# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
# RAUC flags survive reboot. Require this boot's health-gate commit as well.
_provision_reboot_gate_committed() {
    case "$1" in
    *A_OK=1*A_TRY=0* | *A_TRY=0*A_OK=1*)
        _ssh "journalctl -b -u pithead-boot.service --no-pager -o cat | grep -Eq '^pithead-boot: stack is serving .* — booted slot committed'"
        ;;
    *) return 1 ;;
    esac
}

_phase_provision_reboot() {
    # ---- reboot leg: the provisioned stack must return UNAIDED ---------------------------
    # pithead-boot owns recovery (#792): render the derived layer, compose up, health-gated slot commit.
    # Nothing may drive it here: no pithead command, no wizard. The failure mode this guards is a mining
    # appliance that sits dark after every power blip until a human logs in. The Caddyfile is corrupted FIRST
    # (#790): derived files are regenerated on every boot by construction, so a stale or broken one must not
    # survive — this is the defect that shipped new code against a days-old Caddyfile on hardware and killed
    # TLS.
    # Archive every retained generation before boot; keep old writers on their archived inode.
    _ssh "python3 - --start-window /data/pithead/data/caddy-logs" <"$SCRIPT_DIR/boot-probe-evidence.py" || {
        bad "could not start the boot-probe access-log window (#3263)"
        return 1
    }
    # Authenticate readiness checks so only the deliberate wrong-password control adds a 401.
    # shellcheck disable=SC2154,SC2034 # phase locals; dashboard_curl reads dynamic scope.
    local DASH_USER="$pv_user" DASH_PASS="$pv_pass"
    info "reboot leg — the stack must come back on its own (pithead-boot)"
    _ssh "echo '# corrupted by the harness — a regenerated boot must not serve this' > /data/pithead/Caddyfile" 2>/dev/null ||
        bad "could not corrupt the Caddyfile before the reboot"
    _ssh "rm -f /data/pithead/data/.loaded-*.sha" 2>/dev/null ||
        bad "could not drop the digest records before the reboot"
    _ssh "jq '.network.tor_egress_firewall = false' /data/pithead/config.json >/run/fw-optout.json && cat /run/fw-optout.json >/data/pithead/config.json && rm -f /run/fw-optout.json" 2>/dev/null ||
        bad "could not store a firewall opt-out before the reboot (#4928)"
    _reboot_wait reboot 300 || {
        bad "guest never returned from the reboot"
        return 1
    }
    local deadline2=$(($(date +%s) + 420)) names2=""
    while [ "$(date +%s)" -lt "$deadline2" ]; do
        names2=$(_ssh "podman ps --format '{{.Names}}'" 2>/dev/null | tr '\n' ' ')
        case "$names2" in
        *dashboard*caddy* | *caddy*dashboard*) break ;;
        esac
        sleep 10
    done
    case "$names2" in
    *dashboard*caddy* | *caddy*dashboard*)
        ok "stack returned after reboot with no hands on it (podman: $names2)"
        ;;
    *)
        bad "stack did NOT return after a reboot — running: '${names2:-none}'"
        return 1
        ;;
    esac
    # A listed stack is not a finished provisioning: `up` may still wait on tor's healthcheck and hold the mutation lock (#1945, #2648, #2661).
    if provisioning_settled 900 && ! provisioning_setup_failed; then
        ok "provisioning finished before the day-two legs ($(provisioning_state))"
    else
        bad "provisioning never finished, or its setup failed; the day-two legs cannot run ($(provisioning_state))"
        return 1
    fi
    if _ssh "jq -e '(.network // {}) | has(\"tor_egress_firewall\") | not' /data/pithead/config.json >/dev/null && grep -qx TOR_EGRESS_FIREWALL=true /data/pithead/.env"; then
        ok "the boot dropped a stored firewall opt-out and kept the firewall on (#4928)"
    else
        bad "a stored firewall opt-out survived the boot, or the firewall was rendered off (#4928)"
    fi
    tries=0
    local answered=0
    while [ "$tries" -lt 36 ]; do
        # shellcheck disable=SC2154  # shared through the assembled runner scope
        code=$(dashboard_curl -ksS -o /dev/null -w '%{http_code}' -m 8 --resolve "fixture-next.local:443:$ip" "https://fixture-next.local/" 2>/dev/null || true)
        case "$code" in
        2?? | 3?? | 401 | 403)
            ok "dashboard answers again after the reboot (HTTP $code) — through a REGENERATED Caddyfile"
            answered=1
            break
            ;;
        esac
        sleep 5
        tries=$((tries + 1))
    done
    [ "$answered" -eq 1 ] || {
        bad "dashboard never answered after the reboot (last: $code)"
        return 1
    }
    # shellcheck disable=SC2154 # pv_user/pv_pass are set by the initial leg (phase-level locals).
    # No unit may be quietly broken (#792 sat visible in --failed for two RCs, unasserted).
    local failed_units
    # Transient healthcheck ephemera excluded: podman drives container healthchecks through
    # hash-named systemd-run units, and one dies harmlessly whenever compose recreates its
    # container mid-check. Every REAL unit (pithead-boot, tor, podman…) stays load-bearing.
    failed_units=$(_ssh "systemctl --failed --no-legend --no-pager --plain" 2>/dev/null |
        awk '$1 !~ /^[0-9a-f]{64}-[0-9a-f]+\.service$/' | tr -s ' ' | tr '\n' ';')
    if [ -z "${failed_units//[; ]/}" ]; then
        ok "no failed systemd units after the reboot"
    else
        bad "failed units after the reboot: $failed_units"
    fi
    # The records dropped before the reboot must be BACK: on a provisioned machine only
    # pithead-boot can have rewritten them, so this is the boot path running the baked-image
    # loader — the mechanism a keep-reinstall or A/B update depends on (#798).
    if _ssh "test -s /data/pithead/data/.loaded-dashboard.tar.gz.sha"; then
        ok "pithead-boot ran the baked-image loader (digest record rewritten)"
    else
        bad "the digest record never came back — pithead-boot did not run the loader"
    fi
    # Hugepages sizing on supported RAM (#977): the sizing unit runs every boot before the
    # stack, and on this 16 GiB guest it must be a NO-OP — the full 3072-page (6 GiB) pool
    # intact and no degraded marker. A short pool here means the sizing shrank supported
    # hardware; a marker means it cried wolf. The degrade tiers themselves are tier-1 (stack
    # suite, meminfo fixtures) — a second low-RAM VM would re-prove arithmetic.
    local hp_prov
    hp_prov=$(_ssh "awk '/^HugePages_Total/{print \$2}' /proc/meminfo" 2>/dev/null) || hp_prov=""
    if [ -n "$hp_prov" ] && [ "$hp_prov" -ge 3072 ]; then
        ok "full hugepage pool intact on a provisioned boot ($hp_prov pages — sizing left supported RAM alone)"
    else
        bad "hugepage pool short on a provisioned boot (HugePages_Total: ${hp_prov:-unreadable}, want >= 3072) — the sizing unit degraded a supported machine"
    fi
    if _ssh "systemctl is-active --quiet pithead-hugepages.service"; then
        ok "hugepages sizing unit ran this boot"
    else
        bad "hugepages sizing unit did not run — a low-RAM machine would get the silent 6 GiB carve-out"
    fi
    if _ssh "test ! -f /run/pithead-hugepages-degraded"; then
        ok "no degraded-hugepages marker on a supported machine"
    else
        bad "degraded-hugepages marker present on the 16 GiB guest: $(_ssh 'cat /run/pithead-hugepages-degraded' 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
    fi
    # The booted slot must commit ITSELF once healthy (#793) — no harness mark-good here. On a
    # real appliance nothing ever ran mark-good, so RAUC called both slots bad and every boot
    # took GRUB's degraded fallback path. A_OK=1 + A_TRY=0 is the committed state, but
    # survives the preceding boot. Wait for this boot's journal commit before reading its probes.
    local genv tries3=0
    while [ "$tries3" -lt 18 ]; do
        genv=$(_ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' ')
        _provision_reboot_gate_committed "$genv" && break
        sleep 10
        tries3=$((tries3 + 1))
    done
    if _provision_reboot_gate_committed "$genv"; then
        ok "booted slot committed itself after the health gate (A_OK=1 A_TRY=0)"
    else
        bad "slot never self-committed in this boot — grubenv: ${genv:-unreadable}"
        return 1
    fi
    # Read this boot's real Caddy log and the deployed dashboard's own counter.
    if _ssh "podman exec -i dashboard python - 0 2>&1" <"$SCRIPT_DIR/boot-probe-evidence.py"; then
        ok "boot health probes count zero failed logins after the real boot (#3263)"
    else
        bad "boot probe marker, redaction or zero failed-login count did not verify (#3263)"
    fi
    # This request originates outside the guest and deliberately omits the boot capability.
    local wrong_code
    wrong_code=$(
        # shellcheck disable=SC2034 # dashboard_curl reads dynamic scope.
        local DASH_PASS="${pv_pass}-wrong"
        dashboard_curl -ksS -o /dev/null -w '%{http_code}' -m 8 --resolve "fixture-next.local:443:$ip" "https://fixture-next.local/"
    ) || wrong_code=""
    case "$wrong_code" in
    [0-9][0-9][0-9]) info "external wrong-password response: HTTP $wrong_code (#3263)" ;;
    *) info "external wrong-password response: unavailable (#3263)" ;;
    esac
    if [ "$wrong_code" = 401 ] &&
        _ssh "podman exec -i dashboard python - 1 2>&1" <"$SCRIPT_DIR/boot-probe-evidence.py"; then
        ok "one external wrong-password attempt counts one failed login (#3263)"
    else
        bad "external wrong-password 401 or single failed-login count did not verify (#3263)"
    fi
    assert_appliance_hostname_identity fixture-next "unaided reboot" "$pv_user" "$pv_pass"
    # The miner must return too (#796): its unit lives in /run and died with the reboot, so
    # only pithead-boot's local-miner leg — which runs after the slot commit above — can have
    # brought it back. The cached build makes this a re-render, not a recompile.
    local mtries2=0 miner_back=0
    while [ "$mtries2" -lt 24 ]; do
        if _ssh "systemctl is-active --quiet xmrig && pgrep -x xmrig >/dev/null"; then
            miner_back=1
            break
        fi
        sleep 10
        mtries2=$((mtries2 + 1))
    done
    if [ "$miner_back" -eq 1 ]; then
        ok "built-in miner returned after the reboot (boot path re-ran its setup)"
    else
        bad "the miner did not return after the reboot — its runtime unit was never re-rendered"
    fi

    _gate() { _ssh "cd /data/pithead && PITHEAD_BOOT_GATE=1 PITHEAD_ENGINE=podman ./pithead doctor --json >/dev/null 2>&1"; }
    # Healthy, mid initial sync with mining held (#35): the gate must COMMIT. A gate that rejected
    # this would never commit a fresh box — the over-tightening the sync-tolerant rule guards.
    if _gate; then
        ok "commit gate PASSES on the healthy stack (dashboard serving, node up, mining held for sync)"
    else
        bad "commit gate rejected a healthy still-syncing stack — a fresh box would never commit (over-tightened)"
    fi
    # Crash a revenue service: stop monerod. It stays down (restart:unless-stopped won't revive a
    # manual stop), so podman reports it exited — a chain node down. The gate must now REFUSE, so
    # pithead-boot would leave the slot uncommitted and A/B fallback would revert. A curl-only gate
    # PASSES here (the dashboard still answers) — that is the regression this leg catches.
    # By compose service, not name (#2556): an interrupted recreate leaves the node running as
    # "<id>_monerod", and a by-name stop that missed it judged the gate against a live node.
    local mcid
    mcid=$(_ssh "podman ps -q --filter label=com.docker.compose.service=monerod" 2>/dev/null | head -n1)
    if [ -z "$mcid" ] || ! _ssh "podman stop -t 5 $mcid >/dev/null 2>&1"; then
        bad "could not stop a running monerod (container '${mcid:-none}') — the commit-gate negative controls did not run"
    else
        if _gate; then
            bad "commit gate PASSED with monerod stopped — a mining-dead slot would self-commit (the curl-only gap)"
        else
            ok "commit gate REFUSES a slot whose monerod is down — left uncommitted, A/B fallback stays armed"
        fi
        # shellcheck disable=SC2154 # pv_user/pv_pass are set by the initial leg (phase-level locals).
        phase_provision_failed_doctor_regression "$pv_user" "$pv_pass"
    fi
    [ -z "$mcid" ] || _ssh "podman start $mcid >/dev/null 2>&1" || true
    unset -f _gate

    local jverdict jw0 jw1 jbytes0 jst jmu jun jkb jage
    jw0=$(date +%s)
    jbytes0=$(_ssh "$JOURNAL_BYTES_PROBE" 2>/dev/null | tr -d '\r\n ')
    sleep 300
    jw1=$(date +%s)
    {
        read -r jst
        read -r jmu
        read -r jun
        read -r jkb
        read -r jage
    } < <(_ssh "$JOURNAL_STATE_PROBE" 2>/dev/null | tr -d '\r')
    jverdict=$(journal_config_verdict "$jst" "$jmu" "$jun") && ok "$jverdict" || bad "$jverdict"
    jverdict=$(journal_window_verdict "$jbytes0" "$jkb" "$((jw1 - jw0))" "$(journal_cap_kib "$jmu" 2>/dev/null || echo 0)" "$jage" "provisioned stack") && ok "$jverdict" || bad "$jverdict"

}
