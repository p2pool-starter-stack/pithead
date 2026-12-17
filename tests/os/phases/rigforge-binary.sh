# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
_rigforge_binary_state() {
    _ssh "f=\$(ls $1/bin/rigforge-*-unknown-linux-musl 2>/dev/null | head -n 1); if [ -z \"\$f\" ]; then echo absent; else printf '%s %s\n' \"\$(sha256sum \"\$f\" | cut -d' ' -f1)\" \"\${f##*/}\"; fi" 2>/dev/null | tr -d '\r'
}

_rig_rust_row() {
    local state pin bin version out rc
    state=$(_rigforge_binary_state /data/rigforge)
    pin=$(_ssh 'cat /opt/rigforge/RIGFORGE_REF' 2>/dev/null | tr -d '\r')
    case "$state" in
    absent)
        ok "RigForge Rust implementation did not run: no binary installed under /data/rigforge/bin at the baked pin (${pin:-unknown})"
        ;;
    [0-9a-f]*" rigforge-"*)
        bin="/data/rigforge/bin/${state#* }"
        version=$(_ssh "$bin --version" 2>/dev/null | tr -d '\r' | head -n 1)
        out=$(_ssh "RIGFORGE_IMPL=rust /data/rigforge/rigforge.sh version 2>&1; echo rc=\$?" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
        rc="${out##*rc=}"
        rc="${rc// /}"
        if [ "$rc" = "0" ] && [ -n "$version" ]; then
            ok "RigForge ran with RIGFORGE_IMPL=rust on the installed binary (version: $version, pin ${pin:-unknown})"
        else
            bad "RigForge with RIGFORGE_IMPL=rust failed on the installed binary (version: ${version:-unreadable}, output: $out)"
        fi
        ;;
    *)
        bad "could not read the installed RigForge binary state (got '${state}')"
        ;;
    esac
}

_image_upgrade_rigforge_binary_row() {
    local baked installed
    baked=$(_rigforge_binary_state /opt/rigforge)
    installed=$(_rigforge_binary_state /data/rigforge)
    if [ -n "$baked" ] && [ "$baked" = "$installed" ]; then
        ok "the booted candidate image's installed RigForge binary state matches its baked state (${baked%% *})"
    else
        bad "the booted candidate image's installed RigForge binary state '${installed:-unreadable}' differs from its baked state '${baked:-unreadable}'"
    fi
}
