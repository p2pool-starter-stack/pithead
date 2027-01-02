# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment}"
: "${LGD:?}" "${LG_ORDER:?}"
# Selected P2Pool/XvB exception lifecycle at Compose startup (#2790).
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { echo 172.28.0.28; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "failed refresh stops a newly selected P2Pool choice" "$(cat "$LG_ORDER")" $'lan\negress:refresh'
: >"$LG_ORDER"
lg_real 'tor_egress_sync_ips() { echo 172.28.0.26; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
assert_eq "node first sync uses its own transition guard, not the P2Pool/XvB marker" "$([ ! -e "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
lg_real 'tor_egress_choice_active() { return 0; }; tor_egress_sync_ips() { echo 172.28.0.28; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
assert_eq "firewall install arms the choice marker before Compose" "$([ -d "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
assert_eq "P2Pool has its own boot-time choice marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active/p2pool" ] && echo yes)" yes
: >"$LG_ORDER"
lg_out=$(lg_real 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_choice_active() { return 0; }; tor_egress_sync_ips() { echo 172.28.0.28; }; apply_tor_egress_iptables() { tor_egress_verify_or_warn ok; }; tor_egress_enforced() { return 5; }; if compose_up -d; then echo rc=0; else echo "rc=$?"; fi')
assert_eq "failed live readback of selected exception blocks Compose" "$(cat "$LG_ORDER")" lan
assert_contains "readback failure propagates through refresh" "$lg_out" "rc=1"
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "failed refresh stops startup after a clearnet choice is disabled" "$(cat "$LG_ORDER")" $'lan\negress:refresh'
assert_eq "failed refresh removes the disabled boot choice before it runs" "$([ ! -e "$LGD/.pithead.lock.egress-choice-active/p2pool" ] && [ -d "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; env_get() { [ "$1" != TOR_EGRESS_FIREWALL ] || echo false; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; }; compose_up -d' >/dev/null
assert_eq "firewall opt-out cannot clear an unverified stale exception" "$([ -d "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "re-enabled firewall still blocks a failed refresh after opt-out" "$(cat "$LG_ORDER")" $'lan\negress:refresh'
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; }; compose_up -d' >/dev/null
assert_eq "successful enabled refresh clears the selected-choice marker" "$([ ! -e "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
lg_real 'env_get() { case "$1" in XVB_ENABLED) echo true ;; XVB_TOR_ENABLED) echo false ;; esac; }; tor_egress_sync_ips() { echo 172.28.0.29; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
assert_eq "XvB alone arms the choice marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
assert_eq "XvB has its own boot-time choice marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active/xvb" ] && echo yes)" yes
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "XvB removal also blocks a failed refresh" "$(cat "$LG_ORDER")" $'lan\negress:refresh'
lg 'apply_lan_guard() { :; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { :; }; compose_up -d' >/dev/null
assert_eq "successful XvB removal clears the marker" "$([ ! -e "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
lg_real 'tor_egress_choice_active() { return 0; }; tor_egress_sync_ips() { printf "%s\n" 172.28.0.28 172.28.0.29; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
lg 'apply_lan_guard() { :; }; tor_egress_choice_active() { [ "${1:-}" != xvb ]; }; tor_egress_sync_ips() { echo 172.28.0.28; }; apply_tor_egress_firewall() { return 1; }; compose_up -d' >/dev/null
assert_eq "failed refresh removes only the disabled XvB boot marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active/p2pool" ] && [ ! -e "$LGD/.pithead.lock.egress-choice-active/xvb" ] && echo yes)" yes
lg 'apply_lan_guard() { :; }; tor_egress_choice_active() { return 1; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { :; }; compose_up -d' >/dev/null
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "ordinary startup refuses when the egress rules cannot be installed" "$(cat "$LG_ORDER")" $'lan\negress:refresh'
: >"$LG_ORDER"
lg 'apply_lan_guard() { echo lan >>"$LG_ORDER"; }; env_get() { [ "$1" != TOR_EGRESS_FIREWALL ] || echo false; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { echo "egress:$1" >>"$LG_ORDER"; return 1; }; compose_up -d' >/dev/null
assert_eq "firewall opt-out still starts when the refresh fails" "$(tail -n 2 "$LG_ORDER")" $'egress:refresh\ncompose'
lg_real 'env_get() { case "$1" in DONATION_ENABLED) echo true ;; DONATION_TOR_ENABLED) echo false ;; esac; }; tor_egress_sync_ips() { echo 172.28.0.29; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
assert_eq "donation alone arms the choice marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
assert_eq "donation has its own boot-time choice marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active/donation" ] && echo yes)" yes
lg_real 'tor_egress_choice_active() { return 0; }; tor_egress_sync_ips() { printf "%s\n" 172.28.0.28 172.28.0.29; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
lg 'apply_lan_guard() { :; }; tor_egress_choice_active() { [ "${1:-}" != donation ]; }; tor_egress_sync_ips() { echo 172.28.0.28; }; apply_tor_egress_firewall() { return 1; }; compose_up -d' >/dev/null
assert_eq "failed refresh removes only the disabled donation boot marker" "$([ -d "$LGD/.pithead.lock.egress-choice-active/p2pool" ] && [ -d "$LGD/.pithead.lock.egress-choice-active/xvb" ] && [ ! -e "$LGD/.pithead.lock.egress-choice-active/donation" ] && echo yes)" yes
lg_real 'env_get() { case "$1" in DONATION_ENABLED) echo true ;; DONATION_TOR_ENABLED) echo false ;; esac; }; tor_egress_sync_ips() { echo 172.28.0.29; }; apply_tor_egress_iptables() { :; }; apply_tor_egress_firewall refresh' >/dev/null
lg 'apply_lan_guard() { :; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { :; }; compose_up -d' >/dev/null
assert_eq "successful donation removal clears the marker" "$([ ! -e "$LGD/.pithead.lock.egress-choice-active" ] && echo yes)" yes
echo "== startup makes the socket proxy rules readable, or says that it cannot (#4676) =="
LG_RULES="$LGD/build/socket-proxy/haproxy.cfg.template"
LG_UP='apply_lan_guard() { :; }; tor_egress_sync_ips() { :; }; apply_tor_egress_firewall() { :; }; compose_up -d'
mkdir -p "$LGD/build/socket-proxy"
echo rules >"$LG_RULES"
chmod 0600 "$LG_RULES"
lg_out=$(lg "$LG_UP" 2>&1)
assert_eq "owner-only socket proxy rules become readable for the proxies" "$(find "$LG_RULES" -perm -0004)" "$LG_RULES"
assert_not_contains "readable socket proxy rules bring no warning" "$lg_out" "haproxy.cfg.template"
lg_out=$(lg "chmod() { return 1; }; $LG_UP" 2>&1)
assert_not_contains "rules that are readable already bring no warning when chmod fails" "$lg_out" "haproxy.cfg.template"
chmod 0600 "$LG_RULES"
: >"$LG_ORDER"
lg_out=$(lg "chmod() { return 1; }; $LG_UP" 2>&1)
assert_contains "unreadable socket proxy rules bring a warning with the command to run" "$lg_out" "sudo chmod a+r '$LGD/build/socket-proxy/haproxy.cfg.template'"
assert_eq "unreadable socket proxy rules do not stop mining" "$(tail -n 1 "$LG_ORDER")" compose
rm -f "$LG_RULES"
lg_out=$(lg "$LG_UP" 2>&1)
assert_not_contains "an install without the rules file brings no warning" "$lg_out" "haproxy.cfg.template"
rmdir "$LGD/build/socket-proxy" "$LGD/build"
