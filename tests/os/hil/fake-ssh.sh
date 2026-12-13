#!/usr/bin/env bash
for a in "$@"; do [ "$a" = -G ] && exec "$REAL_SSH" "$@"; done
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done
shift 2
cmd="$*"
d="$FAKE_DIR"
m="$FAKE_MODE"
[ "$(cat "$d/outlet")" = on ] || exit 255
reb=0
[ "$(cat "$d/boots")" -gt 0 ] && reb=1
[ "$m" = brick ] && [ "$reb" = 1 ] && exit 255
alive() { [ -s "$d/updpid" ] && kill -0 "$(cat "$d/updpid")" 2>/dev/null; }
case "$cmd" in
'cat /proc/sys/kernel/random/boot_id') echo "boot-$(cat "$d/boots")" ;;
slot) if [ "$m" = wrongslot ] && [ "$reb" = 1 ]; then echo B; else echo A; fi ;;
update)
    echo "$$" >"$d/updpid"
    exec sleep 300
    ;;
progress)
    [ "$m" = hang ] && alive && exec sleep 300
    w=$(cat "$d/written")
    if alive && [ "$m" != stall ]; then
        case "$m" in overshoot) step=330 ;; completed) step=1000 ;; *) step=5 ;; esac
        w=$((w + step))
        [ "$w" -le 1000 ] || w=1000
        echo "$w" >"$d/written"
    fi
    echo "$((3000 + w)) 1000"
    ;;
writing) [ "$m" != idle ] && alive ;;
mining)
    [ "$m" = slowprobe ] && [ "$reb" = 1 ] && sleep 3
    if [ "$m" = nomining ] && [ "$reb" = 1 ]; then echo 0; else echo 1000.5; fi
    ;;
height) if [ "$m" = regress ] && [ "$reb" = 1 ]; then echo 50; else echo 100; fi ;;
doctor)
    if [ "$m" = nohuge ]; then
        echo '{"summary":{"fail":0},"checks":[{"status":"warn","message":"HugePages_Total is 0"}]}'
    else
        echo '{"summary":{"fail":0},"checks":[{"status":"ok","message":"HugePages reserved: 3072 total"}]}'
    fi
    ;;
msr) [ "$m" != nomsr ] ;;
hashrate)
    case "$m" in
    slow) echo 800 ;;
    hashfail)
        echo 1050
        exit 1
        ;;
    *) echo 1050 ;;
    esac
    ;;
*) exit 127 ;;
esac
