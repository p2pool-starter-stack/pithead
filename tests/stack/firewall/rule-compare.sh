# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${V:?}"

echo "== live-rule comparison: one changed token at a time keeps its verdict (#4513) =="
seed_env
RC_TAG='-m comment --comment pithead-tor-egress'
RC_LIVE="-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED --ctdir REPLY $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.25/32 $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.0/24 -d 10.0.0.0/8 $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.0/24 -d 172.16.0.0/12 $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.0/24 -d 192.168.0.0/16 $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.0/24 -d 100.64.0.0/10 $RC_TAG -j ACCEPT
-A DOCKER-USER -s 172.28.0.0/24 -p tcp $RC_TAG -m conntrack --ctstate ESTABLISHED -j REJECT --reject-with tcp-reset
-A DOCKER-USER -s 172.28.0.0/24 $RC_TAG -j DROP"
rc_verdict() {
    run_sourced "$V" tor_egress_sync_rules_match iptables "$3" >/dev/null 2>&1
    assert_rc "rule comparison: $1" "$?" "$2"
}
rc_edit() {
    rc_verdict "$1" "$2" "$(sed "$3" <<<"$RC_LIVE")"
}
rc_verdict "the live set in iptables -S shape" 0 "$RC_LIVE"
rc_edit "an address octet" 1 's/0\.25\/32/0.35\/32/'
rc_edit "a prefix length" 1 's/10\.0\.0\.0\/8/10.0.0.0\/7/'
rc_edit "a protocol" 1 's/-p tcp/-p udp/'
rc_edit "a ctstate value" 1 's/RELATED,ESTABLISHED/NEW,ESTABLISHED/'
rc_edit "a reordered ctstate list" 0 's/RELATED,ESTABLISHED/ESTABLISHED,RELATED/'
rc_edit "DROP turned into ACCEPT" 1 '$s/DROP$/ACCEPT/'
rc_edit "one extra token" 1 '$s/$/ -f/'
rc_edit "one extra option" 1 '$s/$/ -p tcp/'
rc_edit "a different comment" 1 '$s/pithead-tor-egress/pithead-tor-egress-old/'
rc_edit "an unterminated quote" 1 '$s/--comment pithead-tor-egress/--comment "pithead-tor-egress/'
rc_edit "a trailing backslash" 1 '$s/$/ \\/'
rc_edit "a quoted flag" 1 '$s/-j DROP/"-j" DROP/'
rc_edit "a tagged line with an odd token count" 1 '$s/ DROP$//'
rc_verdict "a foreign rule quoting the tag in its comment" 1 \
    "$RC_LIVE"$'\n''-A DOCKER-USER -m comment --comment "not pithead-tor-egress" -j ACCEPT'
rc_edit "a missing allow rule" 0 '/192\.168/d'
rc_edit "a duplicated rule" 0 '/192\.168/p'
rc_verdict "a changed rule order" 0 "$(sed '1!G;h;$!d' <<<"$RC_LIVE")"

RC_BIN="$V/rc-bin"
mkdir -p "$RC_BIN"
printf '#!/bin/sh\necho x >>"%s"\nexec "%s" "$@"\n' "$RC_BIN/calls" "$(command -v sort)" >"$RC_BIN/sort"
chmod +x "$RC_BIN/sort"
: >"$RC_BIN/calls"
PATH="$RC_BIN:$PATH" rc_verdict "the counted clean run" 0 "$RC_LIVE"
rc_sorts=$(wc -l <"$RC_BIN/calls")
assert_eq "a clean 8-rule comparison normalises each expected rule once (at most 25 sorts)" \
    "$((rc_sorts > 0 && rc_sorts <= 25))" 1
