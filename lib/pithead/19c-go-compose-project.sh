_compose_project_name_go() {
    local binary file="${ENV_FILE:-.env}" mode=missing override=0 producer_rc=0
    local project warning verdict helper_rc extra
    binary=$(_pithead_impl_go_binary) || return 125
    if builtin shopt -q nocasematch; then return 125; fi
    if [ "${COMPOSE_PROJECT_NAME+x}" = x ]; then
        override=1
    elif [ -e "$file" ]; then
        [ -f "$file" ] || return 125
        case "$file" in -*) return 125 ;; esac
        mode="file"
    fi
    {
        IFS= read -r -d '' project && IFS= read -r -d '' warning && IFS= read -r -d '' verdict &&
            IFS= read -r -d '' helper_rc && [ "$helper_rc" = 0 ] &&
            { ! IFS= read -r -d '' extra && [ -z "$extra" ]; }
    } < <(
        helper_rc=0
        {
            if [ "$mode" = file ]; then
                command cat -- "$file" 2>/dev/null || producer_rc=$?
            fi
            printf '\0%d\0%s\0%s\0%d\0' "$override" "${COMPOSE_PROJECT_NAME:-}" "$mode" "$producer_rc"
        } | PITHEAD_GO_HELPER=config-compose-project "$binary" 2>/dev/null || helper_rc=$?
        printf '%d\0' "$helper_rc"
    ) || return 125
    if [ "$verdict" = 0 ] && [ -z "$warning" ] && [[ "$project" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
        printf '%s' "$project"
    elif [ "$verdict" = 1 ] && [ -z "$project" ]; then
        case "$warning" in
        "Use one literal COMPOSE_PROJECT_NAME assignment in the environment file." | \
            "COMPOSE_PROJECT_NAME must be a literal lowercase Compose project name.")
            warn "$warning"
            return 1
            ;;
        *) return 125 ;;
        esac
    else
        return 125
    fi
}
