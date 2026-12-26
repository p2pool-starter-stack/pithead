# Destructive recovery matrix

The `recovery` phase exercises recovery after destructive operations on a real two-slot appliance.

Run it as a separate `tier4-kvm` job with `phases: ["recovery"]`; the phase is not part of
`--phase all`. [The harness README](README.md#two-slot-recovery) describes how it builds the
previous-release A and candidate B slots. A failed preparation stage is named without printing
wizard credentials.

## Applicable cells

| Platform and operation | Recovery routes |
|---|---|
| Appliance `config-reset` | Wizard setup; wizard backup upload; CLI `down`, encrypted `restore`, then `up` |
| Appliance `factory-reset` | Wizard setup; wizard backup upload; CLI `down`, encrypted `restore`, then `up` |
| Appliance **Set up again**, starting with saved settings | **Keep it**; submit the setup form; wizard backup upload |
| DIY `config-reset` | CLI encrypted restore and `up`, in the lifecycle reset-restore leg |
| DIY `uninstall` | Setup from kept configuration, in the existing uninstall round trip; encrypted CLI restore and `up` |

**Set up again** is a separate operation, following
[the saved-settings flow](../../docs/appliance.md#set-up-again).
The reset cells do not use it: resets erase the saved settings that distinguish that operation
from fresh wizard setup. Each reset records that combination as a `by-design` skip.
DIY has no appliance setup page or boot-menu operation, and the appliance uses its two resets
instead of DIY uninstall. Those combinations are also recorded `by-design`, with pointers to
[the two resets](../../docs/appliance.md#starting-over-the-two-resets) and
[DIY uninstall](../../docs/operations.md#what-uninstall-removes).

The cells run in this order: the `config-reset` cells, the **Set up again** cells, then the
`factory-reset` cells. The first failure stops the run. A first-boot wizard is entered with the
console token of that boot; **Set up again** also checks the token against the boot journal.

## Assertions

Before each destructive cell, take an encrypted backup off the guest, capture every project
container ID, and plant sentinels in both configured Monero and Tari chain directories.
The first cell, `config-reset` then wizard setup, takes no backup and additionally requires
Compose shutdown to exit 0 without its retry, and unchanged machine and Tor identities.
After reset, require the actual setup page and a readable all-state container census containing
none of the old IDs. Config reset preserves the sentinels; factory reset erases both before any
recovery route runs. Factory reset cannot erase the external backup used by the restore cells.

After recovery, require settled successful provisioning, a rendered environment, passing status
and doctor, no wizard container, healthy Caddy, and a dashboard HTTP response rather than the
setup page. Require the old container IDs to remain absent. Reboot through the provisioned health
gate, wait for its current-boot commit message, then reboot once more. Both observations must
retain the candidate's exact source and marker, good primary slot B, both good slots with zero
TRY counters, and `ORDER=B A`. Mount the inactive slot read-only to verify that its exact previous
release source still exists. A failed cell remains red and stops the matrix rather than repairing
bootloader state to continue.

The saved-settings cells require a saved coordinator role. **Keep it** must preserve the exact
configuration hash. All three cells run the same commit and extra-reboot checks.
The DIY lifecycle cells require healthy web ownership, original configuration and secret
fingerprints after restore, and no surviving pre-operation project containers.
If the DIY uninstall cell fails after `uninstall`, the harness runs `render` and `up` to return the
box to a working stack. The failed row stays.

`selftest-recovery.sh` checks slot/source/TRY/fallback parsing and both reboot boundaries.
Its explicit rejection controls fail if a wrong source, an overlapping container ID or a changed
identity fingerprint is accepted. The integration selftests drive restore failures and census failures without Docker.
They are tier-1 helper checks, not appliance or DIY runtime proof. The RC gate runs this phase
separately from the reset/stack group; the full matrix must not share that group's timeout.
