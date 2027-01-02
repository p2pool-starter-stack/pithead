# shellcheck shell=bash
node_preflight_loopback_self_test() {
    local expect="Only a private address is accepted"
    local loop_response='{"error":"Only a private address is accepted: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10 or fc00::/7.","node_probe":{"ok":false,"configured":1,"probed":1,"probes":[{"target":"tari","reason":"address","ok":false}]}}'
    local loop_state='{"stage":"setup","config":{"monero":{"wallet_address":"wallet"},"tari":{"remote":{"host":"127.0.0.1"}}}}'
    node_preflight_refused "$loop_response" "$loop_state" wallet 127.0.0.1 address "$expect" || return 1
    ! node_preflight_refused "$loop_response" "$loop_state" wallet 10.20.30.40 address "$expect" || return 1
    echo "node-preflight-loopback-leg self-test: loopback refusal and non-loopback control passed"
}
