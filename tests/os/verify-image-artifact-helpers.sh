# shellcheck shell=bash
# Sourced artifact-reference helpers for verify-image.sh and their focused self-tests.

# Write the compose file named by the image's COMPOSE_SOURCE stamp (#1215): the tree's copy for
# `tree`, the staged commit's copy for `tag NAME SHA`, or the shipped file after verifying its
# `file sha256:HASH` stamp. Missing or malformed stamps fail closed.
compose_reference() { # <image-root> <out-file>
    local kind tag sha extra trailing file
    {
        read -r kind tag sha extra || return 1
        if IFS= read -r trailing || [ -n "$trailing" ]; then return 1; fi
    } 2>/dev/null <"$1/opt/pithead/COMPOSE_SOURCE" || return 1
    case "$kind" in
    tree) [ -z "$tag$sha$extra" ] && cp ./docker-compose.yml "$2" || return 1 ;;
    tag) [ -n "$sha" ] && [ -z "$extra" ] && [ "$tag" = "v$(tr -d ' \t\r\n' <"$1/opt/pithead/VERSION")" ] && git show "$sha:docker-compose.yml" >"$2" 2>/dev/null || return 1 ;;
    file)
        file="${PITHEAD_OS_COMPOSE_FILE:-}"
        [[ "$tag" =~ ^sha256:[0-9a-f]{64}$ ]] && [ -z "$sha$extra" ] && [ -f "$file" ] && [ ! -L "$file" ] || return 1
        cp "$file" "$2" || return 1
        [ "$(sha256sum "$2" 2>/dev/null | cut -d' ' -f1)" = "${tag#sha256:}" ] || {
            rm -f "$2"
            return 1
        }
        ;;
    *) return 1 ;;
    esac
}

compose_matches_source() { # <image-root> <reference-file>
    local actual="$2.actual" rc suffix expected_count pinned_count
    for suffix in tor monero p2pool xmrig-proxy dashboard; do
        expected_count="$(grep -oE "pithead-${suffix}:[^[:space:]@]+" "$2" | wc -l)"
        pinned_count="$(grep -oE "pithead-${suffix}:[^[:space:]@]+@sha256:[0-9a-f]{64}" "$1/opt/pithead/docker-compose.yml" | wc -l)"
        [ "$expected_count" -gt 0 ] && [ "$expected_count" = "$pinned_count" ] || return 1
    done
    sed -E '/pithead-(tor|monero|p2pool|xmrig-proxy|dashboard):/s/@sha256:[0-9a-f]{64}//' "$1/opt/pithead/docker-compose.yml" >"$actual" || return 1
    cmp -s "$actual" "$2"
    rc=$?
    rm -f "$actual"
    return "$rc"
}

# pithead-data-reset runs these behind `|| true`, so both must be baked into the image (#1069 W11).
data_reset_repair_tools_present() { # <image-root> — 0 iff both tools are executable
    local root="$1"
    { [ -x "$root/usr/sbin/e2fsck" ] || [ -x "$root/sbin/e2fsck" ]; } &&
        { [ -x "$root/usr/sbin/mkfs.ext4" ] || [ -x "$root/sbin/mkfs.ext4" ]; }
}

package_absent() { # <image-root> <package> — 0 iff a readable dpkg status has no exact package stanza
    local status="$1/var/lib/dpkg/status" rc=0
    [ -f "$status" ] && [ -s "$status" ] || return 1
    awk -v wanted="$2" 'BEGIN { RS=""; FS="\n" }
        { package = status = field = 0
          for (i = 1; i <= NF; i++) {
              if ($i ~ /^[A-Za-z0-9][A-Za-z0-9-]*:($| )/) field = 1
              else if ($i !~ /^[ \t]/ || !field) malformed = 1
              if ($i ~ /^Package: /) {
                  package++
                  if ($i !~ /^Package: [a-z0-9][a-z0-9+.-]*$/) malformed = 1
                  if ($i == "Package: " wanted) found = 1
              }
              if ($i ~ /^Status: /) {
                  status++
                  if ($i !~ /^Status: [a-z-]+ [a-z-]+ [a-z-]+$/) malformed = 1
              }
          }
          if (package != 1 || status != 1) malformed = 1 }
        END { exit malformed || !NR ? 2 : found ? 1 : 0 }' "$status" || rc=$?
    [ "$rc" -eq 0 ]
}

# Compare the final exact wizard implementation in a single-image `docker save` archive. The Python
# helper streams archive members without extracting paths and applies declared layers in order.
wizard_server_matches() { # <container-archive> <expected-server.py>
    local helper_dir
    helper_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    python3 "$helper_dir/check-wizard-archive.py" "$1" "$2"
}

rigforge_rust_seed_ok() {
    local dir="$1/opt/rigforge/prebuilt/rust" want version
    [ -e "$dir" ] || return 0
    want=$(cat "$dir/.sha256" 2>/dev/null)
    version=$(tr -d ' \t\r\n' 2>/dev/null <"$1/opt/rigforge/VERSION")
    [ -x "$dir/rigforge" ] && [ -n "$version" ] && [[ "$want" =~ ^[0-9a-f]{64}$ ]] &&
        [ "$(sha256sum "$dir/rigforge" | cut -d' ' -f1)" = "$want" ] &&
        grep -q "^ref=[0-9a-f]\{40\} version=$version asset=.* sha256=$want\$" "$dir/.stamp" &&
        [ "$(stat -c %a "$dir/rigforge")" = 755 ]
}
