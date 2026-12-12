# shellcheck shell=bash

LOCAL_CHAIN_SENTINEL=.pithead-chain-sentinel
LOCAL_CHAIN_SAMPLE_BYTES=1048576

local_chain_sample_hash() {
    local size
    size="$(stat -c %s -- "$1")" || return 1
    {
        head -c "$LOCAL_CHAIN_SAMPLE_BYTES" -- "$1"
        if [ "$size" -gt "$LOCAL_CHAIN_SAMPLE_BYTES" ]; then
            tail -c "$LOCAL_CHAIN_SAMPLE_BYTES" -- "$1"
        fi
    } | sha256sum | cut -d' ' -f1
}

local_chain_plant_sentinel() {
    [[ "$2" =~ ^[A-Za-z0-9._-]{8,64}$ ]] || return 1
    [ -d "$1/lmdb" ] || return 1
    printf '%s\n' "$2" >"$1/$LOCAL_CHAIN_SENTINEL"
}

local_chain_fingerprint() {
    local dir="$1" data="$1/lmdb/data.mdb" sentinel=missing size=missing sample=missing files=missing
    [ -f "$dir/$LOCAL_CHAIN_SENTINEL" ] && sentinel="$(sha256sum <"$dir/$LOCAL_CHAIN_SENTINEL" | cut -d' ' -f1)"
    if [ -d "$dir/lmdb" ]; then
        files="$(find "$dir/lmdb" -maxdepth 1 -type f ! -name lock.mdb -printf '%f\n' | LC_ALL=C sort | tr '\n' ,)"
    fi
    if [ -f "$data" ]; then
        size="$(stat -c %s -- "$data")"
        sample="$(local_chain_sample_hash "$data")"
    fi
    printf 'sentinel=%s\nlmdb-files=%s\nlmdb-size=%s\nlmdb-sample=%s\n' "$sentinel" "$files" "$size" "$sample"
}

_local_chain_field() {
    sed -n "s/^$2=//p" <<<"$1" | head -n1
}

local_chain_verdicts() {
    local before="$1" after="$2" b a
    b="$(_local_chain_field "$before" sentinel)" a="$(_local_chain_field "$after" sentinel)"
    if [ "$b" != missing ] && [ "$a" = "$b" ]; then echo sentinel=pass; else echo sentinel=fail; fi
    b="$(_local_chain_field "$before" lmdb-files)" a="$(_local_chain_field "$after" lmdb-files)"
    if [ "$b" != missing ] && [ "$a" = "$b" ] && [[ ",$a" == *,data.mdb,* ]]; then echo lmdb=pass; else echo lmdb=fail; fi
    b="$(_local_chain_field "$before" lmdb-size)" a="$(_local_chain_field "$after" lmdb-size)"
    if [[ "$b" =~ ^[0-9]+$ ]] && [[ "$a" =~ ^[0-9]+$ ]] && [ "$b" -gt 0 ] && [ "$a" -ge "$b" ]; then echo resync=pass; else echo resync=fail; fi
}

local_chain_restored_verdict() {
    local sentinel
    sentinel="$(_local_chain_field "$1" sentinel)"
    if [ "$sentinel" != missing ] && [ "$1" = "$2" ]; then echo rollback=pass; else echo rollback=fail; fi
}

local_chain_rollback_proof() {
    local dir="$1" before after data="$1/lmdb/data.mdb" mounts
    before="$(local_chain_fingerprint "$dir")"
    mounts="$(printf 'monerod\t/home/ubuntu/.bitmonero\t%s\tbind\n' "$dir")"
    capture_state_snapshots "$mounts" || {
        echo rollback=fail
        return 0
    }
    rm -f -- "$dir/$LOCAL_CHAIN_SENTINEL"
    : >"$data"
    restore_state_snapshots || {
        cleanup_state_snapshots
        echo rollback=fail
        return 0
    }
    cleanup_state_snapshots
    after="$(local_chain_fingerprint "$dir")"
    local_chain_restored_verdict "$before" "$after"
}
