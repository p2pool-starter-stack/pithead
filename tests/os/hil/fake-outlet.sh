#!/usr/bin/env bash
d="$FAKE_DIR"
m="$FAKE_MODE"
case "$1" in
off)
    [ "$m" = noreboot ] && exit 0
    echo off >"$d/outlet"
    echo cut >>"$d/cuts"
    ;;
on)
    case "$m" in
    onfail) exit 1 ;;
    onhang)
        if [ ! -e "$d/hung" ]; then
            touch "$d/hung"
            exec sleep 300
        fi
        ;;
    onterm)
        if [ ! -e "$d/termed" ]; then
            touch "$d/termed"
            kill -TERM "$(cat "$d/driverpid")"
            exit 1
        fi
        ;;
    noreboot | norestore) exit 0 ;;
    esac
    if [ "$(cat "$d/outlet")" = off ]; then
        echo on >"$d/outlet"
        echo $(($(cat "$d/boots") + 1)) >"$d/boots"
        echo 0 >"$d/written"
    fi
    ;;
esac
