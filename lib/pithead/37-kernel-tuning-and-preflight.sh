# The stack's own HugePages budget: 3072 pages of 2 MiB (~6 GiB) for RandomX — p2pool's dataset
# plus monerod's verify cache. ONE definition: the sysctl write, the GRUB params and the local
# miner's declared headroom (hugepages_reserve_extra_mb in RigForge's config) all derive from it,
# so the reservation and the declaration cannot drift apart.
readonly PITHEAD_HUGEPAGES=3072
# P2Pool's RandomX pages inside that budget (#2610): its dataset (1040 pages, 2080 MiB), allocated
# first, and then its two caches (128 pages each), 1296 in all. doctor never calls a pool smaller
# than the total enough, and names the dataset when even that does not fit.
readonly P2POOL_RANDOMX_DATASET_PAGES=1040
readonly P2POOL_RANDOMX_PAGES=1296

# The budget this MACHINE actually gets (#977). On the appliance, the boot-time sizing
# (os/overlay/pithead-hugepages) may have chosen a smaller pool for the fitted RAM and recorded
# the chosen page count as the marker's "pages=N" line — that record is the single authority
# every later writer honours: optimize_kernel caps its grow at it, and render_local_miner_config
# declares it (never the baked constant) as RigForge's headroom. Without the record both writers
# re-inflated the pool the sizing had just shrunk, while the marker and doctor kept saying
# "reduced". No marker — every DIY host, every healthy appliance — means the full budget.
hugepages_decision_pages() {
    local pages
    # || true: no marker means sed fails under pipefail, and that is the normal case everywhere
    # but a degraded appliance — it must read as "full budget", never abort under set -e.
    pages=$(sed -n 's/^pages=\([0-9][0-9]*\)$/\1/p' \
        "${PITHEAD_HUGEPAGES_MARKER:-/run/pithead-hugepages-degraded}" 2>/dev/null | head -n 1) || true
    if [ -n "$pages" ] && [ "$pages" -lt "$PITHEAD_HUGEPAGES" ]; then
        echo "$pages"
    else
        echo "$PITHEAD_HUGEPAGES"
    fi
}

hugepages_carveout_mb() {
    local meminfo="${PITHEAD_MEMINFO:-/proc/meminfo}" live carved
    carved=$(($(hugepages_decision_pages) * 2))
    live=$(awk '/HugePages_Total/{t=$2} /Hugepagesize/{s=$2} END{print int(t*s/1024)}' "$meminfo" 2>/dev/null || echo 0)
    [ "${live:-0}" -ge 0 ] 2>/dev/null || live=0
    [ "$live" -lt "$carved" ] && carved="$live"
    printf '%s\n' "$carved"
}

# Kernel boot params pithead appends to GRUB_CMDLINE_LINUX for RandomX: reserve 6 GiB of
# 2 MiB HugePages and disable Transparent HugePages. NOTE the THP param is SINGULAR
# (transparent_hugepage) — the plural form is an unrecognized param the kernel silently ignores,
# so THP would never actually be disabled (#176). Kept as a function so it has one definition and
# can be unit-tested for valid kernel param names.
randomx_boot_params() {
    echo "hugepagesz=2M hugepages=$PITHEAD_HUGEPAGES transparent_hugepage=never"
}

optimize_kernel() {
    if [ "$SKIP_OPTIMIZE" == "1" ]; then
        log "Skipping kernel/HugePages optimization (--skip-optimize)."
        return 0
    fi
    log "Applying RandomX optimizations (HugePages)..."
    if [ "$OS_TYPE" == "Linux" ]; then
        # Grow-only, never shrink: with a co-located RigForge miner the HugePages pool is shared,
        # and whoever writes an absolute value last steals the other side's pages — the kernel
        # shrinks the pool to the in-use floor and leaves zero headroom for a restart on either
        # side. RigForge's own write is grow-only for the same reason, so write ordering between
        # the two products stays safe regardless of who runs first. The grow TARGET is the
        # sizing decision, not the raw constant (#977): on a degraded appliance the wizard-accept
        # path runs setup as root, and growing to the full budget here re-inflated the pool the
        # boot-time sizing had just shrunk. No marker (DIY, healthy appliance) — full budget,
        # exactly the old behavior.
        local current_hugepages hp_target
        hp_target=$(hugepages_decision_pages)
        current_hugepages=$(cat "${PITHEAD_NR_HUGEPAGES_FILE:-/proc/sys/vm/nr_hugepages}" 2>/dev/null || echo 0)
        if [ "${current_hugepages:-0}" -ge "$hp_target" ] 2>/dev/null; then
            log "HugePages pool already holds $current_hugepages pages (>= $hp_target) — leaving it as is."
        else
            sudo sysctl -w vm.nr_hugepages="$hp_target"
        fi

        local grub="${PITHEAD_GRUB_DEFAULTS:-/etc/default/grub}"
        if [ -f "$grub" ]; then
            # A previous Pithead reservation is already consented to; repair its
            # precedence and verify it even when the main defaults contain flags.
            if [ ! -f "$grub.d/zz-pithead-hugepages.cfg" ] &&
                ! grep -Eq "^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT=[\"']hugepagesz=2M hugepages=$PITHEAD_HUGEPAGES transparent_hugepages?=never([[:space:]]|[\"'])" "$grub"; then
                warn "Persistent HugePages requires a GRUB drop-in and a reboot."
                if [ -t 0 ]; then
                    read -r -p "Modify GRUB for persistent HugePages now? (y/N): " GRUB_OK || true
                else
                    GRUB_OK=""
                    warn "No terminal attached — skipping the persistent-HugePages GRUB change. Run '$0 setup' from a terminal to make it permanent."
                fi
                if [[ ! "$GRUB_OK" =~ ^[Yy] ]]; then
                    log "Skipped GRUB edit. HugePages set for this boot only (vm.nr_hugepages=$hp_target)."
                    return 0
                fi
            fi
            persist_grub_hugepages "$grub" || return 1
        fi
    else
        log "Skipping Host HugePages configuration (Not supported on $OS_TYPE)."
    fi
}

prompt_start_stack() {
    read -r -p "Start Pithead now? (Y/n): " START_NOW || true
    if [[ ! "$START_NOW" =~ ^[Nn] ]]; then
        stack_up
    else
        echo "You can start the stack later with: $0 up"
    fi
}

DISK_FLOOR_GIB=20
DISK_RESERVE_MONERO_GIB=60
DISK_RESERVE_TARI_GIB=40

disk_component_reserve_gib() {
    case "$1" in
    monero) echo "$DISK_RESERVE_MONERO_GIB" ;;
    tari) echo "$DISK_RESERVE_TARI_GIB" ;;
    *) return 1 ;;
    esac
}

disk_synced_chains() {
    command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
    local body chain container
    body=$(curl -fsS --max-time 3 "http://127.0.0.1:8000/api/state" 2>/dev/null) || return 0
    for chain in monero tari; do
        container=$chain
        [ "$chain" = monero ] && container=monerod
        container_is_running "$container" || continue
        printf '%s' "$body" | jq -e --arg c "$chain" '.sync[$c].state == "done"' >/dev/null 2>&1 &&
            printf '%s\n' "$chain"
    done
    return 0
}

# Per-component free-disk requirement in GiB — the single source of truth for the stack's disk
# budget, shared by setup's preflight_resources and doctor's Disk check. Monero (the blockchain) is
# ~320 GiB for Monero in either prune mode. A node synced from genesis with pruning enabled consumed
# 266 GiB in September 2026, so pruning is not a smaller safe preflight budget (#1502).
# Tari adds ~200 GiB, making ~530 GiB the documented minimum with both nodes local
# (docs/hardware.md). For a set-and-forget host the docs recommend a 2–4 TB drive.
# Args: <component> [<prune>]. The prune argument is kept for callers, but the current Monero
# budget is the same in either mode. Prints GiB.
disk_component_gib() {
    case "$1" in
    monero) echo 320 ;;
    tari) echo 200 ;;
    p2pool) echo 5 ;;
    dashboard) echo 2 ;;
    tor) echo 1 ;;
    *) echo 0 ;;
    esac
}

# Resolve the filesystem mount point a (possibly not-yet-created) path lives on. Walks up to the
# nearest EXISTING ancestor — df needs a real path — then prints `df -P`'s mount point (field 6).
# Prints nothing (and returns non-zero) if no ancestor resolves, so callers can skip cleanly.
disk_fs_mount() {
    local p="$1"
    while [ -n "$p" ] && [ ! -e "$p" ] && [ "$p" != "/" ]; do
        p=$(dirname "$p")
    done
    [ -n "$p" ] && [ -e "$p" ] || return 1
    df -P "$p" 2>/dev/null | awk 'NR==2{print $6}'
}

check_disk_grouped() {
    local mode="$1" prune="$2"
    shift 2
    local components=(monero tari p2pool dashboard tor)
    local dirs=("$@")

    local mounts=() req_gib=() stored_gib=() rem_list=() comp_list=() reserved_list=()
    local i mount comp gib idx used_kb used_gib comp_rem reserve synced=""
    [ "$mode" = "doctor" ] && synced=" $(disk_synced_chains | tr '\n' ' ')"
    for i in "${!components[@]}"; do
        comp="${components[$i]}"
        local dir="${dirs[$i]:-}"
        [ -n "$dir" ] || continue
        mount=$(disk_fs_mount "$dir") || continue
        [ -n "$mount" ] || continue
        gib=$(disk_component_gib "$comp" "$prune")
        used_kb=$(du -sk "$dir/" 2>/dev/null | awk '{print $1}' || true)
        used_gib=$((${used_kb:-0} / 1048576))
        [ "$used_gib" -le "$gib" ] || used_gib="$gib"
        comp_rem=$((gib - used_gib))
        reserve=""
        if [[ "$synced" == *" $comp "* ]]; then
            reserve=$(disk_component_reserve_gib "$comp") && comp_rem="$reserve"
        fi

        idx=-1
        local j
        for j in "${!mounts[@]}"; do
            if [ "${mounts[$j]}" = "$mount" ]; then
                idx="$j"
                break
            fi
        done
        if [ "$idx" -lt 0 ]; then
            mounts+=("$mount")
            req_gib+=("$gib")
            stored_gib+=("$used_gib")
            rem_list+=("$comp_rem")
            comp_list+=("$comp")
            reserved_list+=("${reserve:+$comp}")
        else
            req_gib[idx]=$((req_gib[idx] + gib))
            stored_gib[idx]=$((stored_gib[idx] + used_gib))
            rem_list[idx]=$((rem_list[idx] + comp_rem))
            [ -z "$reserve" ] || reserved_list[idx]="${reserved_list[idx]:+${reserved_list[idx]}, }$comp"
            comp_list[idx]="${comp_list[idx]}, $comp"
        fi
    done

    if [ "${#mounts[@]}" -eq 0 ]; then
        [ "$mode" = "doctor" ] && dr_info disk-space "No data dirs resolved to a filesystem — skipping disk check."
        return 0
    fi

    local need_kb avail_kb avail_h comps rem_gib floor_kb
    floor_kb=$((DISK_FLOOR_GIB * 1048576))
    for i in "${!mounts[@]}"; do
        mount="${mounts[$i]}"
        comps="${comp_list[$i]}"
        rem_gib="${rem_list[i]}"
        need_kb=$((rem_gib * 1048576))
        avail_kb=$(df -P "$mount" 2>/dev/null | awk 'NR==2{print $4}')
        avail_h=$(df -Ph "$mount" 2>/dev/null | awk 'NR==2{print $4}')
        local detail="${stored_gib[i]} GiB of the ${req_gib[i]} GiB budget already stored"
        [ -z "${reserved_list[i]}" ] || detail="$detail; synced ${reserved_list[i]} counted at the one-year growth reserve"
        local low=0 floored=0 unread=0
        [[ "$avail_kb" =~ ^[0-9]+$ ]] || unread=1
        if [ -n "$avail_kb" ] && [ "$avail_kb" -lt "$need_kb" ] 2>/dev/null; then
            low=1
        fi
        if [ -n "$avail_kb" ] && [ "$avail_kb" -lt "$floor_kb" ] 2>/dev/null; then
            floored=1
        fi
        if [ "$mode" = "doctor" ]; then
            if [ "$unread" = 1 ]; then
                dr_warn disk-space "Data on $mount ($comps): free space could not be read — ~$rem_gib GiB still needed ($detail)."
            elif [ "$floored" = 1 ]; then
                dr_warn disk-space "Data on $mount ($comps): ${avail_h:-?} free — below the $DISK_FLOOR_GIB GiB floor ($detail, ~$rem_gib GiB still needed)."
            elif [ "$low" = 1 ]; then
                dr_warn disk-space "Data on $mount ($comps): ${avail_h:-?} free — below the ~$rem_gib GiB the stack still needs there ($detail)."
            else
                dr_ok disk-space "Data on $mount ($comps): ${avail_h:-?} free — needs ~$rem_gib GiB more ($detail)."
            fi
        elif [ "$floored" = 1 ]; then
            warn "Low disk on $mount (hosts $comps): ${avail_h:-?} free, below the $DISK_FLOOR_GIB GiB floor ($detail, ~$rem_gib GiB still needed) — free space or move a data_dir to a larger volume."
        elif [ "$low" = 1 ]; then
            warn "Low disk on $mount (hosts $comps): ${avail_h:-?} free, below the ~$rem_gib GiB the stack still needs there ($detail) — free space or move a data_dir to a larger volume."
        fi
    done
    return 0
}

# The major version in a Tari image reference's tag: ...minotari_node:v6.0.1-pre.0-mainnet@sha256:…
# prints 6. Returns 1 for a tag without a leading version (latest-mainnet) or no tag at all.
tari_image_major() {
    local ref="${1%%@*}" tag
    tag=${ref##*/}
    case "$tag" in *:*) tag=${tag##*:} ;; *) return 1 ;; esac
    [[ "$tag" =~ ^v?([0-9]+)\. ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}

# The Tari node's LMDB file under its data dir: Tari keeps it at <base>/<network>/data/base_node/db.
# mainnet first, so a leftover testnet database beside it is never the one measured.
tari_node_db_file() {
    local f
    for f in "$1"/mainnet/data/base_node/db/data.mdb "$1"/data/base_node/db/data.mdb \
        "$1"/*/data/base_node/db/data.mdb; do
        if [ -f "$f" ]; then
            printf '%s' "$f"
            return 0
        fi
    done
    return 1
}

# The node's data.mdb under the Tari data dir .env names (the default layout when unset).
tari_local_db_file() {
    local dir
    dir=$(env_get TARI_DATA_DIR)
    [ -n "$dir" ] || dir="$PWD/data/tari"
    tari_node_db_file "$dir"
}

# The room a Tari database migration needs beside data.mdb (#2636). The 6.0.0 migration compacts
# data.mdb by writing a new copy beside the old one (161 GB grew to 216 GB at peak on both
# benches), and a volume that fills fails it part-way through. The bound is data.mdb's size plus a
# 5 GiB margin for LMDB's 2 GiB map growth steps and what the rest of the stack writes to the same
# volume meanwhile: conservative, since the compacted copy is smaller than the original, and it is
# the one number known before the migration runs. The size comes from stat, which needs only the
# directory: data.mdb belongs to uid 1000. Returns 0 when the volume has room; 1 when it does not,
# printing the sizes for the caller's refusal; 2 when the size or the free space cannot be read.
# Shared by `pithead upgrade` and the OS-update guard (#2645), so both name the same numbers.
tari_db_space_shortfall() { # <data.mdb>
    local db="$1" size avail_kb mount need_kb
    size=$(stat -c %s -- "$db" 2>/dev/null) || size=""
    avail_kb=$(df -Pk "$db" 2>/dev/null | awk 'NR==2{print $4}') || avail_kb=""
    [[ "$size" =~ ^[0-9]+$ && "$avail_kb" =~ ^[0-9]+$ ]] || return 2
    need_kb=$((size / 1024 + 5 * 1048576))
    [ "$avail_kb" -ge "$need_kb" ] && return 0
    mount=$(disk_fs_mount "$db") || mount=""
    printf '%s' "about $(((need_kb + 1048575) / 1048576)) GiB free on ${mount:-the volume holding $db} (Tari's data.mdb plus a 5 GiB margin), and it has $((avail_kb / 1048576)) GiB free"
    return 1
}

# Free-space precheck before a Tari major migrates the node's database (#2636), sized by
# tari_db_space_shortfall. It fires only when the existing tari container runs an older major
# than the one compose is about to start. With no container to read (after a `down`) it cannot
# tell, so a shortfall is a warning, not a refusal.
tari_upgrade_space_precheck() {
    local db to_img from_img to from sizes rc=0
    db=$(tari_local_db_file) || return 0
    to_img=$(docker compose config --format json 2>/dev/null | jq -r '.services.tari.image // empty' 2>/dev/null) || to_img=""
    to=$(tari_image_major "$to_img") || return 0
    from_img=$(docker inspect --type container --format '{{.Config.Image}}' tari 2>/dev/null) || from_img=""
    from=$(tari_image_major "$from_img") || from=""
    [ -n "$from" ] && [ "$from" -ge "$to" ] && return 0
    sizes=$(tari_db_space_shortfall "$db") || rc=$?
    case "$rc" in
    0) return 0 ;;
    2)
        warn "Could not read the size of $db or the free space on its volume, so the space a Tari $to database migration needs was not checked."
        return 0
        ;;
    esac
    if [ -z "$from" ]; then
        warn "Could not tell which Tari version last ran on this database (no tari container to read). If this upgrade crosses a Tari major, its database migration needs $sizes."
        return 0
    fi
    error "Refusing the upgrade: Tari $from → $to migrates the node database by writing a compacted copy beside the old one, which needs $sizes. Free space there or move tari.data_dir to a larger volume, then re-run '$0 upgrade'. No container was changed."
}

# Pre-flight resource check (#87). Best-effort, WARN-only: catch the most demoralizing first-run
# failure — an undersized host that fills its disk mid-sync — before we commit to a sync. Never
# blocks or exits: a missing path or unreadable file just skips that check. Call after
# parse_and_validate_config has resolved the data dirs, before starting the stack.
preflight_resources() {
    # Pruning is on unless config explicitly sets monero.prune:false (same derivation as render_env).
    local prune
    prune=$(monero_prune_flag)

    # --- Disk: free space per underlying filesystem ---
    # Treat the stack as one unit: group all five data dirs by the filesystem they live on and warn
    # once per volume that can't hold the combined requirement of the components sharing it (so dirs
    # on the same disk produce a single line, not one per dir). check_disk_grouped is WARN-only here.
    # A remote node (#103) keeps its chain elsewhere: blank its dir so the ~320 GiB (Monero) /
    # ~200 GiB (Tari) budget isn't demanded of THIS host — small disks are exactly why an operator
    # goes remote. check_disk_grouped skips empty dirs.
    local pre_mono_dir="${MONERO_DIR:-}" pre_tari_dir="${TARI_DIR:-}"
    [ "$MONERO_MODE" == "remote" ] && pre_mono_dir=""
    [ "$TARI_MODE" != "local" ] && pre_tari_dir=""
    check_disk_grouped preflight "$prune" \
        "$pre_mono_dir" "$pre_tari_dir" "${P2POOL_DIR:-}" "${DASHBOARD_DIR:-}" "${TOR_DATA_DIR:-}"

    if [ "$OS_TYPE" == Linux ]; then
        local mem_total_kb floor_gb
        mem_total_kb=$(host_memtotal_kb)
        floor_gb=$(low_ram_floor_gb)
        if [[ "$mem_total_kb" =~ ^[0-9]+$ ]] && [ "$mem_total_kb" -lt "$((floor_gb * 1048576))" ]; then
            warn "Low total RAM: $((mem_total_kb / 1048576)) GiB detected, below this workload's ${floor_gb} GiB floor. P2Pool uses light mode; sync may still be memory-starved."
        fi
    fi

    return 0
}
