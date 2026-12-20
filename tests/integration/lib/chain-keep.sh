# shellcheck shell=bash
#
# Chain-node keep (#2639): monerod and tari stay running across a branch deploy and its restore
# when the branch leaves their definitions alone.
#
# Sourced by e2e.sh, which supplies on_bench/ok/warn/step, RESTORE_DIR and E2E_DIR. The decisions
# are pure functions, driven with no ssh and no docker by selftest-e2e-chain-keep.sh; the bench
# reads around them are thin.
#
# The e2e checkout and the baseline drive the one pinned Compose project, and both chain services
# bind-mount checkout-relative paths (./build/monero/bitmonero.conf.template, ./build/tari,
# ./data/clearnet-state). Compose resolves them to absolute paths and hashes them into each
# service's config, so an up from the other checkout recreates both nodes even when nothing about
# them changed. The deploy therefore runs with PITHEAD_KEEP_RUNNING (lib/pithead/01-lifecycle.sh),
# which leaves them out of the up, and then recreates only the ones this file finds changed. The
# restore needs no knob: a kept node is the baseline's own container, so the baseline's own up
# finds it current and leaves it be. Only `pithead down` ever stopped it there.
#
# "Unchanged" means all three of these match between RESTORE_DIR and E2E_DIR (operator ruling):
#   config  the service's `docker compose config`, image and build dropped, with each mount that is
#           inside the checkout and read-only or under build/ rewritten to one placeholder
#   files   the content, mode and symlink targets of each of those rewritten mounts, so a branch
#           that edits only an entrypoint or a template is tested on it
#   image   the image ID, never the tag: a release baseline's :vX.Y.Z and the branch's :dev build
#           match only when they are the same object
# Two more conditions guard the comparison itself. The running node must be what RESTORE_DIR renders
# (chain_baseline_current), and tor must keep its container through the deploy: an up that
# recreated tor without a node in it would leave that node on dead Tor connections (#972).

CHAIN_SERVICES="monerod tari"
CHAIN_KEPT=""   # what the deploy left running from the baseline
CHAIN_BEFORE="" # snapshot before the deploy
CHAIN_MID=""    # snapshot when the restore starts, after the harness ran
CHAIN_READ_UPGRADED=0

# Input: `docker compose config --format json`. Args: $s the service, $d and $p the checkout as
# $PWD and as `pwd -P`. Output: {config, mounts}; mounts are {src, rel} for the content hash.
# shellcheck disable=SC2016 # a jq program: its $names are jq variables, not shell ones
CHAIN_NORMALIZE_JQ='
def rel($x): ($d + "/") as $a | ($p + "/") as $b
  | if ($x | startswith($a)) then "@CHECKOUT@/" + ($x | ltrimstr($a))
    elif ($x | startswith($b)) then "@CHECKOUT@/" + ($x | ltrimstr($b))
    else null end;
def hashed: .type == "bind" and rel(.source // "") != null
  and (.read_only == true or (rel(.source) | startswith("@CHECKOUT@/build/")));
. as $all | .services[$s] as $svc
| if $svc == null then error("no service " + $s) else . end
| { config: { service: ($svc | del(.image, .build)
                | .volumes = [ .volumes[]? | if hashed then .source = rel(.source) else . end ]),
              networks: (($all.networks // {}) | with_entries(select(.key as $k | ($svc.networks // {}) | has($k)))) },
    mounts: [ $svc.volumes[]? | select(hashed) | {src: .source, rel: rel(.source)} ] }'

# "config=<sha256> files=<sha256>" for one service as rendered in <dir>, or empty when it cannot be
# read. files= is "unreadable" when a mount's content could not be hashed. Hashes only: the config
# carries the node credentials, so it never leaves the box.
chain_fingerprint() { # <dir> <service>
    {
        printf 's=%q\nprog=%q\n' "$2" "$CHAIN_NORMALIZE_JQ"
        cat <<'FP'
set -o pipefail
norm=$(docker compose config --format json 2>/dev/null | jq -c --arg s "$s" --arg d "$PWD" --arg p "$(pwd -P)" "$prog" 2>/dev/null) || exit 1
config=$(printf '%s' "$norm" | jq -cS .config | sha256sum | cut -d' ' -f1)
files=$(printf '%s' "$norm" | jq -r '.mounts[] | [.src, .rel] | @tsv' | while IFS=$'\t' read -r src rel; do
    # Content, mode and symlink target: tari runs its entrypoint straight off the mount, so an
    # execute bit is part of what the node runs.
    if [ -d "$src" ]; then (cd "$src" && find . \( -type f -o -type l \) -printf '%p %m %y %l\n' | LC_ALL=C sort &&
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum) | sed "s|^|$rel |" || echo "$rel unreadable"
    elif [ -f "$src" ]; then h=$(sha256sum <"$src" | cut -d' ' -f1) && m=$(stat -L -c %a "$src") && echo "$rel $h $m" || echo "$rel unreadable"
    else echo "$rel missing"; fi
done)
case "$files" in *" unreadable"*|*" missing"*) files=unreadable ;; *) files=$(printf '%s' "$files" | sha256sum | cut -d' ' -f1) ;; esac
echo "config=$config files=$files"
FP
    } | on_bench "cd '$1' && bash -s" 2>/dev/null || true
}

# The image ID <dir>'s rendered config names for <service>; empty when it is not on the box.
chain_image_of() { # <dir> <service>
    on_bench "cd '$1' && ref=\$(docker compose config --format json 2>/dev/null | jq -r --arg s '$2' '.services[\$s].image // empty') && [ -n \"\$ref\" ] && docker image inspect --format '{{.Id}}' \"\$ref\" 2>/dev/null" 2>/dev/null || true
}

# One "<service> <container-id> <started-at> <image-id>" line per RUNNING chain service and tor.
chain_snapshot() {
    {
        printf 'services=%q\n' "$CHAIN_SERVICES tor"
        cat <<'SNAP'
set -e -o pipefail
for s in $services; do
    ids=$(docker ps -q --filter label=com.docker.compose.project=pithead --filter "label=com.docker.compose.service=$s" --filter status=running) || exit 1
    [ -z "$ids" ] || docker inspect --format "$s {{.Id}} {{.State.StartedAt}} {{.Image}}" "${ids%%$'\n'*}" || exit 1
done
SNAP
    } | on_bench 'bash -s' 2>/dev/null
}

# Field <n> (2 id, 3 started-at, 4 image) of <service>'s line in a snapshot; empty when absent.
chain_snap_get() { # <snapshot> <service> <n>
    printf '%s\n' "$1" | awk -v s="$2" -v n="$3" '$1 == s { print $n; exit }'
}

# yes when <service>'s running container is what RESTORE_DIR renders: its Compose config-hash label
# equals `docker compose config --hash` there, under the STACK_VERSION pithead would export
# (export_build_provenance). Otherwise the node came from somewhere else (an aborted run, a
# fallback RESTORE_DIR), and comparing RESTORE_DIR's rendering says nothing about it.
chain_baseline_current() { # <service>
    {
        printf 's=%q\n' "$1"
        cat <<'CUR'
if [ -f dashboard/Dockerfile ]; then STACK_VERSION=dev; else STACK_VERSION="v$(tr -d ' \t\r\n' <VERSION)"; fi
export STACK_VERSION
want=$(docker compose config --hash "$s" 2>/dev/null | awk -v s="$s" '$1 == s { print $2 }')
have=$(docker ps -q --filter label=com.docker.compose.project=pithead --filter "label=com.docker.compose.service=$s" --filter status=running | head -n1 |
    xargs -r docker inspect --format '{{index .Config.Labels "com.docker.compose.config-hash"}}')
if [ -n "$want" ] && [ "$want" = "$have" ]; then echo yes; else echo no; fi
CUR
    } | on_bench "cd '$RESTORE_DIR' && bash -s" 2>/dev/null || true
}

# Pure. keep, or "recreate <what differs>". An unreadable or missing input never reads as a match.
# tor is every node's: monerod's depends_on carries restart: true (#972), and tari holds tor's
# control and SOCKS sessions, so a node kept across a tor recreate would sit on dead connections.
chain_keep_verdict() { # <baseline-fp> <branch-fp> <baseline-image> <branch-image> <tor-before> <tor-after> <baseline-current>
    local why=""
    [ "$7" = yes ] || why="baseline"
    { [ -n "$1" ] && [ "$1" = "$2" ] && [ "${1#*files=unreadable}" = "$1" ]; } || why="${why:+$why, }definition"
    { [ -n "$3" ] && [ "$3" = "$4" ]; } || why="${why:+$why, }image"
    { [[ "$5" =~ ^[^[:space:]]+\ [^[:space:]]+$ ]] && [ "$5" = "$6" ]; } || why="${why:+$why, }tor"
    if [ -z "$why" ]; then echo keep; else echo "recreate $why"; fi
}

chain_read_same() {
    local svc
    for svc in $CHAIN_SERVICES tor; do
        [ -n "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 2)" ] || return 1
        [ "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 2) $(chain_snap_get "$CHAIN_BEFORE" "$svc" 3)" = \
            "$(chain_snap_get "$1" "$svc" 2) $(chain_snap_get "$1" "$svc" 3)" ] || return 1
    done
}

chain_read_running() {
    local now
    now="$(chain_snapshot)" || return 1
    chain_read_same "$now"
}

chain_read_unchanged() {
    local now svc verdict tor
    now="$(chain_snapshot)" || return 1
    chain_read_same "$now" || return 1
    tor="$(chain_snap_get "$CHAIN_BEFORE" tor 2) $(chain_snap_get "$CHAIN_BEFORE" tor 3)"
    for svc in $CHAIN_SERVICES tor; do
        verdict="$(chain_keep_verdict "$(chain_fingerprint "$RESTORE_DIR" "$svc")" \
            "$(chain_fingerprint "$E2E_DIR" "$svc")" \
            "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 4)" "$(chain_image_of "$E2E_DIR" "$svc")" \
            "$tor" "$(chain_snap_get "$now" tor 2) $(chain_snap_get "$now" tor 3)" \
            "$(chain_baseline_current "$svc")")"
        [ "$verdict" = keep ] || return 1
    done
}

chain_read_restore_prepare() {
    chain_read_unchanged || {
        warn "chain: late difference before restore under the read guard; refusing destructive fallback"
        warn "  the chain nodes were left as the guard found them and the branch stack is still up; reconcile it from $RESTORE_DIR"
        return 1
    }
    CHAIN_MID="$(chain_snapshot)" || return 1
}

chain_read_restore_proof() {
    chain_read_unchanged || {
        warn "chain: restore changed a protected container"
        # shellcheck disable=SC2034
        RESTORE_PROOF_FAILED=1
    }
}

# Deploy the branch with the running chain services held out of the up, then recreate the ones
# whose definition, mounted files or image differ from the baseline's. Sets CHAIN_KEPT.
deploy_keeping_chain() {
    local held="" recreate="" svc verdict after
    CHAIN_KEPT=""
    CHAIN_BEFORE="$(chain_snapshot)" || {
        warn "chain: cannot read the pre-deploy snapshot; refusing upgrade"
        return 1
    }
    # Mint isolated identities after the baseline snapshot, before any consumer starts.
    if [ "${ROTATE_FIXTURE_REQUIRED:-0}" = 1 ]; then bootstrap_rotate_onion_fixture || return 1; fi
    for svc in $CHAIN_SERVICES; do [ -z "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 2)" ] || held="$held $svc"; done
    held="${held# }"
    if [ "${CI_CHAIN_SAFE_READ:-0}" = 1 ]; then
        [ "$held" = "$CHAIN_SERVICES" ] && [ -n "$(chain_snap_get "$CHAIN_BEFORE" tor 2)" ] || return 1
        for svc in $CHAIN_SERVICES tor; do
            [ "$(chain_baseline_current "$svc")" = yes ] || return 1
            [ "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 4)" = "$(chain_image_of "$RESTORE_DIR" "$svc")" ] || return 1
        done
        chain_read_running || return 1
        CHAIN_READ_UPGRADED=1
        on_bench "cd '$E2E_DIR' && CI_CHAIN_SAFE_READ=1 PITHEAD_KEEP_RUNNING='$held tor' ./pithead upgrade" || return 1
        chain_read_unchanged || {
            warn "chain: late difference under the read guard; refusing recreate"
            return 1
        }
        CHAIN_KEPT="$held"
        return 0
    fi
    [ -n "$held" ] || {
        on_bench "cd '$E2E_DIR' && ./pithead upgrade"
        return
    }
    on_bench "cd '$E2E_DIR' && PITHEAD_KEEP_RUNNING='$held' ./pithead upgrade" || return 1
    after="$(chain_snapshot)" || {
        warn "chain: cannot read the post-upgrade snapshot"
        return 1
    }
    # The held-out up built nothing for them; build monerod now so its image ID can be compared.
    case " $held " in *" monerod "*) on_bench "cd '$E2E_DIR' && docker compose build monerod >/dev/null 2>&1" || {
        warn "building the branch's monerod image failed in $E2E_DIR"
        return 1
    } ;;
    esac
    for svc in $held; do
        verdict="$(chain_keep_verdict "$(chain_fingerprint "$RESTORE_DIR" "$svc")" "$(chain_fingerprint "$E2E_DIR" "$svc")" \
            "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 4)" "$(chain_image_of "$E2E_DIR" "$svc")" \
            "$(chain_snap_get "$CHAIN_BEFORE" tor 2) $(chain_snap_get "$CHAIN_BEFORE" tor 3)" \
            "$(chain_snap_get "$after" tor 2) $(chain_snap_get "$after" tor 3)" "$(chain_baseline_current "$svc")")"
        if [ "$verdict" = keep ]; then
            if [ "$(chain_snap_get "$CHAIN_BEFORE" "$svc" 2) $(chain_snap_get "$CHAIN_BEFORE" "$svc" 3)" != \
                "$(chain_snap_get "$after" "$svc" 2) $(chain_snap_get "$after" "$svc" 3)" ]; then
                warn "chain: $svc restarted or disappeared during the scoped upgrade instead of staying running"
                return 1
            fi
            CHAIN_KEPT="${CHAIN_KEPT:+$CHAIN_KEPT }$svc"
            ok "chain: $svc unchanged by the branch — left running (container $(chain_snap_get "$CHAIN_BEFORE" "$svc" 2 | cut -c1-12))"
        else
            recreate="$recreate $svc"
            step "chain: $svc differs from the baseline (${verdict#recreate }) — recreating it from the branch"
        fi
    done
    [ -n "$recreate" ] || return 0
    on_bench "cd '$E2E_DIR' && ${CHAIN_KEPT:+PITHEAD_KEEP_RUNNING='$CHAIN_KEPT' }./pithead up"
}

# Restore side, in place of the old `pithead down`, which did two things a converge does not:
#   - it removed the containers and networks the baseline does not define (a branch that adds a
#     service or a network); those are removed here by name.
#   - it removed mining_net. A --subnet phase that dies mid-move leaves the bridge on the other
#     subnet, and Compose cannot move an attached bridge (scenarios.sh), so the baseline's up would
#     ask for its static addresses on the wrong one. Only then is the baseline's own `down` run.
chain_restore_prepare() {
    [ "${CI_CHAIN_SAFE_READ:-0}" != 1 ] || {
        chain_read_restore_prepare || {
            if [ "$CHAIN_READ_UPGRADED" = 1 ]; then
                wallet_fixture_restore || warn "chain: wallet fixture restore failed on the refused restore; its receipt stays armed"
            elif [ -n "${WALLET_CACHE_SNAPSHOT:-}" ]; then
                warn "chain: no branch upgrade ran, so the baseline wallet was left running untouched; its fixture receipt stays armed"
            fi
            exit 1
        }
        return 0
    }
    local out line
    CHAIN_MID="$(chain_snapshot)" || CHAIN_MID=unreadable
    out="$(
        on_bench "cd '$RESTORE_DIR' && bash -s" 2>/dev/null <<'PREP' || true
known=$(docker compose config --services 2>/dev/null)
[ -z "$known" ] || docker ps -a --filter label=com.docker.compose.project=pithead --format '{{.ID}} {{.Label "com.docker.compose.service"}}' |
    while read -r id svc; do printf '%s\n' "$known" | grep -qxF "$svc" || { docker rm -f "$id" >/dev/null && echo "removed $svc"; }; done
nets=$(docker compose config --format json 2>/dev/null | jq -r '.networks[]?.name // empty')
[ -z "$nets" ] || docker network ls --filter label=com.docker.compose.project=pithead --format '{{.Name}}' |
    while read -r n; do [ -z "$n" ] || printf '%s\n' "$nets" | grep -qxF "$n" || { docker network rm "$n" >/dev/null 2>&1 && echo "removed network $n"; }; done
want=$(docker compose config --format json 2>/dev/null | jq -r '.networks.mining_net.ipam.config[0].subnet // empty')
have=$(docker network inspect mining_net --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' 2>/dev/null | awk '{ print $1 }')
if [ -n "$want" ] && [ -n "$have" ] && [ "$want" != "$have" ]; then
    if ./pithead down >/dev/null 2>&1; then echo "down $have"; else echo "down-failed $have"; fi
fi
PREP
    )"
    while IFS= read -r line; do
        case "$line" in
        removed\ network\ *) step "removed a network the baseline does not define: ${line#removed network }" ;;
        removed\ *) step "removed a service the baseline does not define: ${line#removed }" ;;
        down\ *) step "mining_net is on ${line#down } — took the stack down so the baseline can recreate its network" ;;
        down-failed\ *) warn "mining_net is on ${line#down-failed }, and the baseline's 'pithead down' failed" ;;
        esac
    done <<<"$out"
}

# Pure. One "<verdict> <service>" line per chain service that ran before the deploy:
#   untouched  the same container, never restarted
#   restarted  the same container, started again during the run (--lifecycle restarts the stack)
#   recreated  a different container; expected when the deploy or the harness recreated it
#   broken     the deploy kept it, the harness left it the baseline's container (a restart does
#              not change that), and the RESTORE recreated or restarted it: the one outcome this
#              file exists to prevent
#   gone       not running now
grade_chain_restore() { # <kept> <before> <mid> <after>
    local svc b_id b_st m_id m_st a_id a_st
    for svc in $CHAIN_SERVICES; do
        b_id="$(chain_snap_get "$2" "$svc" 2)" b_st="$(chain_snap_get "$2" "$svc" 3)"
        [ -n "$b_id" ] || continue
        m_id="$(chain_snap_get "$3" "$svc" 2)" m_st="$(chain_snap_get "$3" "$svc" 3)"
        a_id="$(chain_snap_get "$4" "$svc" 2)" a_st="$(chain_snap_get "$4" "$svc" 3)"
        if [ -z "$a_id" ]; then
            echo "gone $svc"
        elif case " $1 " in *" $svc "*) true ;; *) false ;; esac && [ "$m_id" = "$b_id" ] && [ "$a_id $a_st" != "$m_id $m_st" ]; then
            echo "broken $svc"
        elif [ "$a_id" = "$b_id" ]; then
            if [ "$a_st" = "$b_st" ]; then echo "untouched $svc"; else echo "restarted $svc"; fi
        else
            echo "recreated $svc"
        fi
    done
}

# A previously running node must survive restore even when the image census was unavailable.
chain_restore_proof() {
    local line after rc=0
    [ -n "$CHAIN_BEFORE" ] || return 0
    [ "$CHAIN_MID" != unreadable ] || {
        warn "restore proof: pre-restore chain snapshot unreadable"
        return 1
    }
    after="$(chain_snapshot)" || {
        warn "restore proof: final chain snapshot unreadable"
        return 1
    }
    while IFS= read -r line; do
        case "$line" in
        untouched\ *) ok "restore proof: ${line#* } is the same container, never restarted, as before the deploy" ;;
        restarted\ *)
            if [ "${MODE:-}" = chain-safe ] && case " $CHAIN_KEPT " in *" ${line#* } "*) true ;; *) false ;; esac then
                warn "restore proof: ${line#* } restarted during a chain-safe run"
                rc=1
            else ok "restore proof: ${line#* } is the same container as before the deploy, restarted in place"; fi
            ;;
        recreated\ *)
            if [ "${MODE:-}" = chain-safe ] && case " $CHAIN_KEPT " in *" ${line#* } "*) true ;; *) false ;; esac then
                warn "restore proof: ${line#* } was recreated during a chain-safe run"
                rc=1
            else step "restore proof: ${line#* } was recreated during this run (the branch changed it, or a phase did)"; fi
            ;;
        broken\ *)
            warn "restore proof: ${line#* } was kept through the deploy and the harness, and the RESTORE recreated or restarted it."
            warn "  Not a credential mismatch: the chain-node keep failed (#2639). A restart policy, tor auto-heal or the"
            warn "  clearnet supervisor restarting the node in the restore window reads the same; check its logs first."
            rc=1
            ;;
        gone\ *)
            warn "restore proof: ${line#* } ran before the deploy and is not running now."
            rc=1
            ;;
        esac
    done < <(grade_chain_restore "$CHAIN_KEPT" "$CHAIN_BEFORE" "$CHAIN_MID" "$after")
    return "$rc"
}
