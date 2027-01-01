readonly PITHEAD_SUPPORT_DEFAULT_HOURS=72
readonly PITHEAD_SUPPORT_MAX_HOURS=168
readonly PITHEAD_SUPPORT_UNITS="pithead-boot.service pithead-boot-version.service pithead-address-watch.service pithead-miner-recovery.service dashboard.service caddy.service tor.service monerod.service tari.service p2pool.service xmrig-proxy.service docker-proxy.service docker-control.service xmrig.service rauc.service"
readonly PITHEAD_DIY_SUPPORT_UNITS="pithead-egress.service pithead-egress.timer pithead-lan-guard.service pithead-lan-hold.service pithead-lan.timer"

bundle_support_clamp_hours() {
    local h="$1"
    case "$h" in
    '' | *[!0-9]*)
        printf '%s' "$PITHEAD_SUPPORT_DEFAULT_HOURS"
        return 0
        ;;
    *[!0]*)
        h=${h#"${h%%[!0]*}"}
        ;;
    *) h=0 ;;
    esac
    [ "${#h}" -gt "${#PITHEAD_SUPPORT_MAX_HOURS}" ] && h="$PITHEAD_SUPPORT_MAX_HOURS"
    [ "$h" -lt 1 ] && h="$PITHEAD_SUPPORT_DEFAULT_HOURS"
    [ "$h" -gt "$PITHEAD_SUPPORT_MAX_HOURS" ] && h="$PITHEAD_SUPPORT_MAX_HOURS"
    printf '%s' "$h"
}

bundle_support_window() {
    PITHEAD_WIN_SINCE="$1" PITHEAD_WIN_UNTIL="$2" PITHEAD_WIN_HOURS="$3" python3 -I -c '
import os, re, sys
from datetime import datetime, timedelta, timezone

RFC3339 = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|z|[+-]\d\d:\d\d)$")


def parse(name, value):
    m = RFC3339.match(value.strip())
    if not m:
        sys.exit("%s %r is not an RFC 3339 time such as 2026-11-15T10:00:00Z" % (name, value))
    zone = "+00:00" if m.group(3) in "Zz" else m.group(3)
    frac = "." + (m.group(2) or ".")[1:].ljust(6, "0")[:6]
    try:
        return datetime.fromisoformat(m.group(1) + frac + zone).astimezone(timezone.utc)
    except ValueError:
        sys.exit("%s %r is not a valid time" % (name, value))


now = datetime.now(timezone.utc).replace(microsecond=0)
raw_since, raw_until = os.environ["PITHEAD_WIN_SINCE"], os.environ["PITHEAD_WIN_UNTIL"]
hours = int(os.environ["PITHEAD_WIN_HOURS"])
until = parse("end time", raw_until) if raw_until else now
if until > now:
    sys.exit("end time %s is in the future" % until.strftime("%Y-%m-%dT%H:%M:%SZ"))
since = parse("start time", raw_since) if raw_since else until - timedelta(hours=hours)
if since > until:
    sys.exit("start time %s is after end time %s" % (since.strftime("%Y-%m-%dT%H:%M:%SZ"), until.strftime("%Y-%m-%dT%H:%M:%SZ")))
print(since.strftime("%Y-%m-%dT%H:%M:%SZ"), until.strftime("%Y-%m-%dT%H:%M:%SZ"))
'
}

bundle_support_step_fail() {
    local tmp="$1" step="$2" kind="$3" why
    why=$(printf '%s' "$4" | bundle_redact_log | tr '\t\n' '  ' | cut -c1-200)
    printf '%s\t%s\t%s\t%s\n' "$step" "$kind" "$why" "${5:-0}" >>"$tmp/steps.tsv"
}

bundle_support_t() {
    if command -v timeout >/dev/null 2>&1; then timeout -k 5 15 "$@"; else "$@"; fi
}

bundle_redact_addrs() {
    sed -E \
        -e 's#[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]+)?#[redacted-ip]#g' \
        -e 's#([0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(/[0-9]+)?#[redacted-ip6]#g'
}

bundle_support_capture() {
    local tmp="$1" rel="$2" cap="$3" installed="$4" short="$5" since="$6" until="$7" prc
    shift 7
    local meta="$tmp/meta/${rel//\//__}.json" err="$tmp/err" runner=() filt=cat t0=$SECONDS
    local limit="${BUNDLE_STEP_LIMIT:-${PITHEAD_SUPPORT_STEP_TIMEOUT:-300}}" left
    if [ -n "${_BUNDLE_DEADLINE:-}" ]; then
        left=$((_BUNDLE_DEADLINE - SECONDS))
        if [ "$left" -le 0 ]; then
            bundle_support_step_fail "$tmp" "$rel" skipped "total time limit of ${PITHEAD_SUPPORT_TOTAL_TIMEOUT:-1500}s reached before this step ran" 0
            return 1
        fi
        [ "$limit" -gt "$left" ] && limit=$left
    fi
    command -v timeout >/dev/null 2>&1 && runner=(timeout -k 5 "$limit")
    [ -n "${BUNDLE_ADDR_REDACT:-}" ] && filt=bundle_redact_addrs
    mkdir -p "$tmp/bundle/$(dirname "$rel")" "$tmp/meta"
    "${runner[@]}" "$@" 2>"$err" </dev/null | bundle_redact_log | "$filt" |
        python3 -I "$tmp/cap.py" "$tmp/bundle/$rel" "$cap" "$meta" "$installed" "$short" "$since" "$until" &&
        prc=(0 0 0 0) || prc=("${PIPESTATUS[@]}")
    case "${prc[0]}" in
    124 | 137) bundle_support_step_fail "$tmp" "$rel" timeout "timed out after ${limit}s" $((SECONDS - t0)) ;;
    0)
        [ "${prc[1]}" -eq 0 ] && [ "${prc[2]}" -eq 0 ] && [ "${prc[3]}" -eq 0 ] ||
            bundle_support_step_fail "$tmp" "$rel" failed "the redaction or capture stage failed (exit ${prc[1]}/${prc[2]}/${prc[3]})" $((SECONDS - t0))
        ;;
    *)
        case " ${BUNDLE_OK_RC:-} " in
        *" ${prc[0]} "*) ;;
        *) bundle_support_step_fail "$tmp" "$rel" failed "exit ${prc[0]}: $(head -n1 "$err" 2>/dev/null)" $((SECONDS - t0)) ;;
        esac
        ;;
    esac
    [ "${prc[1]}" -eq 0 ] && [ "${prc[2]}" -eq 0 ] && [ "${prc[3]}" -eq 0 ] || return 1
}

bundle_support_jtime() {
    local t="${1%Z}"
    printf '%s UTC' "${t/T/ }"
}

bundle_support_units() {
    local installed unit flat units="$PITHEAD_SUPPORT_UNITS"
    is_appliance || units="$PITHEAD_DIY_SUPPORT_UNITS"
    installed=$( (bundle_support_t systemctl list-unit-files --type=service --type=timer --no-legend --no-pager 2>/dev/null || true) |
        awk '$1 ~ /^pithead/ || $2 == "generated" {print $1}' | sort -u)
    flat=" ${installed//$'\n'/ } "
    for unit in $installed; do printf '%s 1\n' "$unit"; done
    for unit in $units; do
        case "$flat" in *" $unit "*) ;; *) printf '%s 0\n' "$unit" ;; esac
    done
}

bundle_support_oldest_epoch() {
    local epoch
    epoch=$( (bundle_support_t journalctl -o short-unix --no-pager -q 2>/dev/null || true) | head -n1 | cut -d' ' -f1)
    epoch=${epoch%%.*}
    case "$epoch" in '' | *[!0-9]*) epoch="" ;; esac
    printf '%s' "$epoch"
}

bundle_support_container_logs() {
    local tmp="$1" cap="$2" since="$3" until="$4" engine name file names
    engine=$(container_engine)
    command -v "$engine" >/dev/null 2>&1 || {
        bundle_support_step_fail "$tmp" containers failed "container engine not found: $engine"
        return 0
    }
    names=$(bundle_support_t "$engine" ps -a --format '{{.Names}}' 2>"$tmp/err") || {
        bundle_support_step_fail "$tmp" containers failed "$engine ps exit $?: $(head -n1 "$tmp/err" 2>/dev/null | bundle_redact_addrs)"
        return 0
    }
    while read -r name; do
        file=$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '_')
        [ -n "$file" ] || continue
        bundle_support_capture "$tmp" "containers/$file.log" "$cap" 1 0 "$since" "$until" \
            sh -c 'exec "$1" logs --timestamps --since "$2" --until "$3" "$4" 2>&1' sh "$engine" "$since" \
            "$(date -u -d "$until + 1 second" +%Y-%m-%dT%H:%M:%SZ)" "$name" || true
    done <<<"$names"
}

bundle_support_podman_health_events() {
    local tmp="$1" cap="$2" since="$3" until="$4" until_plus="$5"
    if [ "$(container_engine)" != podman ] || ! command -v podman >/dev/null 2>&1; then
        bundle_support_step_fail "$tmp" podman-events failed "podman not available for health events"
        return 0
    fi
    bundle_support_capture "$tmp" "podman-events/health.log" "$cap" 1 0 "$since" "$until" \
        bash -c 'podman events --stream=false --since "$1" --until "$2" --filter event=health_status | awk "!/health_status=healthy/ { if (\$1 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ && \$2 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) { stamp=\$1 \"T\" \$2; out=stamp; for (i = 5; i <= NF; i++) out = out \" \" \$i; print out } else print }"; exit "${PIPESTATUS[0]}"' sh "$since" "$until_plus" || true
}

bundle_support_collect() {
    local outdir="$1" since="$2" until="$3" ts out tmp unit installed rc=0
    local file_cap="${PITHEAD_SUPPORT_MAX_BYTES_PER_FILE:-16777216}"
    local total_cap="${PITHEAD_SUPPORT_MAX_TOTAL_BYTES:-67108864}"
    local eff_since="$since" jmode=ok jwhy="" short=0 oldest_epoch="" oldest_iso="" since_epoch until_epoch jsince juntil
    mkdir -p "$outdir" || return 1
    chmod 700 "$outdir" 2>/dev/null || true
    ts=$(date -u +%Y%m%dT%H%M%SZ)
    out="$outdir/support-bundle-$ts.zip"
    tmp=$(mktemp -d "$outdir/.support.XXXXXXXX") || return 1
    trap 'rm -rf "$tmp"; exit 130' INT TERM HUP
    mkdir -p "$tmp/bundle/logs" "$tmp/bundle/journal" "$tmp/meta"
    bundle_support_cap_py >"$tmp/cap.py"
    bundle_support_pack_py >"$tmp/pack.py"
    : >"$tmp/steps.tsv"
    { bundle_support_read_py && bundle_support_snap_py; } >"$tmp/snap.py"
    _BUNDLE_DEADLINE=$((SECONDS + ${PITHEAD_SUPPORT_TOTAL_TIMEOUT:-1500}))
    since_epoch=$(date -u -d "$since" +%s 2>/dev/null) || since_epoch=0
    until_epoch=$(date -u -d "$until" +%s 2>/dev/null) || until_epoch=0

    local jd="" jcfg=""
    command -v journalctl >/dev/null 2>&1 || jmode=absent
    if [ "$jmode" = ok ] && ! is_appliance && jwhy=$(bundle_support_journal_unreadable); then
        jmode=unreadable
    fi
    if [ "$jmode" != absent ]; then
        oldest_epoch=$(bundle_support_oldest_epoch)
        if [ -n "$oldest_epoch" ]; then
            oldest_iso=$(date -u -d "@$oldest_epoch" +%Y-%m-%dT%H:%M:%SZ)
            if [ "$oldest_epoch" -gt "$since_epoch" ]; then
                short=1
                eff_since="$oldest_iso"
                [ "$oldest_epoch" -gt "$until_epoch" ] && eff_since="$until"
            fi
        fi
        jd=$(bundle_support_t journalctl --disk-usage 2>&1 | bundle_redact_log | head -n1 || true)
    fi
    jcfg=$( (bundle_support_t systemd-analyze cat-config systemd/journald.conf 2>/dev/null ||
        cat /etc/systemd/journald.conf /etc/systemd/journald.conf.d/*.conf 2>/dev/null || true) |
        grep -vE '^[[:space:]]*(#|;|$)' | bundle_redact_log || true)
    jsince=$(bundle_support_jtime "$eff_since")
    juntil=$(bundle_support_jtime "$(date -u -d "$until + 1 second" +%Y-%m-%dT%H:%M:%SZ)")

    {
        echo "window_requested=$since/$until"
        echo "window_effective=$eff_since/$until"
        echo "collected=$(date -u +%FT%TZ)"
        echo "pithead ${PITHEAD_VERSION:-unknown}"
        uname -a
        echo
        [ -r /etc/os-release ] && cat /etc/os-release
        echo
        bundle_support_t df -h / /data 2>/dev/null
        echo
        bundle_support_t free -h 2>/dev/null
    } 2>&1 | bundle_redact_log >"$tmp/bundle/host.txt"

    if is_appliance; then
        _BS_CAP=$file_cap _BS_SINCE=$eff_since _BS_UNTIL=$until _BS_SINCE_EPOCH=$since_epoch _BS_UNTIL_EPOCH=$until_epoch
        bundle_support_snapshots "$tmp"
    fi

    if [ "$jmode" = unreadable ]; then
        printf 'journal not readable by this user — no journal entries collected\n' >"$tmp/bundle/journal.txt"
        bundle_support_step_fail "$tmp" journal failed "journal not readable: $jwhy"
    elif [ "$jmode" = ok ]; then
        local jargs=(--since "$jsince" --until "$juntil" --no-pager --utc --output=short-iso)
        if is_appliance; then
            bundle_support_capture "$tmp" journal/all.log "$file_cap" 1 "$short" "$eff_since" "$until" \
                journalctl "${jargs[@]}" || true
            bundle_support_capture "$tmp" journal/kernel.log "$file_cap" 1 "$short" "$eff_since" "$until" \
                sh -c 'boots=$(journalctl --list-boots --no-pager 2>/dev/null | awk "\$1 ~ /^-?[0-9]+\$/ {print \$1}"); rc=0; for b in ${boots:-0}; do o=$(journalctl -k -b "$b" "$@") || rc=1; case "$o" in "" | "-- No entries --") ;; *) printf -- "-- Boot %s --\\n%s\\n" "$b" "$o" ;; esac; done; exit $rc' sh "${jargs[@]}" || true
            bundle_support_capture "$tmp" journal/boots.txt "$file_cap" 1 0 "$eff_since" "$until" \
                journalctl --list-boots --no-pager || true
        fi
        while read -r unit installed; do
            [ -n "$unit" ] || continue
            bundle_support_capture "$tmp" "logs/$unit.log" "$file_cap" "$installed" "$short" "$eff_since" "$until" \
                journalctl -u "$unit" "${jargs[@]}" || true
        done < <(bundle_support_units)
        if is_appliance; then
            bundle_support_container_logs "$tmp" "$file_cap" "$eff_since" "$until"
            bundle_support_podman_health_events "$tmp" "$file_cap" "$since" "$until" "$(date -u -d "$until + 1 second" +%Y-%m-%dT%H:%M:%SZ)"
            grep -hEi 'bootstrap|circuit' "$tmp/bundle/containers/tor.log" "$tmp/bundle/logs/tor.service.log" 2>/dev/null \
                >"$tmp/bundle/tor.txt" || true
            [ -s "$tmp/bundle/tor.txt" ] ||
                printf 'no tor bootstrap or circuit lines in the window\n' >"$tmp/bundle/tor.txt"
        fi
    else
        printf 'journalctl not present — no journal entries collected\n' >"$tmp/bundle/journal.txt"
        bundle_support_step_fail "$tmp" journal failed "journalctl not present"
    fi

    if ! is_appliance; then
        bundle_support_diy_collect "$tmp" "$file_cap" "$since" "$until" \
            "$(date -u -d "$until + 1 second" +%Y-%m-%dT%H:%M:%SZ)"
    fi

    if [ -n "${CONFIG_FILE:-}" ] && [ -f "$CONFIG_FILE" ]; then
        [ -f "$tmp/scratch/masked/config.json" ] || render_masked_config "$tmp/scratch" >/dev/null 2>&1 || true
        if [ -f "$tmp/scratch/masked/config.json" ]; then
            bundle_mask_config <"$tmp/scratch/masked/config.json" |
                jq 'def j: if type=="object" then with_entries(.value |= j) elif type=="array" then map(j) else null end; j' 2>/dev/null |
                bundle_redact_log >"$tmp/bundle/config.shape.json" || true
        fi
    fi

    jq -n \
        --arg rs "$since" --arg ru "$until" --arg es "$eff_since" --arg oldest "$oldest_iso" \
        --argjson short "$short" --arg jd "$jd" --arg jcfg "$jcfg" \
        --arg ver "${PITHEAD_VERSION:-unknown}" --arg at "$(date -u +%FT%TZ)" \
        --argjson fcap "$file_cap" --argjson tcap "$total_cap" \
        --argjson lstep "${PITHEAD_SUPPORT_STEP_TIMEOUT:-300}" --argjson lsnap "${PITHEAD_SUPPORT_SNAP_TIMEOUT:-20}" --argjson ldoc "${PITHEAD_SUPPORT_DOCTOR_TIMEOUT:-90}" \
        --argjson ltotal "${PITHEAD_SUPPORT_TOTAL_TIMEOUT:-1500}" '{
            manifest_version: 1,
            pithead_version: $ver,
            collected_at: $at,
            window: {
                requested: {since: $rs, until: $ru},
                effective: {since: $es, until: $ru},
                oldest_retained_entry: (if $oldest == "" then null else $oldest end),
                journal_short: ($short == 1)
            },
            limits: {journal_step_seconds: $lstep, snapshot_step_seconds: $lsnap, doctor_step_seconds: $ldoc, total_seconds: $ltotal},
            journald: {disk_usage: $jd, effective_settings: ($jcfg | split("\n") | map(select(. != "")))},
            size_policy: {
                per_file_cap_bytes: $fcap,
                total_cap_bytes: $tcap,
                keeps: "each boot of a capped journal file keeps its oldest quarter and newest three quarters of an equal share of the cap; routine podman health, API and exec lines are collapsed to a count per hour; a marker line names what was dropped and the manifest lists the dropped time ranges"
            }
        }' >"$tmp/info.json" || rc=1
    [ "$rc" -eq 0 ] &&
        PITHEAD_PACK_CAPDIR="$tmp" python3 -I "$tmp/pack.py" "$tmp/bundle" "$tmp/meta" "$tmp/info.json" "$tmp/steps.tsv" "$tmp/bundle.zip" "$total_cap" || rc=1
    [ "$rc" -eq 0 ] && chmod 600 "$tmp/bundle.zip" && mv -f "$tmp/bundle.zip" "$out" || rc=1
    rm -rf "$tmp"
    trap - INT TERM HUP
    [ "$rc" -eq 0 ] || return 1
    printf '%s\n' "$out"
}

bundle_support_cli_window() {
    local usage="$1" hours="" since="" until=""
    shift
    while [ "$#" -gt 0 ]; do
        [ "$#" -ge 2 ] || error "$usage"
        case "$1" in
        --hours) hours=$(bundle_support_clamp_hours "$2") ;;
        --since) since="$2" ;;
        --until) until="$2" ;;
        *) error "$usage" ;;
        esac
        shift 2
    done
    BUNDLE_WINDOW=$(bundle_support_window "$since" "$until" "${hours:-$PITHEAD_SUPPORT_DEFAULT_HOURS}" 2>&1) || error "$BUNDLE_WINDOW"
}

recovery_bundle() {
    local outdir arch usage="Usage: pithead recovery-bundle [--hours N] [--since TIME] [--until TIME]"
    bundle_support_cli_window "$usage" "$@"
    command -v journalctl >/dev/null 2>&1 ||
        error "recovery-bundle needs the appliance journal. On a host with a container engine use: $0 support-bundle"
    outdir="${PITHEAD_RECOVERY_BUNDLE_DIR:-/data/pithead/support-bundles}"
    # shellcheck disable=SC2086
    arch=$(bundle_support_collect "$outdir" $BUNDLE_WINDOW) ||
        error "Could not collect a support bundle — nothing was written."
    log "Support bundle written: $arch"
}
