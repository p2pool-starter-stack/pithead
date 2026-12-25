# shellcheck shell=bash
# Shared by tests/os/image-upgrade-bundle.sh, which runs in its own process, and the phases.
image_upgrade_input_failure() { # <sub-step> <redacted-command> <exit-status>
    printf 'image-upgrade input failure: sub-step=%s command="%s" exit=%s\n' "$1" "$2" "$3" >&2
    return "$3"
}

# The guest may not resolve a name the test host can, so it only ever gets the address.
remote_node_v4() { # <name-or-literal>
    local address
    address="$(getent ahostsv4 "$1" 2>/dev/null | awk 'NR == 1 { print $1 }')"
    [[ "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && printf '%s\n' "$address"
}
