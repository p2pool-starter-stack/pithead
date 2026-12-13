# shellcheck shell=bash
: "${STACK_SUITE:?run through tests/stack/run.sh}"
echo "== unit: check_disk_grouped counts data already stored (#4597) =="
DISK="$SANDBOX/disk-stored"
DM="$DISK/data"
mkdir -p "$DISK/bin" "$DM/monero" "$DM/tari" "$DM/p2pool" "$DM/dashboard" "$DM/tor"
cat >"$DISK/bin/df" <<'EOF2'
#!/usr/bin/env bash
human=0 path=""
for a in "$@"; do case "$a" in -Ph) human=1 ;; -*) : ;; *) path="$a" ;; esac; done
mount=""
for kv in ${DF_MAP:-}; do [ "${kv%%=*}" = "$path" ] && mount="${kv#*=}"; done
[ -n "$mount" ] || exit 1
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
if [ "$human" = 1 ]; then echo "src 9 9 ${DF_AVAIL_H} 1% $mount"; else echo "src 9 9 ${DF_AVAIL_KB} 1% $mount"; fi
EOF2
chmod +x "$DISK/bin/df"
md="$DM/monero" td="$DM/tari" pd="$DM/p2pool" dd="$DM/dashboard" rd="$DM/tor"
one_map="$md=/data $td=/data $pd=/data $dd=/data $rd=/data /data=/data"
cat >"$DISK/bin/du" <<'EOF2'
#!/usr/bin/env bash
path="${!#}"
for kv in ${DU_MAP:-}; do [ "${kv%%=*}" = "$path" ] && { echo "${kv#*=}	$path"; exit 0; }; done
echo "0	$path"
EOF2
chmod +x "$DISK/bin/du"
gib() { echo $(($1 * 1048576)); }
disk_doctor() {
    PATH="$DISK/bin:$PATH" DU_MAP="$1" DF_MAP="$one_map" DF_AVAIL_KB=$(gib "$2") DF_AVAIL_H="${2}G" \
        run_sourced "$SANDBOX" check_disk_grouped "${3:-doctor}" 1 "$md" "$td" "$pd" "$dd" "$rd" 2>&1
}

out="$(disk_doctor "" 286)"
assert_contains "fresh small volume warns with the full budget" "$out" "below the ~528 GiB the stack still needs there (0 GiB of the 528 GiB budget already stored)"

du_synced="$md=$(gib 110) $td=$(gib 150) $pd=$(gib 3) $dd=$(gib 1) $rd=$(gib 1)"
out="$(disk_doctor "$du_synced" 286)"
assert_contains "synced small volume with headroom is OK" "$out" "OK"
assert_contains "ok message states free, stored and remaining" "$out" "286G free — needs ~263 GiB more (265 GiB of the 528 GiB budget already stored)"

out="$(disk_doctor "$du_synced" 200)"
assert_contains "synced small volume near full warns" "$out" "200G free — below the ~263 GiB the stack still needs there (265 GiB of the 528 GiB budget already stored)"

du_full="$md=$(gib 320) $td=$(gib 200) $pd=$(gib 5) $dd=$(gib 2) $rd=$(gib 1)"
out="$(disk_doctor "$du_full" 10)"
assert_contains "fixed floor warns regardless of the budget math" "$out" "10G free — below the 20 GiB floor"

out="$(disk_doctor "$du_synced" 200 preflight)"
assert_contains "preflight uses the remaining need" "$out" "below the ~263 GiB the stack still needs there"
out="$(disk_doctor "" 286 preflight)"
assert_contains "fresh preflight still warns on a small volume" "$out" "Low disk on /data"
du_near="$md=$(gib 320) $td=$(gib 200) $pd=$(gib 4) $dd=$(gib 2) $rd=$(gib 1)"
out="$(disk_doctor "$du_near" 15 preflight)"
assert_contains "preflight names the floor when only the floor trips" "$out" "15G free, below the 20 GiB floor (527 GiB of the 528 GiB budget already stored, ~1 GiB still needed)"
