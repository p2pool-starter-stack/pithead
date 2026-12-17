#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GO_BINARY="$ROOT/go/bin/pithead"
SELECTION="${PITHEAD_TEST_IMPL:-}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pithead-go-leg.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

die() {
    printf 'go leg: %s\n' "$1" >&2
    exit 1
}

[ -n "$SELECTION" ] || die "PITHEAD_TEST_IMPL is empty; this check belongs to the leg that selects pieces"
case ",$SELECTION," in *,env-render,*) ;; *) die "PITHEAD_TEST_IMPL does not select env-render: $SELECTION" ;; esac
[ -x "$GO_BINARY" ] || die "go/bin/pithead was not built, so every selected piece silently falls back to Bash"

cat >"$WORK/shim" <<SHIM
#!/usr/bin/env bash
"$GO_BINARY" "\$@"
rc=\$?
printf '%s rc=%s\n' "\${PITHEAD_GO_HELPER:-none}" "\$rc" >>"$WORK/calls.log"
exit "\$rc"
SHIM
chmod +x "$WORK/shim"
: >"$WORK/calls.log"

mkdir "$WORK/render"
(
    cd "$WORK/render" &&
        PITHEAD_IMPL="$SELECTION" PITHEAD_GO_BINARY="$WORK/shim" bash "$ROOT/tests/stack/fixtures/config-2.0.0/render.sh" \
            "$ROOT/pithead" "$ROOT/dashboard/tests/fixtures/config-2.0.0/inputs/shipped-reference.json" 0 >render.log 2>&1
) || {
    tail -5 "$WORK/render/render.log" >&2
    die "the render under the selection failed"
}
grep -qx 'config-env rc=0' "$WORK/calls.log" || die "the Go side did not render the environment file (silent fallback to Bash)"
grep -qx 'config-compose-project rc=0' "$WORK/calls.log" || die "the Go side did not answer the compose project identity (silent fallback to Bash)"
echo "go leg: the selection '$SELECTION' reaches the Go env-render helpers"
