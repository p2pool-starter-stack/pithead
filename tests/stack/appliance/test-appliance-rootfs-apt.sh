#!/usr/bin/env bash
: "${STACK_SUITE:?source this fragment through tests/stack/run.sh}"

echo "== unit: rootfs apt packages occupy one cleaned image layer (#2820) =="
apt_steps=()
instruction=""
continuation=0
while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" == RUN\ * ]]; then
        [[ "$instruction" == *apt-get* ]] && apt_steps+=("$instruction")
        instruction="$line"
    elif [ "$continuation" -eq 1 ]; then
        instruction+=" $line"
    else
        [[ "$instruction" == *apt-get* ]] && apt_steps+=("$instruction")
        instruction=""
    fi
    continuation=0
    [[ "$line" == *\\ ]] && continuation=1
done <"$ROOT/os/rootfs/Dockerfile"
[[ "$instruction" == *apt-get* ]] && apt_steps+=("$instruction")

assert_eq "one apt RUN layer in the appliance rootfs" "${#apt_steps[@]}" "1"
apt_step="${apt_steps[0]:-}"
assert_contains "the apt layer refreshes its index" "$apt_step" "apt-get update"
assert_contains "the apt layer installs packages" "$apt_step" "apt-get install -y --no-install-recommends"
assert_contains "the apt layer includes the RigForge toolchain" "$apt_step" "linux-cpupower msr-tools"
assert_contains "the apt layer selects both RAUC packages" "$apt_step" 'updater_packages="rauc rauc-service"'
assert_contains "the apt layer removes indexes before committing" "$apt_step" 'rm -rf /var/lib/apt/lists/*'
assert_contains "the apt layer removes package archives before committing" "$apt_step" '/var/cache/apt/archives/*.deb'
unset apt_steps apt_step instruction continuation line

echo "== unit: PITHEAD_ROOTFS_BUILD_ARGS (#4851) =="
rootfs_build_cmd() (
    export PITHEAD_BUILD_IMAGE_TEST=1 && set -- && source "$ROOT/os/build-image.sh" || exit 1
    docker() { printf '<%s>' "$@"; }
    ROOTFS_TAG=t STACK_VERSION=v1 BUILD_COMMIT=c BUILD_BRANCH=b BUILD_TIME=t apt_index_stamp=0 build_log=/dev/null
    eval "$(sed -n '/^if ! docker build -f os\/rootfs\/Dockerfile/,/^fi$/p' "$ROOT/os/build-image.sh")"
)
plain_cmd="$(unset PITHEAD_ROOTFS_BUILD_ARGS && rootfs_build_cmd)"
assert_contains "without PITHEAD_ROOTFS_BUILD_ARGS the rootfs build ends as before (#4851)" "$plain_cmd" "<--build-arg><PITHEAD_BUILD_KIND=appliance release><--build-arg><APT_INDEX_STAMP=0><.>"
assert_eq "PITHEAD_ROOTFS_BUILD_ARGS reaches the rootfs build as separate words, unexpanded (#4851)" \
    "$(PITHEAD_ROOTFS_BUILD_ARGS=$'--cache-from type=local,src=*\n--cache-to type=inline' rootfs_build_cmd)" \
    "${plain_cmd/<--build-arg><APT_INDEX_STAMP=0>/<--cache-from><type=local,src=*><--cache-to><type=inline><--build-arg><APT_INDEX_STAMP=0>}"
unset -f rootfs_build_cmd
unset plain_cmd
