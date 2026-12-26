GNU_FEATURES=()

coreutils_banner() {
    stat --version 2>/dev/null | head -n 1
}

detect_coreutils() {
    GNU_FEATURES=()
    local d du_out
    d=$(mktemp -d) || return 1
    printf 'x' >"$d/s" || {
        rm -rf -- "$d"
        return 1
    }

    stat -Lc '%u %s %a' -- "$d" 2>/dev/null | grep -Eq '^[0-9]+ [0-9]+ [0-9]+$' ||
        GNU_FEATURES+=('stat -c/-Lc')
    printf 'x' >"$d/s2" && ln -s "$d" "$d/dirlink" &&
        mv -fT -- "$d/s2" "$d/dirlink" 2>/dev/null && [ "$(cat "$d/dirlink")" = x ] ||
        GNU_FEATURES+=('mv -T')
    printf 'keep' >"$d/a" && printf 'lose' >"$d/b" && mv -n -- "$d/b" "$d/a" 2>/dev/null
    [ "$(cat "$d/a")" = keep ] && [ -f "$d/b" ] || GNU_FEATURES+=('mv -n')
    mkdir -p "$d/src/sub" && touch "$d/src/f" && ln -s f "$d/src/sub/l" &&
        cp -a -- "$d/src" "$d/dst" && [ -L "$d/dst/sub/l" ] && [ -f "$d/dst/f" ] ||
        GNU_FEATURES+=('cp -a')
    ln -s "$d/a" "$d/rd" && cp --remove-destination -- "$d/src/f" "$d/rd" 2>/dev/null &&
        [ ! -L "$d/rd" ] || GNU_FEATURES+=('cp --remove-destination')
    printf 'x' >"$d/p600" && chmod 600 "$d/p600" && cp -p -- "$d/p600" "$d/pnew" &&
        [ "$(stat -c '%a' "$d/pnew" 2>/dev/null)" = 600 ] || GNU_FEATURES+=('cp -p')
    ln -s f "$d/cnp" && cp -p --no-dereference "$d/cnp" "$d/cnp2" 2>/dev/null &&
        [ -L "$d/cnp2" ] || GNU_FEATURES+=('cp --no-dereference')
    printf 'x' >"$d/lp" && ln -s lp "$d/lpsl" && ln -P -- "$d/lpsl" "$d/lphl" 2>/dev/null &&
        [ -L "$d/lphl" ] || GNU_FEATURES+=('ln -P')
    [ "$(printf 'abcd' | head -c 2)" = ab ] || GNU_FEATURES+=('head -c')
    [ "$(printf 'v1.10\nv1.9\n' | sort -V | head -n 1)" = v1.9 ] || GNU_FEATURES+=('sort -V')
    [ "$(printf 'b\0a\0' | sort -z | tr '\0' ' ')" = 'a b ' ] || GNU_FEATURES+=('sort -z')
    du_out=$(du -sck -- "$d" 2>/dev/null) || du_out=
    grep -Eq '^[0-9]+[[:space:]]' <<<"${du_out%%$'\n'*}" ||
        GNU_FEATURES+=('du -sk')
    realpath -m -- "$d/nope/deeper" 2>/dev/null | grep -q '/nope/deeper$' ||
        GNU_FEATURES+=('realpath -m')
    realpath -ms -- "$d/s/../nope2" 2>/dev/null | grep -q '/nope2$' ||
        GNU_FEATURES+=('realpath -ms')
    realpath -e -- "$d/s" >/dev/null 2>&1 || GNU_FEATURES+=('realpath -e')
    readlink -f -- "$d/nope" 2>/dev/null | grep -q '/nope$' || GNU_FEATURES+=('readlink -f')
    [ "$(date -u -d '2026-01-01T00:00:00Z' +%s 2>/dev/null)" = 1767225600 ] &&
        [ "$(date -u -d '2026-01-01T00:00:00Z + 1 second' +%s 2>/dev/null)" = 1767225601 ] &&
        [ "$(date -u -d @0 +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" = 1970-01-01T00:00:00Z ] ||
        GNU_FEATURES+=('date -d')
    ! command -v timeout >/dev/null 2>&1 || timeout -k 1 5 true 2>/dev/null ||
        GNU_FEATURES+=('timeout -k')
    ! command -v nproc >/dev/null 2>&1 || nproc 2>/dev/null | grep -Eq '^[1-9][0-9]*$' ||
        GNU_FEATURES+=('nproc')
    rm -rf -- "$d"
    return 0
}

check_coreutils() {
    echo ""
    echo "Coreutils:"
    local cu_banner
    cu_banner=$(coreutils_banner)
    [ -n "$cu_banner" ] || cu_banner="coreutils implementation unknown"
    local cu_probe=0
    detect_coreutils || cu_probe=$?
    if [ "$cu_probe" = 0 ] && [ "${#GNU_FEATURES[@]}" -eq 0 ]; then
        dr_ok coreutils "$cu_banner — all file-utility behaviors pithead needs behave as expected."
    elif [ "$cu_probe" = 0 ]; then
        dr_warn_surface coreutils "coreutils: $cu_banner — missing: ${GNU_FEATURES[*]}. pithead needs these behaviors; if this host runs a non-GNU coreutils replacement, install GNU coreutils ('sudo apt-get install -y coreutils') and re-run '$0 doctor'." \
            "coreutils: $cu_banner — missing behaviors pithead needs: ${GNU_FEATURES[*]}. Contact support."
    else
        dr_warn_surface coreutils "coreutils: $cu_banner — the behavior probe could not run (no writable temp directory?)." \
            "coreutils: the behavior probe could not run on this machine."
    fi
}
