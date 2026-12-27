# shellcheck shell=bash
: "${STACK_SUITE:?run through tests/stack/run.sh}"
echo "== unit: check_disk_grouped counts data already stored and the synced growth reserve (#4597) =="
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
cat >"$DISK/bin/du" <<'EOF2'
#!/usr/bin/env bash
path="${!#}"
case "$path" in */) path=$(cd "$path" && pwd -P) ;; esac
for kv in ${DU_MAP:-}; do [ "${kv%%=*}" = "$path" ] && { echo "${kv#*=}	$path"; exit 0; }; done
echo "0	$path"
EOF2
cat >"$DISK/bin/docker" <<'EOF2'
#!/usr/bin/env bash
name=""
for a in "$@"; do case "$a" in name=*) name="${a#name=^}" && name="${name%\$}" ;; esac; done
for c in ${RUNNING:-}; do [ "$c" = "$name" ] && echo "id-$c"; done
exit 0
EOF2
cat >"$DISK/bin/curl" <<'EOF2'
#!/usr/bin/env bash
[ -n "${API_STATE:-}" ] || exit 7
printf '%s' "$API_STATE"
EOF2
chmod +x "$DISK/bin/df" "$DISK/bin/du" "$DISK/bin/docker" "$DISK/bin/curl"
md="$DM/monero" td="$DM/tari" pd="$DM/p2pool" dd="$DM/dashboard" rd="$DM/tor"
one_map="$md=/data $td=/data $pd=/data $dd=/data $rd=/data /data=/data"
gib() { echo $(($1 * 1048576)); }
disk_check() {
    PATH="$DISK/bin:$PATH" DU_MAP="$1" DF_MAP="$one_map" DF_AVAIL_KB=$(gib "$2") DF_AVAIL_H="${2}G" \
        run_sourced "$SANDBOX" check_disk_grouped "${3:-doctor}" 1 "$md" "$td" "$pd" "$dd" "$rd" 2>&1
}
both_synced='{"sync":{"monero":{"state":"done"},"tari":{"state":"done"}}}'
du_synced="$md=$(gib 110) $td=$(gib 55) $pd=$(gib 4) $dd=$(gib 2) $rd=$(gib 1)"

out="$(disk_check "" 286)"
assert_contains "fresh small volume: doctor warns with the full budget" "$out" "286G free — below the ~528 GiB the stack still needs there (0 GiB of the 528 GiB budget already stored)"
out="$(disk_check "" 286 preflight)"
assert_contains "fresh small volume: preflight warns with the full budget" "$out" "Low disk on /data (hosts monero, tari, p2pool, dashboard, tor): 286G free, below the ~528 GiB the stack still needs there (0 GiB of the 528 GiB budget already stored)"

out="$(RUNNING="monerod tari" API_STATE="$both_synced" disk_check "$du_synced" 286)"
assert_contains "synced small volume with headroom: doctor is OK" "$out" "OK"
assert_contains "synced small volume with headroom: free, stored and remaining" "$out" "286G free — needs ~101 GiB more (172 GiB of the 528 GiB budget already stored; synced monero, tari counted at the one-year growth reserve)"

out="$(RUNNING="monerod tari" API_STATE="$both_synced" disk_check "$du_synced" 90)"
assert_contains "synced small volume near full: doctor warns" "$out" "90G free — below the ~101 GiB the stack still needs there (172 GiB of the 528 GiB budget already stored; synced monero, tari"

out="$(disk_check "$du_synced" 286)"
assert_contains "unreadable sync state keeps budget minus stored" "$out" "286G free — below the ~356 GiB the stack still needs there (172 GiB of the 528 GiB budget already stored)"
out="$(RUNNING="tari" API_STATE="$both_synced" disk_check "$du_synced" 200)"
assert_contains "a stopped monerod keeps its budget minus stored" "$out" "200G free — below the ~251 GiB the stack still needs there (172 GiB of the 528 GiB budget already stored; synced tari counted"
out="$(RUNNING="monerod tari" API_STATE='{"sync":{"monero":{"state":"syncing"},"tari":{"state":"done"}}}' disk_check "$du_synced" 200)"
assert_contains "a syncing monero keeps its budget minus stored" "$out" "200G free — below the ~251 GiB"

out="$(RUNNING="monerod tari" API_STATE="$both_synced" disk_check "$du_synced" 286 preflight)"
assert_contains "preflight ignores the synced reserve" "$out" "286G free, below the ~356 GiB the stack still needs there"

du_full="$md=$(gib 320) $td=$(gib 200) $pd=$(gib 5) $dd=$(gib 2) $rd=$(gib 1)"
out="$(RUNNING="monerod tari" API_STATE="$both_synced" disk_check "$du_full" 10)"
assert_contains "doctor floor warns regardless of the budget math" "$out" "10G free — below the 20 GiB floor (528 GiB of the 528 GiB budget already stored; synced monero, tari counted at the one-year growth reserve, ~100 GiB still needed)"
du_near="$md=$(gib 320) $td=$(gib 200) $pd=$(gib 4) $dd=$(gib 2) $rd=$(gib 1)"
out="$(disk_check "$du_near" 15 preflight)"
assert_contains "preflight floor line states free, stored and remaining" "$out" "15G free, below the 20 GiB floor (527 GiB of the 528 GiB budget already stored, ~1 GiB still needed)"
out="$(PATH="$DISK/bin:$PATH" RUNNING="monerod tari" API_STATE="$both_synced" DU_MAP="$du_synced" DF_MAP="$one_map" DF_AVAIL_KB=- DF_AVAIL_H=- \
    run_sourced "$SANDBOX" check_disk_grouped doctor 1 "$md" "$td" "$pd" "$dd" "$rd" 2>&1)"
assert_contains "doctor warns when free space cannot be read" "$out" "free space could not be read — ~101 GiB still needed (172 GiB of the 528 GiB budget already stored"
ln -s "$DM/monero" "$DISK/monero-link"
out="$(PATH="$DISK/bin:$PATH" DU_MAP="$md=$(gib 110)" DF_MAP="$DISK/monero-link=/data /data=/data" DF_AVAIL_KB=$(gib 200) DF_AVAIL_H=200G \
    run_sourced "$SANDBOX" check_disk_grouped preflight 1 "$DISK/monero-link" "" "" "" "" 2>&1)"
assert_contains "a symlinked data dir counts what its target stores" "$out" "200G free, below the ~210 GiB the stack still needs there (110 GiB of the 320 GiB budget already stored"
