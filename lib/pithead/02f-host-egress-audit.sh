HOST_EGRESS_AUDIT_NFT_TABLE="pithead_egress_audit"
HOST_EGRESS_AUDIT_LOG_PREFIX="pithead-egress-audit: "
HOST_EGRESS_AUDIT_LAN_SET="127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10"

host_egress_audit_role() {
    case "${PITHEAD_EGRESS_ROLE:-}" in
    rig)
        printf '%s\n' rig
        return 0
        ;;
    esac
    printf '%s\n' appliance
}

host_egress_audit_env() {
    local line
    if declare -F env_get >/dev/null 2>&1; then
        env_get "$1" 2>/dev/null
        return 0
    fi
    line=$(grep -E "^$1=" "${ENV_FILE:-/data/pithead/.env}" 2>/dev/null | head -n 1) || true
    line=${line#*=}
    case "$line" in
    \"*\") line=${line:1:${#line}-2} ;;
    esac
    printf '%s\n' "$line"
}

donation_destination_is_clearnet() {
    local file="${DONATION_DESTINATION_FILE:-${SCRIPT_DIR:-$(dirname "${ENV_FILE:-/data/pithead/.env}")}/dashboard/mining_dashboard/config/donation.json}"
    [ -f "$file" ] || return 1
    # jq accepts a byte-order mark and bad UTF-8, which the dashboard loader rejects.
    [ "$(head -c 3 "$file")" != $'\xef\xbb\xbf' ] && iconv -f UTF-8 -t UTF-8 "$file" >/dev/null 2>&1 || return 1
    jq -s -e '
        length == 1 and (.[0]
        | type == "object"
        and (.recipient | type == "string")
        and (.project_address | type == "string")
        and (.endpoint | type == "string")
        and (.kind | type == "string")
        and ((has("tls_fingerprint") | not) or (.tls_fingerprint | type == "string"))
        and (.recipient | length >= 1 and length <= 40 and ((explode | any(. < 32)) | not) and (test("\\A\\s*\\z") | not))
        and (.project_address | test("\\A4[1-9A-HJ-NP-Za-km-z]{94}\\z"))
        and .kind == "clearnet"
        and ((.endpoint | capture("\\A(?<host>[^:]+):(?<port>[0-9]{1,5})\\z")) as $m
            | ($m.port | tonumber >= 1 and tonumber <= 65535)
            and ($m.host | length <= 253)
            and (($m.host | ascii_downcase | endswith(".onion")) | not)
            and (($m.host | split(".")) | all(test("\\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\z"))))
        and ((.tls_fingerprint // "") | test("\\A[0-9a-fA-F]{64}\\z")))
    ' "$file" >/dev/null 2>&1
}
host_egress_audit_choices() {
    local c="" on=true off=false
    [ "$(host_egress_audit_env MONERO_CLEARNET_SYNC)" = "$on" ] && c="monero"
    [ "$(host_egress_audit_env TARI_CLEARNET_SYNC)" = "$on" ] && c="$c tari"
    [ "$(host_egress_audit_env P2POOL_CLEARNET)" = "$on" ] && c="$c p2pool"
    [ "$(host_egress_audit_env XVB_ENABLED)" = "$on" ] && [ "$(host_egress_audit_env XVB_TOR_ENABLED)" = "$off" ] && c="$c xvb"
    [ "$(host_egress_audit_env DONATION_ENABLED)" = "$on" ] && [ "$(host_egress_audit_env DONATION_TOR_ENABLED)" = "$off" ] && donation_destination_is_clearnet && c="$c donation"
    printf '%s\n' "$c"
}

render_host_egress_audit_nft() {
    local role="${1:-}" map="${2:-data/egress-map.tsv}" nets="${3:-$HOST_EGRESS_AUDIT_LAN_SET}"
    local choices="${4-$(host_egress_audit_choices)}"
    case "$role" in appliance | rig) ;; *) return 1 ;; esac
    [ -r "$map" ] || return 1
    awk -v role="$role" -v nets="$nets" -v table="$HOST_EGRESS_AUDIT_NFT_TABLE" -v prefix="$HOST_EGRESS_AUDIT_LOG_PREFIX" -v choices="$choices" '
        BEGIN { FS = "\t"; lan = 0 }
        NR == 1 { next }
        NF < 7 { next }
        $1 == role && $5 == "lan" { lan = 1 }
        $1 == role && NF >= 8 && $8 != "-" {
            split($8, a, " ")
            if ((a[2] != "tcp" && a[2] != "udp") || a[3] !~ /^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$/) next
            label = a[1]
            if (label ~ /^choice:/) {
                key = substr(label, 8)
                if (key == "" || index(" " choices " ", " " key " ") == 0) next
                label = "choice"
            } else if (label != "allowlisted") next
            m = split(a[3], ps, ",")
            other = (label == "choice" ? "allowlisted" : "choice")
            for (k = 1; k <= m; k++) {
                if (index("," seen[label, a[2]] ",", "," ps[k] ",") > 0) continue
                if (index("," seen[other, a[2]] ",", "," ps[k] ",") > 0) continue
                seen[label, a[2]] = seen[label, a[2]] "," ps[k]
                ports[label, a[2]] = (ports[label, a[2]] == "" ? ps[k] : ports[label, a[2]] ", " ps[k])
            }
        }
        END {
            set = ""
            n = split(nets, parts, " ")
            for (i = 1; i <= n; i++) { if (parts[i] == "") continue; set = (set == "" ? parts[i] : set ", " parts[i]) }
            gate = "oifname != \"lo\" ct state != { established, related }"
            v6 = "meta nfproto ipv6 oifname != \"lo\" ct state != { established, related }"
            if (lan && set != "") gate = gate " ip daddr != { " set " }"
            print "add table inet " table
            print "delete table inet " table
            print "table inet " table " {"
            print "  chain output {"
            print "    type filter hook output priority -150; policy accept;"
            print "    oifname \"lo\" counter comment \"loopback\""
            print "    ct state established,related counter comment \"reply\""
            if (lan && set != "") print "    ip daddr { " set " } counter comment \"lan\""
            n4 = "224.0.0.0/4, 169.254.0.0/16, 255.255.255.255"
            n6 = "fe80::/10, ff00::/8"
            print "    " gate " ip daddr { " n4 " } counter comment \"noise\""
            print "    " v6 " ip6 daddr { " n6 " } counter comment \"noise\""
            print "    " v6 " ip6 daddr != { " n6 " } icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-query, mld-listener-report, mld-listener-done, mld2-listener-report } counter comment \"noise\""
            split("allowlisted choice", labels, " ")
            split("tcp udp", protos, " ")
            for (i = 1; i <= 2; i++) {
                l = labels[i]
                for (q = 1; q <= 2; q++) {
                    p = protos[q]
                    if (ports[l, p] == "") continue
                    print "    " gate " ip daddr != { " n4 " } " p " dport { " ports[l, p] " } counter comment \"" l "\""
                    print "    " v6 " ip6 daddr != { " n6 " } " p " dport { " ports[l, p] " } counter comment \"" l "\""
                }
            }
            print "    " gate " counter comment \"would_drop\""
            if (lan && set != "") print "    " v6 " counter comment \"would_drop\""
            print "    " gate " limit rate 30/second log prefix \"" prefix "\""
            if (lan && set != "") print "    " v6 " limit rate 30/second log prefix \"" prefix "\""
            print "  }"
            print "}"
        }
    ' "$map"
}

apply_host_egress_audit() {
    [ "$OS_TYPE" = "Linux" ] || return 0
    command -v nft >/dev/null 2>&1 || return 0
    local map="${1:-}" role out state
    if [ -z "$map" ]; then
        map="data/egress-map.tsv"
        [ -r "$map" ] || map="${PITHEAD_EGRESS_AUDIT_SHARE_MAP:-/usr/share/pithead/egress-map.tsv}"
    fi
    [ -r "$map" ] || return 0
    role=$(host_egress_audit_role)
    out=$(render_host_egress_audit_nft "$role" "$map") || {
        warn "egress-audit:render-failed — could not render the log-only host egress audit table from $map; the audit view is not loaded."
        return 1
    }
    [ -n "$out" ] || return 0
    state="${PITHEAD_EGRESS_AUDIT_STATE:-/run/pithead/egress-audit.rules}"
    if sudo -n nft list table inet "$HOST_EGRESS_AUDIT_NFT_TABLE" >/dev/null 2>&1 &&
        [ -f "$state" ] && printf '%s\n' "$out" | cmp -s - "$state"; then
        log "Host egress audit table already loaded (inet $HOST_EGRESS_AUDIT_NFT_TABLE) — the ruleset is unchanged, so the counters keep accumulating."
        return 0
    fi
    if printf '%s\n' "$out" | sudo nft -f -; then
        sudo mkdir -p "${state%/*}" 2>/dev/null || true
        printf '%s\n' "$out" | sudo tee "$state" >/dev/null 2>&1 || true
        log "Log-only host egress audit table loaded (inet $HOST_EGRESS_AUDIT_NFT_TABLE) — outbound flows are counted and logged, none dropped."
    else
        warn "egress-audit:load-failed — could not load the log-only host egress audit table; nothing is dropped, but host flows are not counted or logged."
        return 1
    fi
}

warn_host_egress_audit_absent() {
    if ! is_appliance && [ ! -r data/egress-map.tsv ]; then
        dr_info "Host egress audit check skipped — this install does not include the audit; it loads on the appliance and on source checkouts."
        return 0
    fi
    dr_warn_surface "The log-only host egress audit table is not loaded — nothing on this host counts or logs what a host-wide default drop would have blocked. Run './pithead up' to load it; boots restore it from then on." "The log-only host egress audit table is not loaded on this machine. Restart the machine to load it."
}

remove_host_egress_audit() {
    [ "$OS_TYPE" = "Linux" ] || return 0
    command -v nft >/dev/null 2>&1 || return 0
    sudo rm -f "${PITHEAD_EGRESS_AUDIT_STATE:-/run/pithead/egress-audit.rules}" >/dev/null 2>&1 || true
    sudo -n nft delete table inet "$HOST_EGRESS_AUDIT_NFT_TABLE" 2>/dev/null || true
}

host_egress_audit_counters() {
    local out
    command -v nft >/dev/null 2>&1 || return 2
    command -v jq >/dev/null 2>&1 || return 3
    tor_egress_priv nft list tables >/dev/null 2>&1 || return 3
    out=$(tor_egress_priv nft -j list table inet "$HOST_EGRESS_AUDIT_NFT_TABLE" 2>/dev/null) || return 1
    jq -ce 'def counters: [.nftables[]? | select(has("rule")) | (.rule.expr[]? | select(has("counter")) | .counter | {packets, bytes})];
        def class($c): [.nftables[]? | select(has("rule")) | .rule | select(.comment == $c)
            | .expr[]? | select(has("counter")) | .counter.packets];
        def by($c): class($c) | add // 0;
        select((class("would_drop") | length) > 0 and all(counters[]; .packets | type == "number"))
        | by("would_drop") as $w | by("allowlisted") as $a | by("choice") as $o | by("noise") as $n
        | {counters: counters, would_drop: $w, allowlisted: $a, choice: $o, noise: $n,
           outside: ([$w - $a - $o - $n, 0] | max)}' <<<"$out" || return 3
}
