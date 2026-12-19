os_download_lock_file() { printf '%s/.download.lock' "$(os_update_staging_dir)"; }
os_download_request_file() { printf '%s/.download-request' "$(os_update_staging_dir)"; }

os_download_running() {
    command -v flock >/dev/null 2>&1 || return 1
    local lock
    lock=$(os_download_lock_file)
    mkdir -p "$(dirname "$lock")" 2>/dev/null || return 1
    ! (
        exec 9>"$lock"
        flock -n 9
    ) 2>/dev/null
}

os_download_request_id() {
    local id
    id=$(cat "$(os_download_request_file)" 2>/dev/null) || id=""
    [[ "$id" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || id=""
    printf '%s' "$id"
}

os_download_launch() {
    command -v systemd-run >/dev/null 2>&1 || return 1
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet pithead-os-download.service 2>/dev/null; then
        return 0
    fi
    systemd-run --quiet --no-block --collect --unit=pithead-os-download \
        --description="pithead OS update download" \
        --working-directory="$PWD" --setenv="PITHEAD_ENGINE=$(container_engine)" \
        "$PWD/pithead" os-download-run >/dev/null 2>&1
}

os_download_resume() {
    is_appliance || return 0
    local cdir
    cdir=$(env_get CONTROL_DIR 2>/dev/null) || cdir=""
    [ -n "$cdir" ] || cdir="$PWD/data/control"
    [ "$(jq -r '.step // ""' "$cdir/results/os-update-state.json" 2>/dev/null)" = "downloading" ] || return 0
    os_download_launch || warn "Could not resume the interrupted OS update download."
}

os_download_progress() {
    local cdir="$1" tag="$2" bytes="$3" size="$4" rid
    os_state_write "$cdir" "$(jq -n --arg v "$tag" --argjson b "$bytes" --argjson t "$size" \
        '{step:"downloading",version:$v,bytes:$b,total:$t,ts:(now|floor)}')"
    rid=$(os_download_request_id)
    [ -z "$rid" ] || control_write_result "$cdir/results" "$rid" "$(jq -n --arg v "$tag" --argjson b "$bytes" --argjson t "$size" --argjson r "${5:-0}" \
        '{status:"downloading",version:$v,bytes:$b,total:$t,resumed_from:$r,ts:(now|floor)}')"
}

os_download_fail() {
    local cdir="$1" rid
    os_state_write "$cdir" "$(jq -n --arg v "$2" --argjson b "$3" --argjson t "$4" --arg e "$5" \
        '{step:"idle",version:$v,outcome:"failed",bytes:$b,total:$t,error:$e,ts:(now|floor)}')"
    rid=$(os_download_request_id)
    [ -z "$rid" ] || control_write_result "$cdir/results" "$rid" "$(jq -n --arg e "$5" '{status:"failed",error:$e,ts:(now|floor)}')"
    control_audit "$cdir/audit/control.log" "$rid" "host" "os-download" "failed"
}

os_download_done() {
    local cdir="$1" rid
    os_state_write "$cdir" "$(jq -n --arg v "$2" --argjson b "$3" --argjson t "$4" \
        '{step:"downloaded",version:$v,bytes:$b,total:$t,ts:(now|floor)}')"
    rid=$(os_download_request_id)
    [ -z "$rid" ] || control_write_result "$cdir/results" "$rid" "$(jq -n --arg v "$2" --argjson b "$3" --argjson r "$5" \
        '{status:"downloaded",version:$v,bytes:$b,resumed_from:$r,ts:(now|floor)}')"
    control_audit "$cdir/audit/control.log" "$rid" "host" "os-download" "downloaded"
}

control_os_download() {
    local file="$1" id="$2" actor="$3" cdir="$4"
    control_os_gate "$cdir" "$id" "$actor" "os-download" || return 0
    control_audit "$cdir/audit/control.log" "$id" "$actor" "os-download" "started"
    local osdir tagf tag size proposed final part have=0 running_tag
    osdir=$(os_update_staging_dir)
    tagf=$(os_update_target_file)
    tag=$(jq -r '.tag // ""' "$tagf" 2>/dev/null) || tag=""
    size=$(jq -r '.size // 0' "$tagf" 2>/dev/null) || size=0
    if ! os_release_tag_valid "$tag"; then
        control_os_refuse "$cdir" "$id" "$actor" "os-download" rejected "no update target is known — check for updates first."
        return 0
    fi
    proposed=$(jq -r '.version // ""' "$file")
    if [ "$proposed" != "$tag" ]; then
        control_os_refuse "$cdir" "$id" "$actor" "os-download" rejected "requested version ${proposed:-none} is not the checked release ($tag) — check for updates first, then retry."
        return 0
    fi
    if [ "$tag" = "v$(os_running_version)" ]; then
        control_os_refuse "$cdir" "$id" "$actor" "os-download" rejected "already on $tag, nothing to update."
        return 0
    fi
    mkdir -p "$osdir"
    final="$osdir/pithead-os-$tag.raucb"
    part="$final.partial"
    if os_download_running; then
        running_tag=$(jq -r '.version // ""' "$cdir/results/os-update-state.json" 2>/dev/null) || running_tag=""
        if [ "$running_tag" != "$tag" ]; then
            control_os_refuse "$cdir" "$id" "$actor" "os-download" rejected "a download of ${running_tag:-another release} is already running — wait for it to end, then retry."
            return 0
        fi
        printf '%s' "$id" >"$(os_download_request_file)"
        [ -f "$part" ] && have=$(wc -c <"$part" | tr -d ' ')
        control_write_result "$cdir/results" "$id" "$(jq -n --arg v "$tag" --argjson b "$have" --argjson t "$size" \
            '{status:"downloading",version:$v,bytes:$b,total:$t,ts:(now|floor)}')"
        return 0
    fi
    find "$osdir" -maxdepth 1 -name 'pithead-os-*.raucb*' \
        ! -name "pithead-os-$tag.raucb" ! -name "pithead-os-$tag.raucb.partial" -delete 2>/dev/null || true
    [ -f "$part" ] && have=$(wc -c <"$part" | tr -d ' ')
    if [ -f "$final" ]; then
        control_write_result "$cdir/results" "$id" "$(jq -n --arg v "$tag" --argjson b "$(wc -c <"$final" | tr -d ' ')" \
            '{status:"downloaded",version:$v,bytes:$b,ts:(now|floor)}')"
        control_audit "$cdir/audit/control.log" "$id" "$actor" "os-download" "downloaded"
        os_state_write "$cdir" "$(jq -n --arg v "$tag" '{step:"downloaded",version:$v}')"
        return 0
    fi
    local avail_kb need
    avail_kb=$(df -Pk "$osdir" 2>/dev/null | awk 'NR==2{print $4}') || avail_kb=0
    need=$(((size - have) / 1024 + 1048576))
    if [ -z "$avail_kb" ] || [ "$avail_kb" -lt "$need" ]; then
        control_os_refuse "$cdir" "$id" "$actor" "os-download" rejected "not enough free space on /data for the update bundle (need about $((need / 1024)) MiB free, have $((${avail_kb:-0} / 1024)) MiB) — free space and retry."
        return 0
    fi
    printf '%s' "$id" >"$(os_download_request_file)"
    os_download_progress "$cdir" "$tag" "$have" "$size"
    if ! os_download_launch; then
        os_download_fail "$cdir" "$tag" "$have" "$size" "the background download could not be started — nothing was changed; retry, and check the host journal if this repeats."
        return 0
    fi
}

os_download_attempt() {
    local cdir="$1" tag="$2" size="$3" osdir final part have=0
    osdir=$(os_update_staging_dir)
    final="$osdir/pithead-os-$tag.raucb"
    part="$final.partial"
    [ -f "$part" ] && have=$(wc -c <"$part" | tr -d ' ')
    if [ -f "$final" ]; then
        os_download_done "$cdir" "$tag" "$(wc -c <"$final" | tr -d ' ')" "$size" "$have"
        return 0
    fi
    local url socks="" base prefix final_url final_urlf http_code
    final_urlf=$(mktemp "${TMPDIR:-/tmp}/pithead-final.XXXXXX") || {
        os_download_fail "$cdir" "$tag" "$have" "$size" "the bundle URL could not be resolved — nothing was changed."
        return 1
    }
    if base=$(os_update_test_base); then
        url="$base/pithead-os-$tag.raucb"
        printf '%s' "$url" >"$final_urlf"
    else
        prefix=$(env_get NETWORK_PREFIX 2>/dev/null) || true
        [ -n "$prefix" ] || prefix="172.28.0"
        socks="${prefix}.25:9050"
        url="https://github.com/p2pool-starter-stack/pithead/releases/download/$tag/pithead-os-$tag.raucb"
        if ! os_channel_fetch head "$url" /dev/null "$CURL_CAP_OS_BUNDLE" "$socks" >"$final_urlf"; then
            rm -f "$final_urlf"
            os_download_fail "$cdir" "$tag" "$have" "$size" "the update bundle URL could not be resolved over Tor — ${OS_CHANNEL_HINT:-nothing was changed.}"
            return 1
        fi
    fi
    final_url=$(cat "$final_urlf")
    rm -f "$final_urlf"
    if [ -n "$socks" ] && ! os_release_host_ok "$final_url"; then
        os_download_fail "$cdir" "$tag" "$have" "$size" "the bundle URL redirected off the release hosts — nothing was installed."
        return 1
    fi
    os_download_progress "$cdir" "$tag" "$have" "$size" "$have"
    local window="${PITHEAD_OS_DL_ATTEMPT:-600}" pid rc=0 bytes fail
    if [ -n "$socks" ]; then
        curl -fS -C - --max-time "$window" --max-filesize "$CURL_CAP_OS_BUNDLE" \
            --proto =https --socks5-hostname "$socks" -o "$part" -w '%{http_code}\n' \
            "$final_url" >"$part.code" 2>/dev/null 9>&- &
    else
        curl -fS -C - --max-time "$window" --max-filesize "$CURL_CAP_OS_BUNDLE" \
            -o "$part" -w '%{http_code}\n' "$final_url" >"$part.code" 2>/dev/null 9>&- &
    fi
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep "${PITHEAD_OS_DL_TICK:-5}"
        bytes=0
        [ -f "$part" ] && bytes=$(wc -c <"$part" | tr -d ' ')
        [ "$bytes" -gt "$size" ] && kill "$pid" 2>/dev/null || true
        os_download_progress "$cdir" "$tag" "$bytes" "$size" "$have"
    done
    wait "$pid" && rc=0 || rc=$?
    http_code=$(tr -d '[:space:]' <"$part.code" 2>/dev/null) || http_code=""
    rm -f "$part.code"
    bytes=0
    [ -f "$part" ] && bytes=$(wc -c <"$part" | tr -d ' ')
    fail=""
    [ "$bytes" -gt "$size" ] && fail="the bundle stream exceeded its announced $size-byte size"
    [ -z "$fail" ] && [ "$rc" -eq 0 ] && [ "${http_code#2}" = "$http_code" ] && fail="the bundle URL answered HTTP ${http_code:-none}"
    if [ -n "$fail" ]; then
        rm -f "$part"
        os_download_fail "$cdir" "$tag" 0 "$size" "$fail — the partial file was discarded and nothing was installed."
        return 1
    fi
    if [ "$rc" -eq 0 ] && [ "$bytes" -eq "$size" ]; then
        mv "$part" "$final"
        os_download_done "$cdir" "$tag" "$bytes" "$size" "$have"
        return 0
    fi
    if [ "$rc" -eq 0 ]; then
        rm -f "$part"
        os_download_fail "$cdir" "$tag" 0 "$size" "the download completed at $bytes bytes but the release publishes $size — the file was discarded; retry, and check for updates again if this repeats."
        return 1
    fi
    if [ "$rc" -eq 28 ]; then
        os_download_progress "$cdir" "$tag" "$bytes" "$size" "$have"
        local rid
        rid=$(os_download_request_id)
        [ -z "$rid" ] || control_write_result "$cdir/results" "$rid" "$(jq -n --arg v "$tag" --argjson b "$bytes" --argjson t "$size" --argjson r "$have" \
            '{status:"partial",version:$v,bytes:$b,total:$t,resumed_from:$r,ts:(now|floor)}')"
        return 2
    fi
    os_download_fail "$cdir" "$tag" "$bytes" "$size" "the download failed over Tor at $bytes of $size bytes — nothing was installed; Retry resumes from where it stopped."
    return 1
}

os_download_run() {
    is_appliance || return 0
    command -v flock >/dev/null 2>&1 || error "flock is required to run the OS update download."
    local cdir osdir state_file tag size tagf attempts="${PITHEAD_OS_DL_MAX_ATTEMPTS:-48}" n=0 rc bytes=0
    cdir=$(env_get CONTROL_DIR 2>/dev/null) || cdir=""
    [ -n "$cdir" ] || cdir="$PWD/data/control"
    osdir=$(os_update_staging_dir)
    mkdir -p "$osdir"
    exec 9>"$(os_download_lock_file)"
    flock -n 9 || return 0
    state_file="$cdir/results/os-update-state.json"
    [ "$(jq -r '.step // ""' "$state_file" 2>/dev/null)" = "downloading" ] || return 0
    tag=$(jq -r '.version // ""' "$state_file" 2>/dev/null) || tag=""
    tagf=$(os_update_target_file)
    size=$(jq -r '.size // 0' "$tagf" 2>/dev/null) || size=0
    if ! os_release_tag_valid "$tag" || [ "$tag" != "$(jq -r '.tag // ""' "$tagf" 2>/dev/null)" ]; then
        os_download_fail "$cdir" "${tag:-unknown}" 0 0 "the checked release changed while the download was waiting — check for updates and download again."
        return 0
    fi
    while [ "$n" -lt "$attempts" ]; do
        n=$((n + 1))
        rc=0
        os_download_attempt "$cdir" "$tag" "$size" || rc=$?
        [ "$rc" -eq 2 ] || return 0
    done
    [ -f "$osdir/pithead-os-$tag.raucb.partial" ] && bytes=$(wc -c <"$osdir/pithead-os-$tag.raucb.partial" | tr -d ' ')
    os_download_fail "$cdir" "$tag" "$bytes" "$size" "the download did not finish within $attempts attempts — nothing was installed; Retry resumes from where it stopped."
}
