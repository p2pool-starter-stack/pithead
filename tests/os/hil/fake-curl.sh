#!/usr/bin/env bash
if [ "$(cat "$FAKE_DIR/outlet")" != on ]; then
    printf '000'
    exit 7
fi
case "$FAKE_MODE" in nodash) printf '502' ;; login) printf '401' ;; *) printf '200' ;; esac
