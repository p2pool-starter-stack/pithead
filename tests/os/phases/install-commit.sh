# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
_read_genv() { _ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' '; }
_genv_field() { printf '%s' "$1" | grep -oE "(^| )$2=[^ ]*" | tail -1 | cut -d= -f2; }
_rauc_status() { _ssh "rauc status 2>&1" 2>/dev/null | sed -E 's/\x1b\[[0-9;]*[a-zA-Z]//g'; }
_assert_rauc_committed() {
    local label="$1" rstatus
    rstatus=$(_rauc_status)
    if printf '%s' "$rstatus" | grep -q "^Activated: *rootfs\." &&
        printf '%s' "$rstatus" | grep -A2 -F ", booted)" | grep -q "boot status: good"; then
        ok "rauc status reports the booted slot committed $label (#2352): $(printf '%s' "$rstatus" | grep -E '^Activated|booted\)|boot status')"
    else
        bad "rauc status does not report a committed booted slot $label, both slots read bad on the hardware run (#2352): $(printf '%s' "$rstatus" | tr '\n' ' ' | cut -c1-600)"
    fi
}
_phase_install_commit() {
    info "phase: installed-disk commit (#2352 — seed, deferred first commit, one unaided reboot)"

    # The seed proof: A_OK/B_OK, not A_TRY — GRUB unconditionally marks A_TRY=1 the instant it
    # ATTEMPTS slot A, which already happened by the time SSH answers, seed or no seed.
    local genv
    genv=$(_read_genv)
    if [ "$(_genv_field "$genv" MEDIA)" = internal ]; then
        ok "installed target records internal media in the real grubenv"
    else
        bad "installed target did not record internal media in the real grubenv"
    fi
    if [ "$(_genv_field "$genv" A_OK)" = 1 ] && [ "$(_genv_field "$genv" B_OK)" = 0 ]; then
        ok "pithead-install seeded the installed disk's grubenv good before any boot gate ran (#2352): $genv"
    else
        bad "installed disk's grubenv is not seeded good on first boot — pithead-install's seed did not survive (#2352): ${genv:-unreadable}"
    fi
    info "rauc status right after install: $(_rauc_status | tr '\n' ' ' | cut -c1-600)"

    # Boot 1 settling means firstboot consumed the preseed and brought the stack up headlessly —
    # by design (see header) pithead-boot does NOT also run this same boot.
    if provisioning_settled 900; then
        ok "boot 1 (headless provisioning) settled ($(provisioning_state))"
    else
        bad "boot 1 (headless provisioning) never settled ($(provisioning_state))"
    fi

    # ---- one unaided reboot: THIS is the boot that must commit -----------------------------
    # config.json exists now, so pithead-boot's condition should hold; its health gate must run
    # and call `rauc status mark-good`. No hands on it — _reboot_wait is the same primitive
    # provision-reboot.sh uses for the provisioned-machine reboot leg.
    # A dead guest here cannot answer anything below (or the reinstall leg that follows) — return
    # instead of piling up confusing SSH-timeout failures on a connection that is already gone,
    # the same choice provision-reboot.sh makes on its own reboot leg.
    _reboot_wait reboot 300 || {
        bad "installed system never returned from the unaided reboot"
        return 1
    }
    local rootdev
    rootdev=$(_ssh "lsblk -no PKNAME \$(findmnt -no SOURCE /)" | head -1)
    if [ "$rootdev" = "vda" ]; then
        ok "the unaided reboot stayed on the target disk (vda)"
    else
        bad "the unaided reboot landed on '${rootdev:-unknown}' — expected the target disk (vda)"
    fi
    if provisioning_settled 900; then
        ok "boot 2 (pithead-boot's own first chance) settled ($(provisioning_state))"
    else
        bad "boot 2 never settled ($(provisioning_state))"
    fi
    # rauc status, not grubenv, is the pass/fail oracle (see header) — polled the same way
    # provision-reboot.sh polls grubenv, because mark-good can lag settling by a beat.
    local tries=0 rstatus=""
    while [ "$tries" -lt 18 ]; do
        rstatus=$(_rauc_status)
        printf '%s' "$rstatus" | grep -q "^Activated: *rootfs\." && break
        sleep 10
        tries=$((tries + 1))
    done
    _assert_rauc_committed "after boot 2 (the unaided reboot)"
    info "grubenv after boot 2: $(_read_genv)"
}
