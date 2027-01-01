# The rig-role manual battery (M11–M13)

This file lists the [rig](../README.md#glossary) checks that still need hands on real rig hardware: install and mine, setup from the [coordinator](../README.md#glossary)'s dashboard, and power loss and update.

## Before you start

- **When.** Required for any release that touches the rig role.
- **Machines.** A rig-class loaner (never a production-only rig), the image stick, and a real coordinator: the Pithead machine the rig mines to. See [What you need](../what-you-need.md).
- **Where the rows run.** The walkthrough carries them in [section 14](14-rigforge-rig.md): M11 in 14.1, M12 in 14.2 and M13 in 14.4.
- **Have ready.** The release bundle for M13, and the release issue for the results.
- **Time.** About 2 hours, the Rigs session of the [Run sheet](../README.md#run-sheet).

The battery is defined in [appliance-release.md](../../appliance-release.md). The `rig` KVM phase
proves the [wizard](../README.md#glossary)'s rig card, role select, a submit toward a faked pool listener, volatile
journald, a plain reboot, a power cut, and the A/B update leg; its share leg (#2063,
`tests/os/rig-share-leg.sh`) boots a second guest as a remote-node coordinator and proves an
accepted share on the appliance channel both ways, and since #3996 asserts a nonzero hashrate floor
on the rig's own feed and fails a release job whose promised input went missing
(`--require-complete`), while #3994 added the dashboard adoption and config push. Each row below
says what is automated and what a hand must still do. M14 (run-from-USB) no longer needs a hand-run: the
`rigmedia` KVM phase (`tests/os/phases/rigmedia.sh`, #2069) covers it — see its row below for what
it proves and what it still leaves out. M13's Keep-everything pass no longer needs a hand-run on a
disk-installed rig: the `rigkeep` KVM phase (`tests/os/phases/rigkeep.sh`, #3995) covers it — see
its row below for what it proves and what it still leaves to a hand.

## Steps

### M11 — rig install and mine

**What you do:**

1. Flash the same stick.
2. Boot a rig-class loaner from it (never a production-only rig).
3. Choose RigForge.
4. Point it at a real coordinator.

**What you should see:**

- The rig card shows worker + pool with no login.
- The coordinator's dashboard shows the worker with accepted shares within minutes.
- `doctor` on the rig reports MSR applied and hugepages reserved.
- Hashrate sits within the box's recorded baseline band.

*Automated (partially, #2063 + #3996): the `rig` phase's share leg (`tests/os/rig-share-leg.sh`)
re-points the already-proven rig guest at a coordinator guest the battery itself boots, asserts a
nonzero hashrate on the rig's own RigForge feed (the M11 floor), and fails unless the rig's worker
AND the coordinator's built-in miner both show an accepted share — the release rig/rigmedia/media
split is submitted with `--require-complete` (`docs/dev/releasing.md`), so that leg can no longer
pass as a skip there. Stays manual: the physical half (flash the
stick, firmware-boot the loaner and read its rig card, real `pithead.local` discovery), the
`doctor` MSR check — a KVM guest's `/dev/cpu/*/msr` is the guest's virtual MSRs, so a write there
proves the path works but moves nothing a virtual CPU can measure, and the RandomX MSR hashrate
effect is a physical-CPU fact — and the baseline-band reading itself. Hugepages: the boot sizer
(`os/overlay/pithead-hugepages`) sizes the reservation off the guest's RAM (full 3072 pages on the
16 GiB guest) and the xmrig unit is fenced from re-growing it
(`os/overlay/pithead-xmrig-hugepages.conf`), but a guest-side reservation cannot show the pool is
physically backed, so the `doctor` line here stays hardware-only too.*

**Record:** PASS, FAIL or N/A in the results sheet.

### M12 — rig from the coordinator's dashboard

**What you do:**

1. From the coordinator's Worker Inspect, adopt the rig.
2. Apply one writable change (for example the donation level).
3. Watch the change.

**What you should see:**

- The change reaches `applied`.
- No pool credential was touched.

*Automated by `rig_adopt_leg` in `tests/os/rig-adopt-leg.sh` — #3717's leg, merged only to
`develop-v2.1.0` and backported to this branch by #3994 — called at the end of `rig_share_leg`
after the accepted-share rows. It uses the existing two guests, enables the coordinator control
channel, previews and commits an adoption with typed `APPLY`, and polls for an adopted worker with
a reachable API. Worker descriptors reload on each poll; adoption does not require a separate
dashboard restart. The leg changes `watchdog_interval_min` (#4184; a `DONATION` probe from the
fleet-standard 0 would donate the mining rig's dev fee), waits for the matching `change_id` in worker history
to reach `applied`, checks the rig's own config and unchanged pools, restores the original effective
value (read from the rig's reported config when the raw key is absent), and checks that the unpinned
bench host still cannot reach the control port. It prints elapsed seconds without the card token.
The form and inspector clicks remain manual.*

**Record:** PASS, FAIL or N/A in the results sheet.

### M13 — rig power loss and rig update

**What you do:**

1. With the rig mining, cut power at the wall.
2. Leave the rig alone.
3. Install the release bundle on the rig.
4. Update the rig the way its owner does: boot it from a newer USB stick and choose
   **Keep everything**.

**What you should see:**

- After the power cut, the rig returns to mining unaided (Restore on AC power loss).
- After the update, the rig comes back mining on the new [slot](../README.md#glossary) and self-commits.
- The Keep-everything reinstall keeps the rig's data: same `machine-role`, same `rig.json`,
  same access token. The rig mines on the new image, and a coordinator that had adopted the
  rig reads it again with no adopting to redo.

*Covered by: the `rig` phase's power-cut leg (#2067, `tests/os/phases/rig.sh`) proves the
return-mining-unaided fact off a real `virsh destroy`, and the phase's existing update leg proves
the install/self-commit half. The Keep-everything pass is automated for **disk-installed rigs**
(the migration case) by the `rigkeep` KVM phase (`tests/os/phases/rigkeep.sh`, #3995): it installs
the rig to its internal disk, adopts it on a remote-node coordinator, boots a newer image as
removable USB beside that disk, chooses **Keep everything**, and asserts the role, `rig.json`,
worker, pool, miner rig id (kept when present, freshly minted when absent —
`.rig_id` of RigForge's rendered config (`/data/rigforge/config.json`)) and access token come back unchanged, the rig mines at a nonzero hashrate on the new image (XMRig's own summary; a coordinator is needed to hand it work, and without the reserved node these rows are `missing` skips), the new slot
self-commits (`A_OK=1 A_TRY=0`), and the coordinator still reads the same adopted worker with
nothing to redo. A rig that runs from its stick never takes this path — its run-from-USB row is
M14's `rigmedia` phase, and its stick update stays manual until that leg lands (#4018). What
stays manual here is Restore on AC Power Loss itself — a firmware setting a virtual disk cannot
show — and a real stick and wall switch.*

**Record:** PASS, FAIL or N/A in the results sheet.

### M14 — run-from-USB rig. AUTOMATED (#2069)

**What you do:** nothing by hand for this row. For reference, the check it automates:

1. Boot the stick.
2. Choose RigForge.
3. Do **not** install to disk.

**What you should see:**

- It mines from the stick.
- A reboot returns it to mining.
- `pithead rig-update` writes the stick's spare slot, the rig reboots into it and commits it, and the role, `rig.json`, the tokens and the miner rig-id are unchanged.
- Reaching the wizard again needs the bootloader path (#1318).

*Replaced by: the `rigmedia` KVM phase (`tests/os/phases/rigmedia.sh`), which boots the image as
removable media beside a blank internal disk, answers RigForge with no install offered, and
asserts the stick-run rig mines the baked binary with no containers, volatile journald, an unaided
reboot returns it mining, and the blank disk stays byte-for-byte untouched. Its update leg
(`tests/os/rigmedia-update-leg.sh`, #4543) then ages the running version, serves a v2 bundle
from the bench-local release seam, and runs `rig-update check` and `install`: the other slot
boots (`rauc.slot` flips), `rig-update.json` settles `updated`, the new slot self-commits, the rig
mines on it through a second boot, and an identity snapshot (role, `rig.json`, access token,
miner token as digests, and the minted `rig_id` in RigForge's config) is unchanged. No Tor runs before the check,
after the check or after the update, and a final check without the seam reads the real release
channel over Tor, with up to four attempts while the answer is HTTP 403 or 429, and finds Tor stopped
afterwards. The leg drives the verb, not the RigForge
token API (rigforge#684 is not landed). The two rig-id rows fail for an absent, replaced or
unreadable id.
Three legs follow it (#4544). The refusal leg
(`rigmedia-refusal-leg.sh`) ages the running version again and offers seven bad releases: a
corrupted signature, a foreign `compatible`, an older bundle, an older release, an equal bundle,
an equal release and a release above `--max-version`. Each must leave the same slot, boot and
marker, nothing staged, the rig mining, and `rig-update.json` at `refused` with the reason. The
fallback leg (`rigmedia-fallback-leg.sh`) installs a bundle stamped one patch newer whose
`xmrig.service` cannot start: the new slot boots without a miner, the bootloader returns to the
old slot by itself, `rig-update.json` settles `rolled_back` from the running to the stamped
version, the failed slot is marked bad, mining resumes and the next boot stays on the old slot.
The revoke leg (`rigmedia-revoke-leg.sh`) calls `POST /release` on the rig with its master token
and expects `401` for the old token on the read and control routes, the new token reading the
feed, and mining continuing; on an image whose baked RigForge lacks the call (rigforge#681) it is
a counted `missing` skip, and the old token is not durable across a stick reboot until
pithead#4854. The leg covers the rig-side call only; Remove rig on the coordinator does not make
it yet (pithead#4016). Still manual: reaching the wizard again via the bootloader path (#1318) on a stick-run rig, and stick wear, firmware and wall-clock on real
USB media.*

**Record:** N/A as a hand-run row: the `rigmedia` KVM phase covers it.
