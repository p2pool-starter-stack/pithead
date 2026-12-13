#!/usr/bin/env bash
set -euo pipefail
echo "== release gate declaration =="
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
gates="${1:-$ROOT/scripts/release/gates.json}"

jq -e '
    (.gates | length == 9) and
    (.gates | map(.name) | unique | length == 9) and
    all(.gates[0:8][]; .suites == ["tier4-kvm"] and .timeout_minutes == 240 and (has("after") | not)) and
    (.gates[0].phases == ["boot","update","install"]) and
    (.gates[1].phases == ["rig","rigmedia","media"] and .gates[1].require_complete == true) and
    (.gates[2].phases == ["fault","reset"]) and
    (.gates[3].phases == ["image-upgrade"]) and
    (.gates[4].phases == ["stack"]) and
    (.gates[5].phases == ["provision","setup-defaults"]) and
    (.gates[6].phases == ["crossupdate"]) and
    (.gates[7].phases == ["realupgrade"]) and
    (.gates[8].suites == ["tier4-e2e"] and (.gates[8] | has("phases") | not)) and
    (.gates[8].after == ["kvm-boot","kvm-rig","kvm-fault","kvm-image-upgrade","kvm-stack","kvm-realupgrade"])
' "$gates" >/dev/null || {
    echo 'the release gate declaration drifted from the nine-group battery' >&2
    exit 1
}
jq -e '[.. | objects | keys[]] | all(. as $k | ["gates","name","suites","phases","timeout_minutes","require_complete","after"] | index($k))' "$gates" >/dev/null || {
    echo 'the release gate declaration carries a field outside the allowed set' >&2
    exit 1
}

cut_doc=$(sed -n '/^## Cutting a release/,/^## Shipping a bad release/p' "$ROOT/docs/dev/appliance-release.md")
if [[ "$cut_doc" == *'phases: ["all"]'* || "$cut_doc" == *'boot,update,install,provision'* ]]; then
    echo 'appliance cut still prescribes the old KVM gate jobs' >&2
    exit 1
fi
echo 'release gates: nine named groups, no SHA, ref or status context, rig group require_complete, e2e after the KVM groups'
