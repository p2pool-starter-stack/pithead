#!/usr/bin/env bash
set -euo pipefail

awk '
    function flush() { if (req != "") { out = out req "\n"; n++ } req = "" }
    NR == 1 && $2 ~ /^go[0-9]/ { go = substr($2, 3) }
    $1 == "=>" { req = ($3 ~ /^v/) ? "require " $2 " " $3 : ""; next }
    { flush() }
    $1 == "dep" { req = "require " $2 " " $3 }
    END {
        flush()
        if (go == "" || n == 0) {
            print "built-go-mod: no Go version or no modules on stdin (expects go version -m)" > "/dev/stderr"
            exit 1
        }
        printf "module built\n\ngo %s\n\n%s", go, out
    }'
