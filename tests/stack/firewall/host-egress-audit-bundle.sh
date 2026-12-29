# shellcheck shell=bash
: "${STACK_SUITE:?source via the stack suite}"

echo "== release bundle: no egress map, so no audit, no warning and no advice =="
EAB="$SANDBOX/host-egress-audit-bundle"
mkdir -p "$EAB"
(
    cd "$ROOT" || exit
    # shellcheck disable=SC2034
    REPO_ROOT="$ROOT" WORKDIR="$EAB" TAG=v9.9.9 REGISTRY=ghcr.io/test DRY_RUN=1 COSIGN_ENABLED=0 C_YELLOW='' C_RESET=''
    # shellcheck disable=SC2034
    GIT_COMMIT=0123456789abcdef0123456789abcdef01234567
    die() { exit 1; }
    warn() { :; }
    log() { :; }
    # shellcheck source=scripts/release/bundle.sh
    . scripts/release/bundle.sh
    make_bundle "$EAB/pithead.tar.gz"
) >/dev/null
assert_rc "the bundle builds" "$?" "0"
assert_eq "the bundle ships nothing under data/, which is the install's live state" \
    "$([ -e "$EAB/pithead/data" ] && echo present || echo absent)" "absent"
eab_run() {
    (
        cd "$EAB/pithead" || exit
        export PATH="$EAU/bin:$PATH" PITHEAD_EGRESS_AUDIT_STATE="$EAB/state"
        # shellcheck source=/dev/null
        source ./pithead
        set +e
        "$@"
    )
}
out=$(eab_run apply_host_egress_audit 2>&1)
assert_rc "apply from the bundle succeeds without the map" "$?" "0"
assert_not_contains "and prints no audit warning" "$out" "egress-audit:"
out=$(PITHEAD_APPLIANCE=0 EAU_NFT_TABLE_RC=1 eab_run check_host_egress_audit 2>&1)
assert_contains "doctor on a bundle install says the audit is not part of it" "$out" "this install does not include the audit"
assert_not_contains "and gives no advice that cannot work" "$out" "./pithead up"
out=$(PITHEAD_APPLIANCE=0 EAU_NFT_TABLE_RC=1 PATH="$EAU/bin:$PATH" run_sourced "$ROOT" check_host_egress_audit 2>&1)
assert_contains "doctor on a source checkout without the table still says how to load it" "$out" "Run './pithead up' to load it"
out=$(PITHEAD_APPLIANCE=1 EAU_NFT_TABLE_RC=1 PATH="$EAU/bin:$PATH" run_sourced "$ROOT" check_host_egress_audit 2>&1)
assert_contains "doctor on an appliance without the table advises a restart, which loads it at boot" "$out" "Restart the machine to load it"
mkdir -p "$EAU/empty" "$EAU/share"
cp "$EAU/map-lan.tsv" "$EAU/share/egress-map.tsv"
rm -f "$EAU/load.nft"
out=$(EAU_NFT_CAPTURE=1 PITHEAD_EGRESS_AUDIT_SHARE_MAP="$EAU/share/egress-map.tsv" PITHEAD_EGRESS_AUDIT_STATE="$EAU/share-state" PATH="$EAU/bin:$PATH" run_sourced "$EAU/empty" apply_host_egress_audit 2>&1)
assert_contains "with no map in the install directory, apply falls back to the system share map" "$out" "counted and logged, none dropped"
assert_contains "and the fallback map drives the render" "$(cat "$EAU/load.nft")" 'counter comment "lan"'
rm -f "$EAU/load.nft"
out=$(EAU_NFT_CAPTURE=1 PITHEAD_EGRESS_AUDIT_SHARE_MAP="$EAU/share/absent.tsv" PITHEAD_EGRESS_AUDIT_STATE="$EAU/share-state-absent" PATH="$EAU/bin:$PATH" run_sourced "$EAU/empty" apply_host_egress_audit 2>&1)
assert_eq "with neither map present, apply stays silent" "$out" ""
assert_eq "and loads nothing" "$([ -e "$EAU/load.nft" ] && echo loaded || echo untouched)" "untouched"
