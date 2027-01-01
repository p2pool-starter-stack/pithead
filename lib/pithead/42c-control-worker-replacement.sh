_control_worker_internal_refusal() { # <host>
    printf 'a worker descriptor points at %s, which resolves inside this host'"'"'s own network — a rig'"'"'s control address must be a distinct machine on your LAN, not this host or one of its own containers.' "$1"
}

control_worker_replacement() { # <staged-file>
    jq -r --slurpfile live "$CONFIG_FILE" '
        def first_by_name: reduce (.[] | select(type == "object" and (.name | type) == "string")) as $w
            ({}; if has($w.name) then . else .[$w.name] = $w end);
        ($live[0].workers.list // []) as $a | .workers.list as $b | ($b | first_by_name) as $is
        | if any($a | first_by_name | .[]; .name as $n
              | has("rig_id") and ($is | has($n)) and $is[$n].rig_id != .rig_id) | not then empty
          elif ($a | length) != ($b | length) then "the rig list changes length"
          else [range($a | length) | select($a[.] != $b[.])] as $d
          | if ($d | length) != 1 then "more than one entry changes" else
              $a[$d[0]] as $o | $b[$d[0]] as $n
              | ([($o + $n) | keys[] | . as $k
                  | select(($o | has($k)) != ($n | has($k)) or $o[$k] != $n[$k])]
                 - ["rig_id", "host", "port", "control_port", "token", "api_token"]) as $other
              | if $o.name != $n.name then "the name changes"
                elif ($other | length) > 0 then "other settings change too: \($other | join(", "))"
                elif ($n.rig_id | type) != "string" or ($n.rig_id | length) != 32
                    or ($n.rig_id | test("^[0-9a-f]{32}$") | not) then "the new rig_id is missing or malformed"
                elif ([$b[] | select(.rig_id == $n.rig_id)] | length) > 1 then "another entry already has that rig_id"
                elif ($n.token // "") == "" or $n.token == $o.token or $n.token == $o.api_token
                    then "the token is not the new stick\u0027s own"
                elif ($n.api_token // "") != "" and ($n.api_token == $o.token or $n.api_token == $o.api_token)
                    then "api_token still carries the old stick\u0027s credential"
                elif ($n.host // "") == "" then "the new entry has no host"
                else "ok \($n.name) \($n.host)" end
            end
          end' "$1" 2>/dev/null
}
