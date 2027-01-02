# Persisted release migration proof

Submit the provision phase with `old_image=true`. The runner supplies its
verified cached image as `PITHEAD_OLD_IMAGE`, keeping its normal checksum,
registry, signing-trust and reservation checks. The battery records the selected
guest's full BUILD_COMMIT and requires it to be an ancestor of a verified
develop integration line commit and outside the PR commits. It considers
`refs/remotes/origin/` and `refs/heads/` refs named exactly `develop` or
`develop-v` followed by dotted numbers — the release lines, whose local refs
the runner's full mirror checkout carries — so branches merely starting with
`develop` never pass for a line. It prefers the line whose merge-base with the
candidate is newest (ties prefer the remote-tracking ref), so a `develop-v*`
PR takes its baseline from its own line, and records the selected ref and full
SHA. None resolving to a commit is an explicit failure, as is missing,
malformed or unmerged baseline source. The baseline and candidate share VERSION but are identified by
BUILD_COMMIT. An exact RC2 selector is not required; bench-ci#1629 is not a
prerequisite. The owner's appliance provides the exact RC2-to-RC3 acceptance.

After the earlier provision legs, the battery provisions that disposable old
guest with explicit local Monero/Tari wizard answers, including the reserved
Tari wallet. This avoids an old wizard capacity default of Tari off omitting
the wallet before the later full-config preview. Ordinary capture callers keep
the wizard's defaults. After apply, the host's persisted `config.json` must
explicitly report local Monero; a missing, malformed or remote-mode config
fails before seeding. The fixture does not infer mode from an absent dotenv
key. It enables the guest miner, waits
for an existing snapshot (up to 30 polls, 2 s apart, `MIGRATION_SEED_POLLS` overrides), stops the old dashboard and seeds its release through
that inspected image's `StateManager.save_snapshot`. It records the dashboard
image ID. The writer runs as UID:GID 1000:1000 against its existing database
mount, without network access. An independent SQLite connection must confirm
persistence; the database's owner, mode and inode must stay unchanged. The old
dashboard stays stopped until upgrade. A failed seed prints its reason as an `info` line: the last poll's exit status and output with the dashboard container's state and log tail, or the writer's output.

The candidate's migration boot must record its BUILD_COMMIT, durable marker
claim with the booted A/B slot, P2Pool and proxy stopped at the ordinary health
gate, an unattended bootloader commit, and local-chain startup after commit.
The startup probe inspects the shipped `monerod` and `tari` container names and
requires both to be running before remote recovery configuration.
Missing hold or commit evidence prevents remote recovery configuration. The
existing reserved `PITHEAD_OS_MONERO_*` and `PITHEAD_OS_TARI_*` inputs are then
applied through the authenticated configuration flow. A fresh persisted release,
direct synchronized RPC, healthy mining services and an increasing hash counter
establish recovery. Each way this leg can fail keeps its own verdict:
missing hold or commit evidence blocks the remote reconfiguration outright; an
unreadable guest clock or a remote commit not confirmed applied is reported as
such and the mining wait is not attempted; and a mining wait that expires after an applied commit prints the
guest's mining service state, configured node modes and one fresh readiness
sample at the deadline. A sample that is not ready names the persisted release,
snapshot age, workers, hashes and node answer it read, so a transient control
failure or a reserved-node outage is distinguishable from a product defect in the
recovery path. The original local configuration is restored before the
same-version and floor-fallback legs. Before building a fault bundle, the battery
retains the good bundle in the run's scratch directory, which the battery's exit
cleanup removes with the floor-fallback bundle, so no saved bundle outlives the
run. The retained copy uses a `.saved` suffix so
the builder’s `*.raucb` discovery cannot select it instead of a later fault
bundle. An unset or empty `TMPDIR` does not prevent the fallback proof.

This seeded regression proves migration coordination and mining recovery through
reserved nodes. The owner's RC3 upgrade with real synced chains provides separate
real-chain acceptance; it does not gate this PR. The withdrawn disposable
snapshot fixture and exact-baseline selector are not required.
