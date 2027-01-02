# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== os_supported: supported Ubuntu releases (#4213) =="

os_gate_rc() {
    local osr="$SANDBOX/os-release-$1"
    printf 'ID=%s\nVERSION_ID="%s"\nPRETTY_NAME="%s %s"\n' "$2" "$1" "$2" "$1" >"$osr"
    OS_RELEASE_FILE="$osr" run_sourced "$SANDBOX" os_supported >/dev/null 2>&1
    echo $?
}

assert_rc "Ubuntu 24.04 is supported" "$(os_gate_rc 24.04 ubuntu)" "0"
assert_rc "Ubuntu 26.04 is supported" "$(os_gate_rc 26.04 ubuntu)" "0"
assert_rc "Ubuntu 22.04 is not supported" "$(os_gate_rc 22.04 ubuntu)" "1"
assert_rc "Ubuntu 25.10 is not supported" "$(os_gate_rc 25.10 ubuntu)" "1"
assert_rc "Debian with an Ubuntu version number is not supported" "$(os_gate_rc 26.04 debian)" "1"
