# Appliance image harness

The `--help` usage text in `run.sh` declares the supported phases. Bench-ci reads its `--phase` list for phase discovery and remote-node admission. Keep that list when editing the harness.

Tier-4 tests for the `pithead-os` appliance image (#77 phase 2): the properties only real
firmware and a real A/B updater can prove. The compose/CLI stack is covered by the other
tiers ([`docs/dev/testing-strategy.md`](../../docs/dev/testing-strategy.md)); this harness
also runs a native Quadlet Monero RPC fixture during `provision`. The rendered unit uses the
guest’s current Monero image, with separate data, a separate container name and loopback host
ports on a private IPv4-only managed bridge without a default route or external DNS.
Routing and disabled IPv6 are verified before the daemon starts. Outgoing peers are disabled,
and the fixture advertises no existing onion identity; its real zero exercises cold-start
visibility, not synchronization. It checks authenticated local admin access, the restricted
network listener, restricted public-RPC selection, P2P advertisement, fresh and expired health
observations, and a fresh run after restart. A failed P2P probe reports a bounded stage and
error code, with numeric header metadata; it prints no address, credential or raw response.
An unavailable or malformed probe remains failed proof.
The bounded P2P decoder validates up to four txpool notifications that Monero can send
before the handshake response; none can substitute for that response. Required node identity
and core sync fields must decode before an omitted or zero RPC port can mean suppression.
The Compose leg accepts that suppression only with an active P2P proxy and separately proves
restricted public-RPC selection; this unproxied native fixture requires port 18081.
Cleanup removes only the fixture unit, container, its client container, private network and
scratch files. The healthy-baseline
fault and recovery proof remains the Compose
`monero-stranded` job. The appliance harness covers EFI boot, the first-boot wizard window,
install-to-disk, the rig role, and the update → commit → rollback cycle that is the phase-2
exit criterion.
The stable `run.sh` entry point loads shared helpers from `lib/` and phase implementations from
`phases/`; `selftest-run-modules.sh` checks the complete load order without starting a VM.
`kvm-preflight.sh` owns the libvirt lifecycle helpers: `vm_state`, `vm_start`,
`vm_stop_abrupt`, `vm_lease_ip`, `vm_list_running`, `vm_destroy` and `vm_create`.
The start and abrupt-stop helpers operate on the current test VM and preserve
the backend's output and exit status; `vm_state --reason` adds diagnostic detail.
The fault phase uses these helpers for power cuts, restarts and state diagnostics.
It retries an abrupt stop up to six times, ten seconds apart, and requires a
successful state read of `shut off` before resetting the console or restarting.
A failed or empty state read stops the leg without judging another boot.
`selftest-fault-power-cut.sh` checks these contracts and the retry order;
`selftest-fault-lifecycle.sh` checks the fault sequence and its refusal paths
without a guest. Acceptance still requires a successful current-head `tier4-kvm`
`fault` job covering A1/A2/A3, C, B, rollback, the subsequent update and D.
Shared SSH diagnostics, DHCP polling and the
stray-guest guard use those helpers. `selftest-provision-power-cut.sh` checks that the provision M10 leg cuts and restores power only through `vm_stop_abrupt` and `vm_start`: argument and error propagation, the three cycles, recovery ordering and immediate failure on a failed cut, start or new boot. `selftest-vm-lifecycle.sh` checks their outputs,
failure handling, teardown order and caller routing using a temporary `virsh` executable
without a guest; the tier-1
`make test-integration-selftest` target discovers it. The ordinary boot, Secure Boot and
shared disk-boot paths call `vm_create DISK SERIAL SECURE_BOOT`, where `SECURE_BOOT`
is `no` or `yes`. Callers retain disk preparation and the host memory preflight;
the helper preserves the libvirt firmware, CPU, disk, network and serial settings.
`selftest-boot-lifecycle.sh` checks those settings, caller routing, ordering and failure
handling without a guest. Changes to these creation paths require a successful
current-head `tier4-kvm` boot job before merging. Libvirt remains the only backend;
the authoritative battery requires the Linux bench and does not run on macOS.
No software-emulation smoke mode is supported by this harness.
`selftest-eventual-core.sh` drives the real control-drain, SSH, new-boot, reboot,
dashboard-marker, DHCP, setup-page and serial waits with delayed, never-ready and
flapping responses. `selftest-eventual-approval.sh` exercises password commit
polling through `pending`, `accepted`, `running` and `previewed`, including the
140-poll timeout and its final-status diagnostic. Both use the integration
harness's file-backed `fake_eventual` and run through the same selftest glob.
`selftest-eventual-guest-waits.sh` extracts the XVB proxy, Tor and gate-release waits, the
p2pool sync-gate hold, the wizard-state poll, the migration mining wait, the reset-slot wait,
the unit-condition wait, the rig-adopt state wait and the rig-share window, and checks each passes on a late response and fails at its bound
on a response that never arrives.

The `provision` battery also proves the appliance control proxy's allow set (#4770): `POST
/containers/create` through the live `127.0.0.1:12376` proxy is refused with 403 while the
dashboard's own stop and start of `p2pool` and `xmrig-proxy` still succeed through it. A second
half renders the Quadlet unit with `render-quadlet`, installs it as a disposable fixture on a
private loopback port, and replays the create denial — first on the fixed `Environment` line,
then with the pre-fix `CONTAINERS=1` line planted back, which must answer a non-403. Cleanup
removes only the fixture unit, container, private network and scratch files.
`selftest-control-proxy-proof.sh` exercises the wrapper tally, the fixture rewrite and the
surgery without a guest; the live result requires a tier-4 KVM job on the PR head.

In `phases/provision-initial.sh`, the egress backstop, Monero RPC, Tari mode switch, Tari wallet
and LAN guard legs run after the provision body on every path, so an early abort there cannot
skip them; the body's return code is kept. The Tari wallet leg follows the mode switch, which
restores `tari.mode`, and precedes the LAN guard, which recreates the node containers. Inside the
body, the remote-node round trip runs after the fresh-chain sync-gate checks, because its minutes
of waiting can let the local chain catch up and end the hold those checks look for.

After initial provisioning has settled, `provision` runs `tor-recover check` in the guest
with a verified unsaturated Tor state. It requires exit 1, the guard warning on stderr and
no unexpected-abort message or debug advice. Exit 75 means another operation, such as the dashboard's first-sync
P2Pool stop, holds the host lock: the script retries only that exit, for up to 25 seconds, and a lock held longer
still fails the row. A failed row reports the guest script's exit status (124 for a timeout) and a redacted
five-line stderr tail. `selftest-tor-recovery-refusal.sh` exercises
this guest script against the generated CLI and a pre-fix dispatch negative control,
without a container or guest. The live result requires a KVM job on the PR head.

The opt-in `power` phase (#4084) provisions a guest, then sends the host `power-reboot` and `power-shutdown` verbs
through the control spool: a wrong word is rejected, the reboot gives a new boot id, the shutdown leaves the domain
shut off until the harness starts it, and each leaves its audit line and a stack-stop line in the control journal.
A second `power-shutdown`, written inside the guest as soon as the first is accepted, must be rejected before the power-off
and must not be left queued for the next boot.

The opt-in `p2pool-heal` phase (#4077) provisions a guest. When the guest P2Pool reports readable peerless stats, it
observes the dashboard restart it (within 50 minutes), keep at least 20 minutes between restarts, stay within three
and leave P2Pool running. A stock guest P2Pool reports no stats, so the phase instead runs the dashboard's healer
inside the dashboard container against zero-peer stats and the real container control path, and requires the
P2Pool container to restart and be running. Peer-loss detection itself is proved by the `fault-injection` e2e leg.
`selftest-pool-heal.sh` exercises the phase wrapper without a guest.

The opt-in `api-poll` phase (#4887) provisions a guest and counts the Podman API service's journal
lines for two separate hours: container inspect requests, `_ping` requests and service starts, with
a table of requests by path and client. The two hours run the same image and differ only in
`HEALTH_CACHE_TTL_SEC`: 0 for the first, which gives the mining guard and the alert sweep a read
each, and the shipped value for the second. The second hour must have at least a fifth fewer
dashboard sweeps.

A scratch guest never syncs, so the guard would not run and alerts are off. For both hours the phase
therefore recreates the dashboard with a Compose override that sets `DASHBOARD_FAIL_CLOSED=true`,
which turns on the alert sweep's container read, and mounts a copy of `data_service.py` that runs
the mining guard without waiting for sync and leaves out worker rejection. The counts show the data
loop's reads as on a synced box with alerts; they are not a recording of a mining appliance.

The phase then stops the dashboard for three minutes and requires the inspect requests to stop, and
stops both socket proxies for two more and requires the `_ping` requests to stop too. A container
that comes back during its stopped window fails the row. With the shipped dashboard restored,
`podman inspect` and the dashboard collector must both report a health status for the monitored
containers. The phase takes about two and a half hours after provisioning starts: submit it with
`--timeout-minutes 240`. `selftest-api-poll.sh` runs the guest script against fake `docker`,
`journalctl` and clock commands.

The opt-in `monerod-redial` phase (#4157) provisions a local-node guest and strands only that guest's monerod. It runs the
dashboard's `MonerodRedial` restart in the dashboard container against the real container control path, strands monerod and restarts the Tor
container outside the healer (the re-dial must record the `tor-start` reason within 15 minutes of Tor being healthy), then repeats a peerless strand until the three-restart daily budget is spent. A strand
rejects monerod's SOCKS connections to Tor from inside monerod's own network namespace, so Tor stays healthy and the block
disappears with the restarted container. It requires: a re-dial (log line, `monerod-redial` audit row, outgoing peers
back) after the Tor restart; one restart per strand, audited and recovered; no restart inside the 30-minute cooldown
while the verdict is peerless; a held fourth restart announced once; and an unchanged P2Pool start, `data.mdb` inode and
payout address. A scratch guest cannot hold a synced chain, so recovery is judged on outgoing peers, not `synchronized`.
Exit 77 (monerod never has peers) is a counted `missing` skip. The phase takes about two and a half hours, capped at 208 minutes after provisioning: submit it with `--timeout-minutes 240`.
`selftest-monerod-redial.sh` exercises the wrapper and the guest's peer parsing without a guest.

The opt-in `monerod-powercut` phase (#4765, for #2773) provisions a local-node guest and cuts its power with `virsh destroy`
while the stack is live and nothing has been flushed: it never runs `sync` first, unlike the M10 leg. Scenario 1 makes 12
cuts at offsets of 0, 1, 3, 8, 15 and 30 s, then 0, 1, 3, 8, 15 and 60 s, counted from monerod's container `StartedAt`
in the boot being cut. Before each timed cut the phase runs `podman restart -t 0 monerod`, so every offset is
measured from a fresh container start, including the first cut and the cuts after a recovery (the 30 and 60 s cuts land while it syncs). Each cut logs the observed offset. After each cut every
container that ran before the first cut must return within 420 s, monerod must answer `get_info` within a further 180 s
and must have at most three container `died` events in that boot. The dashboard's sync gate (#35) holds p2pool and
xmrig-proxy stopped while monerod syncs, so either one also counts as returned when it started in that boot and then
stopped with exit 0, 137 or 143. Scenario 2 cuts again 5, 20 and 60 s into each of the next three boots and then
holds the last boot to the same bounds. Scenario 3 repeats the first six cuts with `db-sync-mode=fast` for this guest only.
The appliance runs monerod under compose, so each boot it bind-mounts a fast-mode copy of the config template over the
template file the container mounts and restarts monerod; the mount lives in `/run`, so it vanishes with each cut and is
re-applied, and the last step unmounts it. If the guest does not render `db-sync-mode=fast`, the log says why and a counted
`missing` skip records it. Scenario 3 prints one informational line and never fails the phase: not reproduced (every cut recovered, or monerod
answered `get_info` but died too often, which the line then says), reproduced (monerod did not return or did not answer
`get_info`, and it has a readable exit code other than 78 from that boot) or not determined (another check failed,
monerod has no such exit code, as when it hangs or never started, or the exit is the LAN-only guard's 78), with the
failed check, that exit code and monerod's error line. The exit code is the one of the newest `died` event in that boot.
Without such an event it comes from one `podman inspect` of a stopped container that started in that boot. The error
line is monerod's last error-level line or a later entrypoint message, and a warning only when there is neither. Scenario 4 fills the data volume to a 64 MiB margin, cuts once and prints the
monerod evidence block; it is informational too, removes its fill file afterwards and is skipped with a logged reason
when monerod does not answer `get_info` before the fill. Scenarios 3 and 4 start only within
90 and 120 minutes of the phase start and scenario 3 makes no new cut after 140 minutes; scenarios 1 and 2 have no budget
check, so submit the phase with `--timeout-minutes 240`. A failure prints the `--- monerod evidence (#2471) ---` block
plus monerod's error from `podman inspect`, the first `died` event of the boot, the `findmnt` options of the data mount
and the exit code found as in scenario 3; exit 78 is reported as the LAN-only guard (#2749), not as this bug. `monerod-powercut-verdict.sh` holds
the offsets, bounds and verdicts, and `selftest-monerod-powercut.sh` covers them and the phase wrapper without a guest.
A `virsh destroy` loses only the guest's page cache: writes the guest already sent to its virtual disk survive on the
host. A KVM cut is therefore gentler than a real power loss, which can also drop the drive's write cache, so a clean
result does not cover that case. The phase changes no product code or configuration.

The opt-in `tor-heal` phase provisions a local-node guest and disables Tor networking
through an unsaved control setting. It retains the production timers: 90 minutes with
auto-heal disabled, then up to 110 minutes with it enabled. Submit this phase with the supported bench-ci
`--timeout-minutes 240` budget so provisioning and both observation windows fit. The enabled
window includes the two five-minute recovery-confirmation probes after the reset;
the production cadence and cooldown remain unchanged.
Both legs use **No login**,
with general dashboard control disabled. The disabled leg requires broken real egress,
unchanged Tor and Monero start times read directly as Podman epoch seconds, and no
applied healing actions. The enabled leg
requires rejection of unrelated requests, two audited host-runner NEWNYM results, and
one audited host state reset, which restarts Tor and Monero. Only that restart lifts the enabled fault;
the test requires restored SOCKS egress, healthy Monero with outgoing peers, a circuit-state backup,
one reset and one recovery notification, and unchanged onion keys. The loopback alert sink stays reachable
from the host-network dashboard throughout the outage.

This case proves ordinary egress recovery, not saturated-history recovery; the
`tor-heal-saturated` phase below proves that. The guest restores its original config and restarts Tor on exit without rewriting its
history. A recovery failure captures individual predicate readings, the host Tor-action
audit and filtered healer logs before cleanup. Failures report the current stage,
bounded command logs and the restoration result separately from the test result. No shared Tor is faulted.

The opt-in `tor-heal-saturated` phase provisions its own local-node guest and poisons Tor's state
file with a saturated circuit-build history (every build abandoned, no completed observation). Tor
0.4.9 repairs such a history when it loads it and rewrites the file on every clean exit (#4122), so
the guest disables Tor's network and re-writes the history until it survives three checks. With
auto-heal off, 90 minutes must pass with no state backup and no applied NEWNYM, guard rotation or
state reset; the guest writes the history again whenever Tor rewrites it, so this leg does not show
that the history survives on its own. With auto-heal on, the
saturation alert must arrive within 25 minutes; after two applied NEWNYM or guard-rotation results
the guest stops Tor, writes the history again and requires the host state reset, a backup holding
the saturated history, a new state that is not saturated, unchanged onion keys, a healthy Tor and
one saturation alert and one reset notice. It takes about three and a half hours: submit it with
`--timeout-minutes 240`. `selftest-tor-heal-saturated.sh` exercises its wrapper, verdicts, poison
loop and restore without a guest.

The opt-in `tor-heal-exhausted` phase provisions its own local-node guest and proves the
ladder's rejected-NEWNYM rung: with no saturated history, a host-rejected NEWNYM must advance
to the host state reset and Tor must recover unattended (#4075). It is a separate phase because
the `tor-heal` ladder alone consumes about three and a half hours of the 240-minute bench
window, and both legs must run to their own bounded end. `selftest-tor-heal-exhausted.sh`
exercises its wrapper without a guest.

The opt-in `tor-heal-dropcells` phase provisions its own local-node guest and drops the Tor
container's established-connection data packets with an `nft` forward rule (packets longer than
400 bytes, so relay cells, circuit-create cells included, are lost while keep-alive acknowledgements
still pass and the guard channel stays open) for 155 minutes (#4280). Every 20-second sample records
Tor's own established outbound connections — sockets whose peer is not the stack bridge and whose
local port is neither SOCKS nor the control port — and requires at least three consecutive sample
pairs that hold a connection while the rule's drop counter climbs, so the channel is shown open
while circuit-create cells are lost, not just once. It requires a NEWNYM round, and it counts every
attempted disruptive rung — each observed Tor restart, plus each state-reset request row not
explained by a nearby restart regardless of the host's verdict — requiring at least two of them with
every pair 60 minutes or more apart, within five minutes, then Tor healthy within 30 minutes of
lifting the rule. The rule and Tor state are
restored on exit. Submit it with `--timeout-minutes 240`. `selftest-tor-heal-dropcells.sh`
exercises its wrapper without a guest.

The provision LAN-guard leg writes the three-switch `./pithead apply -y` output to `lan-guard-apply.log` in the guest's `/data/pithead` and, when the apply fails, prints its last 60 lines (redacted) with the exit code (#4281). `selftest-lan-guard-apply-output.sh` covers that branch without a guest.

Submitting `tor-heal` to bench-ci needs `--timeout-minutes 240`: the ladder runs about three
and a half hours after provisioning, and the tier's default run window ends the job after the
second gate has passed but before the host recovery applies. The phase vocabulary of this
harness is machine-read in two places: `run.sh` prints its `--phase` usage line for `--help`,
and the bench-ci client derives the phases a tier4-kvm submission may name from that same line
(`bench_ci/catalogue.py`, `_KVM_PHASE_RE`); a new phase must be added to both that line and
the argument case or bench-ci rejects it as `not available at this commit`.

The heal phases and the `power` phase reuse the initial-provision prelude but consume no reserved-node proof, so they
declare themselves non-consumers and the prelude selects neither the reserved-node consumer legs
nor the XvB routing leg (#4123); `selftest-provision-legs.sh` pins that selection. The full
`provision` phase keeps running both legs and still fails them when the bench provides no
reserved-node inputs.

It needs a Linux host with KVM, libvirt and qemu, and root (the bench, not CI):

```bash
sudo cp /root/.ssh/pithead-os-test.pub /tmp/pithead-os-test.pub
# Publish the five first-party images under the tag the appliance will ask for, then point the
# build at that registry. PITHEAD_REGISTRY_CA is needed only when the registry is TLS; it is baked
# for both Podman pulls and the containerized Cosign verification.
PITHEAD_REGISTRY=<host:port> PITHEAD_REGISTRY_CA=<ca.crt> PITHEAD_REGISTRY_COSIGN_PUB=<cosign.pub> \
    os/build-image.sh --ssh /tmp/pithead-os-test.pub # battery runs as root and uses root's key
os/rauc/mkimage.sh --dev                      # bootable image -> os/rauc/build/system.img
sudo env PITHEAD_REGISTRY=<host:port> PITHEAD_REGISTRY_CA=<ca.crt> PITHEAD_REGISTRY_COSIGN_PUB=<cosign.pub> \
    PITHEAD_OS_PAYOUT_MONERO=<monero-address> PITHEAD_OS_PAYOUT_TARI=<tari-address> \
    tests/os/run.sh --image os/rauc/build/system.img
```

`sudo` resets the environment (`env_reset`), so the override, and both payout variables, have to be passed THROUGH it — the phases carry those inputs through both `_build_image` and its static image verification, so an exported variable that sudo drops produces exactly the zero-container appliance this avoids.

`PITHEAD_REGISTRY` is not optional on a tree whose `VERSION` is unreleased, and that is the usual
case here. `build-image.sh` bakes the always-on services (tor, monero, p2pool, xmrig-proxy,
dashboard, caddy and the docker-socket-proxy) into the image from the registry at build time, and
tags that exist nowhere public until that version ships cannot be baked (#2043, #978). The guest
then loads the archives and never contacts the registry, which the provision leg proves by
cutting the guest off from the test registry before the wizard submit and asserting that no packet
reached it (`registry-cut-leg.sh`). `build-image.sh` now resolves those five refs up front and refuses a bench build that
cannot pull them, so this is a fast error rather than a slow mystery — and
`tests/os/zero-container-evidence.sh` dumps the guest's image lists at every such leg, where
`comm -23 want have` separates a missing ref from a refusal with every ref present.

`tests/os/bundle-build-evidence.sh` is the same idea for the other row five legs report and none of
them read: a bundle build failed, and the assertion names `/tmp/os-fault-bundle.log` instead of
printing it. The build runs on the host, so the evidence outlives the guest — which is exactly why
the omission was expensive (#2060). A missing log, an empty one and a failing build each get their
own sentence, because "nothing to show" and "nothing went wrong" are different facts. It is also the
first thing to put build-log lines on the battery's stdout, so `PITHEAD_REGISTRY` and
`PITHEAD_REGISTRY_CA` and `PITHEAD_REGISTRY_COSIGN_PUB` are masked out of the tail from the environment, literally and without a
regex — the failing image ref survives, because which ref failed is the diagnostic and the bench
host is not. Under `sed` the value's own characters were part of the program: a `|` dropped the
whole tail, and a `\` or `[` leaked the raw host while still looking masked.
A pull error also names the registry host without its port and resolved addresses, so the host alone
is masked too, and every address after `dial`/`read`/`write` `tcp`/`udp` or `lookup ... on` becomes `<address>`.

`tests/os/tor-health-evidence.sh` covers a third row the same way (#2359, a recurrence of #1945's
unresolved half): the restore leg's source-provisioning machine can fail with tor never becoming
healthy, and the only evidence any battery captured for it was the compose orchestration's own
verdict ("dependency tor failed to start") — never tor's own log, so nobody could tell why the
healthcheck itself failed. `backup_failure_evidence` now also dumps tor's container status, its
own healthcheck verdict, tor's bootstrap and warning lines from its whole log, and the log's tail.
A dump whose `ssh` fails says so, with the ssh error, instead of printing an empty section. The
restore leg reds its row and dumps as soon as a provisioning unit ends `failed`, before it takes the
backup (#2725). The backup restarts the stack through `pithead-boot`, and on an unhealthy tor
`pithead-boot` reboots the guest, which erased job 1194's evidence. The provision phase's onion-exposure leg calls the same dump,
after the tail of the refused `./pithead apply -y` output, when that apply fails (#2680).

Keep the registry host, port and CA path out of this repo: they are bench topology. The working
values live in the private bench notes.

Do not override `HOME` under `sudo`: the runner intentionally reads
`/root/.ssh/pithead-os-test`. An image built with the invoking user's key looks like an SSH
timeout to the root-run battery even when the guest is healthy.

Every guest boot is preceded by a host pre-flight (`tests/os/kvm-preflight.sh`): under 20 GiB of
`MemAvailable` the battery refuses to boot the 16 GiB guest rather than risk hanging the host that
runs it (`PITHEAD_KVM_MIN_AVAIL_MB` sets the bar; the reading is printed at every boot either way).
Guest teardown runs `virsh destroy`, `virsh undefine` and `virsh list` through the same timed
wrapper: `timeout -k 10` with `PITHEAD_VM_TEARDOWN_TIMEOUT` seconds per call (default 60).
All three hung calls take at most 3 × (bound + 10) seconds of timeout allowance: 210 seconds
with the default settings, within the 300-second teardown ceiling. Each call logs its duration
and return code to stderr, leaving list output available for the surviving-domain check.
Both timeout exits, 124 (terminated) and 137 (killed after ignoring TERM), print the guest's qemu
processes and the runner's remaining children. A surviving domain or failed list fails the run.

The harness builds its own update bundles from the same tarball (`os/rauc/mkbundle.sh --dev`),
signed with a throwaway development key. A release build names its key instead — see the custody
runbook in [`docs/dev/release-server.md`](../../docs/dev/release-server.md).

Harness builds declare dashboard markers as a JSON array in `tests/os/dashboard-markers.json`. The runner publishes
and signs each final marker image before invoking the appliance builder, then forwards
`PITHEAD_TEST_MARKER_IMAGES` as version-1 JSON text bound to the candidate commit, never a file path.
`PITHEAD_TEST_IMAGE_COMMIT` carries that source identity into exported fixture trees without Git metadata.
The builder uses the selected immutable reference for both Compose pinning and the baked archive;
it adds no image layer after signing. Missing markers, another commit or a reference outside
the configured test registry fail before the image build. Release builds do not use this mapping.
`selftest-marker-images.sh` checks selection, rejection and the pinned/archive source contract.

NOTE: the OS-update test seam is gated on that marker. A root-owned `os-update-test-base` file
beside the checkout redirects the release lookup and the bundle download to a bench-local URL and
drops the Tor SOCKS, which cannot reach the bench; it is honoured only while `/etc/pithead-test-marker`
exists. The file ships solely in harness-built images and `pithead-install` deletes it, so a release
image — and any installed disk — ignores a planted seam file and keeps fetching over Tor. Bundle
verification runs for real either way, so the seam can redirect where the bytes come from, never
what installs. Tier-1 sandboxes pin the gate through `PITHEAD_TEST_MARKER_FILE`; they never read
the host's `/etc`.

## Phases

- **boot** — flash the image to a scratch disk, boot it under OVMF, assert the kernel/systemd
  banner reaches the serial console, the first-boot wizard announces its URL + one-time token,
  the console SHA-256 fingerprint matches the certificate served over TLS, and five wrong tokens
  hold the correct console token at HTTP 429 for the 60-second cooldown, after which the same
  token opens authenticated wizard state. These checks run before the boot phase reboots the guest.
  Assert serial getty is active on the guest's UART; give its installed
  condition a type-0 port for five minutes and require an inactive unit with no restarts or terminal
  errors, then restore the UART, require the unit active again and check a clean hangup respawns
  the login prompt. Also assert
  machine-id is stable across a plain reboot (#895) —
  the empty-baked image with no restore mechanism would regenerate a new one every boot — and,
  across that same reboot, that journald follows the restored id (#1659) and writes the one
  persistent journal home, the `/data/pithead/journal` bind, with the boot list intact (#1791:
  the `/var` overlay used to race the bind for `/var/log/journal`, and a boot that lost was
  missing from `journalctl --list-boots`).
- **update** — build a v2 bundle, `rauc install` it, boot the spare slot, and assert the whole
  A/B contract: an uncommitted slot auto-rolls-back, `rauc status mark-good` makes the update
  stick across a reboot, and `rauc status mark-bad booted` still rolls off a committed version.
  Also asserts `/data` grew to fill the disk, and that host identity (SSH host-key fingerprint,
  machine-id) survives the A/B swap (#894/#895) — both live on `/data`, untouched by the slot
  swap. Leg F (#4352, `tests/os/fresh-slot-reset-leg.sh`) runs after leg 5 on leg 4's
  provisioned guest: it installs the v2 bundle into the spare slot, from a copy kept before leg 5
  rebuilds `update.raucb` as its fault bundle, boots it, requires the `v2` marker and a complete
  `rauc status --output-format=json` read naming the booted fresh slot `bad`, then `virsh reset`s
  the guest (bounded to 60 seconds) inside that uncommitted window, the hardware run's
  fresh-slot-bad window (#2352). It records the committed slot before the install; the fresh boot must
  be the other slot and the recovery must land on the recorded one. The harness never commits: within
  30 minutes of the reset, reconnect included, `pithead-boot` must leave that slot `good` and
  `boot_primary`, and the dashboard must serve its marker.
  Before installing, the leg requires the slot leg 5 left to read `good` and `boot_primary`, so a
  red leg 5 cannot have the install overwrite the only good slot. The GRUB try-counter makes a
  fallback to the previous slot the only route from a reset inside the window, so the leg requires it
  in the first complete status read after the reset: a guest that answers from the fresh slot again
  fails, even if it falls back later. Each probe reads the boot id, the marker and the status in one
  SSH session, and the first new boot id is kept: a guest that reboots again before the commit fails.
  A boot that dies before SSH answers is not seen. Failure rows print validated slot names and fixed
  words; raw command output stays on the bench in `/tmp/pithead-os-serial.log.legF-private`, mode 0600.
  Leg 5's console check reads only the fault boot, from its `Welcome to Debian GNU/Linux` line to the
  fallback boot's (GRUB draws its banner twice per boot). `rollback_evidence` collects for at most
  three minutes, so a stalled guest leaves time for the later legs. It redacts wallets, hosts,
  addresses and URL logins, and prints journal times as Unix seconds. On an
  unprovisioned guest nothing commits a slot, so a reset there leaves both slots `bad` with no
  primary; that is why the leg needs leg 4's guest and is skipped, missing, without it.
  The served marker is read with the dashboard login, because a provisioned dashboard answers 401
  without it. `selftest-fresh-slot-reset.sh` covers the verdicts, a truncated read, a stalled
  reset, a late fallback, the wrong slot, a second reboot, a late commit, the wrong bundle, an
  unreadable marker, a silent or late dashboard and the text of failure rows.
  `selftest-update-healthgate-leg.sh` feeds hostile guest text to leg 5's install reply and
  slot marker failure rows.
  `selftest-guest-read-bounds.sh` runs the shared boot id, lease and domain state reads against a
  `virsh` that never returns and answers that are not a boot id. Without leg F the phase ran
  about 143 minutes on the bench, so with it the phase passes the 150-minute default: submit `update` to bench-ci with `--timeout-minutes 240`.
- **install** — first submit RigForge with a blank internal disk, acknowledge its card and boot
  from that disk alone. Poll for the same token in the installed rig and miner configurations,
  an active XMRig process, no coordinator configuration or containers, and a scrubbed seed on the target’s mounted FAT ESP.
  The host must consume a pending rig submission before considering a bare keep reinstall;
  `selftest-install-rig-dispatch.sh` checks card-before-erase, acknowledgement and bare-keep controls.
  Keep the console capture mode 0600 and send the setup token to authentication through stdin.
  This checks miner startup against the guest’s SSH listener, not an accepted share. Then
  stage a chosen token and valid config on the ESP before the first removable-media
  boot, authenticate case and prefix variants, and check prefilled answers with no disk selected.
  Reboot with malformed JSON and require serial rejection with a blank form carrying the reference
  wallet placeholders. A rejected operator file skips previous-install prefilling; an absent file
  still permits it. Then install and require the target ESP to consume the staged config.
  ESP staging stops before mounting or writing if the partition is absent after 50 polls.
  Boot the image as removable media beside a
  blank disk, run the disk installer, then boot the target and prove the copied system is COMPLETE —
  the `/var` overlay made an incomplete copy easy to produce and invisible to every other phase. Then the reinstall leg:
  `/data` must survive a second install over the same disk, and the three-way wipe choice
  (`keep`/`data`/`all`) is asserted on the raw partition.
  `phases/install-commit.sh` proves the commit after a USB install (#2352): the first installed boot
  runs firstboot, which writes `config.json`, so `pithead-boot` can commit only on the next boot. It
  reads the primary slot from `rauc status`, because GRUB resets `A_TRY` to 0 on any boot with no
  selectable slot, committed or not. After Fresh Start returns to the
  installer, wait up to 180 seconds for the setup page before the remaining wipe and plant
  writes; SSH readiness alone precedes firstboot's read-only target probes. A previous 1.x `xmrig_proxy` setting
  must appear under `xvb` in the reinstall pre-fill, never survive under its removed name. The
  restore leg uploads the checked-in encrypted v1.20.0 fixture to an existing appliance disk and
  requires its running stack to carry the prior-release wallet, Tor identity and secrets while
  both the fixture's and the target's chain-data sentinels survive. The fixture's removed 1.x
  `xmrig_proxy` settings must move to `xvb` unchanged without leaving a `config.json.bak-1x`,
  and `telegram.control` must be dropped. The `N-1 backup fixture` workflow runs
  `fixtures/v1.20.0/selftest-wallets.py` before generating the encrypted backup, including
  on changes to `lib/pithead/25-address-types.sh`. The
  generator extracts checksum helpers from each named CLI validator, then derives
  deterministic public keys from a public throwaway seed. The Docker-free selftest
  requires Python 3 and libsodium; it checks repeated output, both checksums, all four
  curve points and the complete CLI address verdicts. Never fund these addresses.
- **setup-defaults** — a fresh 40 GiB guest accepts the wizard defaults without a Tari override; waits up to 900 seconds for provisioning to settle without failed setup before checking persisted choices and login; proves Tor sync, XvB off, persisted choices, a generated working dashboard login, and firstboot/system journals free of bcrypt credentials.
- **provision** — submit a config through the wizard's real HTTP flow and require the STACK to
  come up: wizard accepted, setup ran, images pulled and verified, containers running, dashboard
  served, generated login authenticating, the onion header state matching Tor and the rendered
  environment, both client-key forms returned through control with an applied audit row and timed
  host-result redaction, firstboot and system journals free of bcrypt credentials,
  state-failure diagnostics limited to HTTP/curl status and agreement booleans,
  built-in miner up. Journal reads must succeed and contain entries; the check never prints matched hashes. The Tor-only egress enforcement backstop — a real clearnet dial from a
  mining container, which must be DROPPED while the same container still reaches clearnet through
  Tor's SOCKS (up to three attempts, with retries isolated by SOCKS username, [#2619](https://github.com/p2pool-starter-stack/pithead/issues/2619)) — runs on EVERY path through this phase, including the aborting ones, and reports RED
  when it could not be exercised on an otherwise-green phase. It used to sit at the tail of the
  successful path, so every battery to date skipped the product's stated security property silently
  ([#2059](https://github.com/p2pool-starter-stack/pithead/issues/2059)).
  The nightly KVM battery also makes a wallet-bearing XvB stats request through that Tor SOCKS
  path, up to three attempts 15 seconds apart because one Tor circuit can read-time-out against the
  remote host; every attempt refuses any socket but the Tor SOCKS. The leg runs inside the
  reserved-node leg, after the approval whose synced nodes release the sync gate and before the
  restore that re-holds it: on the guest's own unsynced chains the gate re-stops the proxy every
  30 to 45 seconds, and a leg that restarted it lost the P2Pool restore to that cycle
  ([#2733](https://github.com/p2pool-starter-stack/pithead/issues/2733)). Before the actuation and
  again before either normal or fallback P2Pool restore confirmation, it waits up to 300 seconds
  for the gate to read released with the proxy running in two consecutive samples. Each guest read
  is capped by the remaining deadline, and a late result cannot confirm readiness. It then invokes the controller's
  existing route actuator from P2Pool to XvB and back, reading the persisted dashboard state in
  the same process. This bounded injection
  proves appliance wiring and the dashboard state, not a share or hashrate transition: fresh guests cannot mine
  until their chains sync. Each of its verdicts is a counted row in the phase's own summary and none of
  them aborts it: a controller that cannot move the live route is one RED row, and the rows after it still
  run ([#2321](https://github.com/p2pool-starter-stack/pithead/issues/2321)). A failed transition
  attempts a fallback P2Pool restore only after the gate prerequisite passes; a held gate or an
  unconfirmed route is a counted failure. The leg never starts or stops the proxy: the gate owns it.
  The state, TCP and log diagnostics are read-only too. Without an applied reserved-node approval
  the leg does not run, and says so in one red row.
  Before the successful attempt, an
  unreachable remote node must be refused by preflight with its safe form values retained, and
  a name resolving only to the bench's reserved node's private address must be accepted and
  pinned to that resolved address, not the name (#2351; skipped, missing, without a reserved
  node configured). A pasted subaddress, a primary address with a trailing space and one
  with a trailing newline are each accepted by the wizard's `/submit` and refused by the host with its
  explanation, the pasted answer kept on the form, no `config.json` installed, and the
  authenticated handoff read answering 404 `not ready` (`tests/os/paste-address-refusal-leg.sh`, #4352; the page itself does not block the
  submit, #4735; `selftest-paste-address-refusal.sh`). Because a configuration preview lists only changed values, the later
  reserved-node preview checks (`endpoint_shown` in `tests/os/preview-endpoint.sh`) count an
  endpoint as shown when the preview lists it, or when the live config already uses that host and
  the chain is or becomes remote; this covers the host the by-name leg leaves in place. A separate injected post-validation setup fault must open a recoverable
  failed page and retry with those values. The successful wizard submission names the appliance
  `fixture-box`; the
  running kernel, rendered dashboard address, served certificate and active mDNS service must all
  agree on that identity. The guest carries an unrouted documentation-range global IPv6 address
  and a ULA before submit; after provisioning, the pinned site, LAN v4 and ULA binds/listeners,
  refused global curl and dashboard-listener doctor verdict must agree that no global address is
  served. Doctor's separate stratum public-IP row remains a WARN. The dashboard then
  drives a benign apply, a typed confirmation and its missing-confirmation refusal, structured
  doctor output, a capped/redacted p2pool log tail and the wallet-log refusal, then an encrypted
  backup; the stack and dashboard must answer again after the backup. Doctor must still return
  every structured row as an applied diagnostic when its own exit is nonzero with monerod
  deliberately stopped. After the first live config read, the authenticated dashboard must
  serve a non-empty `/static/config/configversion.mjs` containing the newer-config warning
  and its flag, without the removed config-version label (#3239). An unreadable asset fails
  as unexercised; old and new module fixtures cover the verdict in the config-approval
  leg’s self-test. A day-two `fixture-next` hostname preview must require typed `APPLY` and
  leave the kernel name, mDNS activation, certificate and live config byte-for-byte unchanged
  when it is omitted. A confirmed change must apply and audit without a second approver; the
  changed kernel, dashboard, certificate and mDNS identity must survive both the unaided reboot
  and closing A/B migration update. A dashboard-password edit commits through the panel behind
  typed `APPLY` and the approval envelope, after its preview names the lockout and console-login
  costs; the new login must read the dashboard, and the fixture password is restored the same way.
  After the commit POST, the host polls the result spool up to 140 times at three-second intervals,
  treating `previewed`, `pending`, `accepted` and `running` as in flight. A commit that stays
  `previewed` fails at the bound and reports that status; only `applied` passes.
  The same password change checks root-password status and, through a guest-only probe, that its
  hash equals the dashboard password; `/etc`'s upperdir must be under `/run` on tmpfs. It repeats
  those checks after the password change, an unaided reboot while changed, and restoration.
  The console-login selftest also runs the real `setup` orchestration and setter with host I/O
  stubbed: fresh appliance setup must set the password before releasing its lock, an empty password must
  lock root, and DIY setup must leave the console unchanged.
  The shared dashboard control poller records POST and poll metadata on stderr: timestamp, route,
  curl exit code, HTTP status, response size, JSON/error presence, UUID and allowlisted result
  status. A refused or untrackable POST and an exhausted deadline also capture the guest control
  unit's state, restart/exit counters and queued/claimed request counts, with the existing
  20-second SSH probe deadline (`SSH_PROBE_TIMEOUT` overrides it). Correlate these with the
  runner's per-boot guest journals and control timeline before attributing a missing preview to
  the guest or the harness. Request bodies, free-text errors, preview values and credentials are
  excluded; diagnostic output never substitutes for the preview or typed approval assertions.
  The day-two Tari-mode prerequisite records a read-only Caddy baseline snapshot, and another
  if its existing config-read retries fail, before later reboots replace the evidence (#3001).
  The snapshot includes container running/restarting/OOM/exit state, the last 40 daemon log
  lines classified by allowlisted error phrases and Caddyfile line numbers, and the first 200
  configuration lines represented only by directive names and token counts. Config reads stop
  at 64 KiB, as does each Podman capture; truncation and unavailable probes are explicit. Both
  Podman probes have a four-second
  deadline inside the normal 20-second SSH probe deadline. Auth entries, config operands,
  arbitrary error text and local topology are excluded. An unclassified log line retains only
  its level and byte count; this snapshot does not establish an original cause or repair.
  The unreadable-config verdict and switching assertions remain binding.
  Before each host-side `pithead apply` the battery drives, it waits for the control spool to hold
  no queued or claimed request and reds the row if it never drains, keeping the harness's phase
  boundary deterministic. Apply does not stop an in-flight runner (#2363). Then the
  stack must return from a reboot with no
  hands on it, and the real commit gate — `pithead doctor --json` — must pass on that healthy
  stack yet refuse once a revenue service is down. The closing leg installs a `data_migration`
  bundle through `pithead os-update` and proves the migration hold: the chain services stay down
  until the slot commits, then start, with the pending marker consumed. Tari is then stopped on the
  committed slot (`appliance-chain-fault-leg.sh`, #2588): `pithead status`, `pithead doctor` and
  the dashboard's `Tari DOWN` badge must report it, and `./pithead up` must bring all three back.
  The badge must stay absent before the running dashboard's `TARI_NODE_DOWN_AFTER_SEC`
  debounce (900 seconds when unset) and appear within that debounce plus 180 seconds.
  Clock readings require successful numeric output; a failed initial clock refuses injection,
  and a failed or backward clock during polling fails timing and proceeds to recovery.
  The negative control requires a readable pre-debounce sample. Up to three consecutive
  unreadable samples are tolerated; a readable sample resets that count. An early `Tari DOWN`
  badge fails immediately and proceeds to recovery. A fourth consecutive unreadable sample
  or no readable pre-debounce observation fails separately. Failure messages record elapsed
  seconds and the badge verdict or read error, without dumping the full dashboard state. Unreadable, invalid or out-of-range debounce
  settings (the test accepts 1–3600 seconds) fail before fault injection; the guest policy
  is never shortened.
  After it, the floor-fallback leg (`data-floor-fallback-leg.sh`, #1393) installs a migrating
  bundle stamped with a version no release carries. Its copied build tree opts into the
  harness-only synthetic compose path, names its compose file explicitly, uses the resolved
  signing material, and records the file hash in `COMPOSE_SOURCE`, so the build does not need a
  git origin or a local dev-key directory. Its stamped bundle, its build log and the stamped
  `pithead-os-rootfs-<marker>` image tag its build creates live inside the leg's own temp
  directory, and the leg removes them all when it ends — success or failure — because nothing
  the leg writes on the host may outlive the job (#3299). The
  resulting slot cannot bring the stack up and falls back uncommitted: the
  previous slot's boot must put the `/data` floor back from the record the raise left, and the same
  fall-back with the record deleted must leave the floor alone and make `os-update` refuse with the
  failed-update premise. The power-cut leg (M10, #2067) then cuts power three times WHILE the
  provisioned stack is live — every earlier power cut in the battery landed on a bare guest
  (`fault`) or was a clean reboot; this is the first that hits a provisioned one. Before each cut,
  poll the monerod height up to 18 times, 10 seconds apart. An empty result fails the row and
  returns before flushing or cutting power. A non-empty result that is not a non-negative
  integer also fails before flushing or cutting power. The leg calls `vm_stop_abrupt`,
  waits three seconds, then calls `vm_start` for the same guest. After EVERY cut, the leg
  asserts every container returns and provisioning settles within 900 seconds without failed setup
  before recovery checks or the next cut, the image store stays runnable (the #1029 class — present, digest-matched
  and unrunnable — checked for the zero-length layer metadata `repair_broken_image_store` looks for),
  monerod stays readable at or above the height read and flushed to disk just before that cut
  (its default db-sync-mode does not fsync each block (batched flushes), so an unflushed height
  is not owed back; #2557), and the miner and the boot-gated slot commit both survive. A KVM
  guest never clears the sync gate (#2063), so this runs against the held (still-syncing) stack
  rather than the full remote-node repoint M10 describes on real hardware — #2067 allows that for
  a first version. Changes to this control path require a successful current-head
  `tier4-kvm` provision job that executes all three M10 cuts and recovery checks;
  pure selftests do not establish appliance recovery.
- **rig** — answer `RigForge` on the same page and prove the other machine this image installs:
  it mines from the baked binary with no compile and no clearnet, starts no containers at all,
  and takes an A/B update — install, boot, self-commit on the miner running, persistence —
  exactly like a coordinator. (Uncommitted fallback is the update phase's to prove: a
  provisioned rig commits the moment its miner is up, so the uncommitted window closes by
  design.) A rig serves no dashboard, so one that silently never mines is invisible to
  everything except this. The reboot leg applies `max_temp_c` through the control path, waits
  for that change's provenance on the timer-refreshed feed, then checks the value and unchanged
  revision/change ID after reboot. Feed reads retry up to 12 times, five seconds apart; missing
  provenance fails the leg. A power-cut leg (M13's rig half, #2067) then destroys the guest
  mid-mining and asserts the same "mining unaided" fact off a real
  `virsh destroy` and that the slot is still committed afterwards. Its share leg (#2063, #3425) boots a second,
  concurrent guest as a remote-node coordinator (`stack`'s helper, from the same image).
  Through the "Set up again" entry it points the rig at the coordinator by IPv4 address,
  then by `kvm-share-coordinator.invalid`, then back by address. The hostname is a fixture
  in the rig guest's volatile `/etc/hosts` overlay. Save the original contents once,
  then reapply the entry after every setup boot, before authenticating or submitting;
  guest IPv4 resolution must name exactly the coordinator before and after each switch.
  An unmapped `.invalid` name must fail the same hostname arm before provisioning.
  Each arm requires exactly one pool in the miner config, naming the requested endpoint.
  With the rig stopped at setup, the leg records its accepted-share baseline, then polls
  the coordinator's `/api/state` every 15 seconds for up to 600 seconds per arm
  (`PITHEAD_OS_RIG_SHARE_WINDOW_SEC` overrides that bound). Two consecutive observations
  must show accepted above that arm's baseline and positive one-minute `h60` on an online rig worker. The fixture uses the serialized
  `/api/state` worker fields; the internal `h10` field is not part of that response.
  Every observed rig counter must have zero rejected and invalid shares; either becoming
  positive fails immediately. The coordinator's built-in miner must also have accepted
  shares on the exact worker named by its guest hostname, with an integer accepted counter.
  Missing or malformed worker fields cannot pass. Each arm logs its accepted baseline
  and bounded initial/final observations: row counts, numeric share counters, hashrate and
  online flags only. Worker names, addresses and unrelated state fields are excluded.
  A failed state request cannot contribute a passing observation, even with a parseable body. The hosts fixture is restored and the
  rig root verified read-only without remounting it. The leg then cuts the coordinator’s
  power, waits for a new boot, and requires both the rig and that coordinator’s named
  built-in miner to advance their accepted counters between post-boot samples (#3077).
  Counter resets are allowed; stale counts, a different worker or only one miner advancing
  fail. State reads pass dashboard credentials through curl’s config stdin, keeping them
  out of process arguments and rejecting credential line breaks. The coordinator guest
  is torn down on success and failure. `selftest-rig-share.sh` exercises the complete leg with
  fake transport, clocks and worker snapshots, including stale return-arm shares,
  rejected/invalid counters, missing fields, hostname failures, extra pools, coordinator identity/counter types, hosts-file write failures and read-only-root verification. Each fake setup boot
  discards the hosts overlay, matching the appliance boot contract.
  `selftest-rig-share-power-cut.sh` exercises recovery polling, worker identity, credential
  transport, cleanup and the real harness’s PASS/FAIL accounting without guests.
  After the address arm the leg asserts the M11 hashrate floor (#3996): the rig's own
  RigForge feed must report a nonzero hashrate (`rig_share_hashrate_wait`). The M12 adopt leg
  (#3069) runs after the power cut (`tests/os/rig-adopt-leg.sh`): it enables the
  coordinator's control channel, previews and commits an adoption with typed `APPLY`, polls
  until the worker reads adopted with a reachable API, pushes one reversible `watchdog_interval_min`
  change to `applied` by its exact `change_id` — never `DONATION`: the rig mines to the
  coordinator's stratum during this leg, and the only probe from a fleet-standard `DONATION` 0 is
  upward, which donates the dev fee to XMRig (#4184) —, checks the rig's pools, pool address, user and
  password fingerprints unchanged (a mismatch names the field that moved, #4352), restores the
  original value, and proves the unpinned bench host still cannot reach the control port;
  `selftest-rig-adopt.sh` covers those paths without a guest.
  A bench with no reserved remote Monero node counts the share and power-cut checks as `missing` leg skips, using
  the same inputs as the `stack` phase. The final "Set up again" leg submits
  `role=pithead` to select the coordinator without a local miner, then requires the
  `pithead` role marker, coordinator config creation and removal of rig data.
  `selftest-setup-again-coordinator.sh` exercises that POST and rejects a `both`
  marker with fake transport; the real transition runs in the `rig` phase.
  The rig-update leg (`tests/os/rig-update-leg.sh`) also drives RigForge's `POST /update-check`
  (rigforge#700) twice: against the bench-local release seam, and over Tor against the real release
  channel, after which no Tor may be left running. An image whose RigForge does not ship the route
  records one `by-design` skip per call. An image that ships it without the unit on the rig, or a
  rig the probe cannot read, fails the leg (`selftest-rig-update-route.sh`).
- **rigmedia** — M14, #1829/#2069: the other rig a user can have. Boots the image as removable
  media beside a blank internal disk (the install phase's own boot shape, USB bus,
  `removable=on`) and answers `RigForge` without ever installing. Asserts the rig mines from the
  stick, no containers, volatile journald, an unaided reboot returns it mining, and the blank
  disk stays byte-for-byte untouched. Reaching the wizard again from a stick-run rig needs the
  bootloader path (#1318) and is not this leg's job. Its update leg (#4543,
  `rigmedia-update-leg.sh`) runs `pithead rig-update check` and `install` against the bench-local
  release seam with the running version aged: Tor is asserted idle before and after the check and
  after the update, the other slot boots and self-commits, the rig mines through a second boot,
  and role, `rig.json`, both tokens and the minted `rig_id` in RigForge's config are unchanged
  (`rigmedia-update-verdict.sh`, `selftest-rigmedia-update-verdict.sh`). A last check without the
  seam reads the real release channel over Tor, retrying an HTTP 403 or 429 answer on the same
  bound as the disk rig's check (`rig-update-channel-check.sh`), and requires Tor stopped
  afterwards. The two
  rig-id rows require the 32-hex `rig_id` read before the update to be the one read after it and
  on the second boot. Three legs follow it (#4544), all through
  the verb. `rigmedia-refusal-leg.sh` offers seven bad releases (corrupted signature, foreign
  `compatible`, older bundle, older release, equal bundle, equal release, release above
  `--max-version`) and requires the same slot, boot and marker, nothing staged, the rig mining
  and `rig-update.json` at `refused` with the reason; the bundles are tiny, signed with the dev
  chain on the bench host. `rigmedia-fallback-leg.sh` builds a bundle stamped one patch newer
  from `git archive HEAD` whose `xmrig.service` drop-in fails `ExecStartPre` after 75 s (long
  enough to read the new slot before it reboots), installs it, and
  requires the bootloader to return the rig to the old slot, `rolled_back` in `rig-update.json`,
  the failed slot marked bad, mining and a second boot on the old slot. `rigmedia-revoke-leg.sh`
  posts `POST /release` with the master token and requires `401` for the old token on the read
  and control routes, `200` for the new token on the feed and mining to continue; it is a counted
  `missing` skip while the baked RigForge has no such call (rigforge#681), and a bench job that
  must run it passes `options.rigforge_ref` for a RigForge commit that has it. A probe for the call
  that gets no answer or cannot read the control server fails the leg. The leg covers the rig-side
  call only; Remove rig on the coordinator does not make it yet (pithead#4016). The verdicts are
  pinned by `selftest-rigmedia-refusal-verdict.sh`, and the three legs, the fallback wait and
  the refusal and fallback cleanup on failure by `selftest-rigmedia-legs.sh`; the revoke leg
  runs last and re-keys the throwaway rig, so it restores nothing.
- **media** — the physical-presence configuration channel (#786 sub-issue D): provisions via the
  ESP pre-seed path, then attaches a separate settings stick carrying a changed `config.json` and
  reboots. The wallet the stick changes to is the named throwaway `MEDIA_WALLET_ALT` — the same
  never-fundable key the v1.20.0 restore fixture derives from its public seed, because the stick
  needs a second primary address; the starting payouts are the wallets from the environment. Asserts the exact diff appears on the console (the changed wallet address in full, read
  directly from the serial file so an early match cannot be lost to a broken pipe, a changed secret
  only named, never shown). The countdown applies the change, settings the minimal stick did not
  name are preserved, and the applied file is consumed. A second reboot proves pulling the stick
  mid-countdown cancels the change. A separate password-recovery stick changes the dashboard
  password: serial names `dashboard.auth.password` without its value, the old login returns 401,
  the new login returns 2xx, and the settings file is consumed. An unreadable stick fails the
  consumption check rather than counting as an absent file.
  Each removable-stick fixture must finish
  partitioning, formatting, mounting, configuration writing and cleanup before guest attachment.
  Partition readiness is limited to 50 polls at 0.1 seconds; partitioning, loop attachment,
  formatting, mounting and cleanup probes use a 10-second timeout with a 5-second kill grace.
  Construction or attachment failure ends the phase before reboot or product assertions for that
  leg. Cleanup verifies the loop backing path and mount source, uses ordinary unmount and removes
  only the empty temporary directory; unknown ownership or failed unmount retains resources.
  `selftest-media-fixture.sh` exercises delayed and missing partitions, construction failures,
  cleanup refusal and both callers without a guest or root privileges.
- **fault** — power cuts mid-write and mid-commit, plus a corrupt bundle. A brick is
  disqualifying. A closing leg (the #1029 class, #2067) boots a FRESH guest and destroys it while
  its very first boot is loading the baked container images from the archive — the interrupted
  write a real USB stick produces, on a disk this harness can actually destroy mid-write. The bar
  is the same as #1029 itself: the next boot either repairs the image store or refuses with a
  legible console message, never silence, and the wizard must still serve afterwards.
  Fault E (#4038) runs `recovery-bundle` on the fault guest with no container running and a
  deliberately failed pithead unit and a dummy unit installed at run time; the archive is a zip taken with
  `--since` and `--until`, mode 600 under `/data/pithead/support-bundles`, and must hold the failed unit's
  journal line with its seeded `--rpc-login` redacted and no copy of the value anywhere in the archive, the dummy unit's file, the whole-journal, kernel and boot-list files and a manifest with
  the journal facts; its path must appear on the serial console, which also records how many quadlet
  container units carried journal lines.
- **reset** — first, boot the real **Set up again** menu entry on a provisioned coordinator
  with local chains and the non-default nano pool. Each setup-again session separately checks
  the current boot journal for a minted token, the new-boot serial slice and tty1 text from
  `/dev/vcs1`. `wizard-console-leg.sh` restarts both gettys during a paused direct announcement
  and requires the current URL and token before releasing it; disabling issue publication is
  its negative control. Bounded console captures and getty properties are retained between `BEGIN setup-console`
  and `END setup-console` markers in the collected rig log.
  `selftest-wizard-console.sh` checks publication, replacement, cleanup and failed verdicts.
  The authenticated wizard must name the saved
  coordinator role (`pithead`, or `both` for an appliance whose own miner the 2.1.0 defaults enable)
  and prefill its answers with secrets blank; the on-disk role marker must equal the named role.
  POST **Keep it** through the wizard;
  require the original dashboard login, unchanged configuration and host identity, both chain
  sentinels, resumed Monero height and the same onion address. Boot the entry again and submit
  the served config; require the credentials card's login and the same chains and identity.
  Both returns poll for successful setup completion, HTTP 200 with the dashboard's
  `sync.monero` state object, and resumed height. A timeout reports the stage, height verdict,
  HTTP status, curl exit and setup verdict without response bodies or credentials.
  `coordinator-setup-again-leg.sh` implements this leg; `selftest-coordinator-setup-again.sh`
  uses the generated dashboard response fixture and drives failure controls without a guest.
  `selftest-confirmed-setup.sh` drives the real installed wizard and setup functions with host
  effects stubbed: accepted forms re-provision, Keep it and rejected forms do not, provisioning
  errors reach the retry path, restored browser submissions skip the new-node preflight,
  and direct headless setup still refuses a deployed machine.
  Saved-answer comparisons exclude the read-only `config_version` host stamp, which the wizard
  omits. The selftest runs the sanitizing query against a stamped config with populated secrets;
  a prefill failure reports only fixed shape verdicts and a changed-answer count.
  Leg 0 then runs the cheap reset tier on the same provisioned guest: `pithead config-reset -y` must clear
  `config.json`/`.env`/`Caddyfile` and the Tor-only egress firewall, re-arm the first-boot wizard
  while `pithead-boot` stands down (the two systemd conditions come out opposite), and keep every
  data directory — asserted by resubmitting the same config through the wizard's real HTTP flow
  and requiring the monero chain directory to survive, monerod's height to resume at or past its
  pre-reset value (no resync), and the Tor onion address, read from the hidden-service hostname
  file rather than `.env`, to come back byte-for-byte unchanged. The following reset-slot leg
  reboots through the real health gate on A, installs a v2 bundle with `pithead os-update`,
  and requires committed primary B with A still good. It takes an encrypted backup and tests
  three config-reset rounds: wizard setup, CLI `restore -y` plus `up`, and a reboot with setup
  still open before finishing setup. Before each normal reboot, provisioning must settle
  successfully, the rendered environment must exist, and status and doctor must pass;
  old containers answering during wizard handoff do not establish readiness. Every reset boot
  and final normal reboot must remain B|v2 with A good and ORDER="B A". Fallback stays red and is re-armed before the next round.
  The leg adds about 60 minutes to RC gate job 3b (reset,stack); a missing precondition is a
  counted missing leg, never proof. Update leg 1 separately requires the fresh spare B to
  remain uncommitted while its setup page serves. Leg 1 is the deep tier: the real
  `pithead factory-reset -y`, which arms the `pithead-reset` marker on the ESP and reboots; assert
  it comes back to the wizard with the provisioned config and old container images gone, the
  seeded dirs back, and a FRESH host identity (SSH host-key fingerprint, machine-id) — the deep
  tier keeps nothing of the old owner's. Leg 2 corrupts the data partition's ext4 magic and
  requires repair with the survival sentinel intact and no additional ESP wipe record.
  It polls `vm_state` before touching the stopped disk and calls `vm_start` only after
  detaching the loop device. `selftest-reset-lifecycle.sh` checks lifecycle routing,
  operation order and failure handling without a guest. A successful current-head
  `tier4-kvm` reset job remains required to prove the boot and persisted-state paths.
- **image-upgrade** — boot the submitted appliance image, create a sparse loop-mounted XFS with
  reflinks under the disposable guest's writable data partition, verify and install the published
  v2.0.0 bundle without modifying it, then invoke the existing image-upgrade harness against the
  submitted images. The baseline uses remote Monero and remote Tari, and keeps its five data dirs
  on a shared root beside the version dirs on the same reflink volume, the layout `pithead upgrade` needs before it deploys a fresh version dir. The phase replaces only the disposable candidate bundle's image public key with
  the tier's debug-registry public key, so submitted images are verified against the key that
  signed them. When `PITHEAD_REGISTRY_CA` is set, the signed candidate also carries that CA as
  `cosign.registry-ca.crt`, where `verify_release_images` and the harness read it. Baseline setup,
  candidate upgrade and baseline rollback all use the CLI's existing DIY test override inside the
  appliance-shaped Podman guest, so derived host files use one render mode. Its private volatile
  script is invoked through `bash`, so a
  noexec mount cannot prevent the gate from starting. It proves bundle trust (including a wrong-key
  refusal), exact old/new OCI revisions, upgrade and rollback, secrets, telemetry, worker return,
  and resumed hashes. The baseline uses `pithead-v2.0.0-baseline` so a candidate whose `VERSION`
  is still `2.0.0` gets a fresh version directory. The candidate upgrade and baseline restoration
  both enforce the strict Tor-egress check. Release-input preparation failures name only the
  failed sub-step, a redacted
  command, and its exit status. Downstream guest failures name only a fixed stage (including the
  mountpoint or loop-mount half of reflink setup) and integer exit status; command output, tokens,
  keys, signature material, and topology stay hidden. Its EXIT trap stops the stack, unmounts the
  XFS, and removes the sparse file.
- **realupgrade** — opt-in, not run by `all` (#4193). Fetches the newest published appliance image
  older than the tree's `VERSION` (override: `PITHEAD_REALUPGRADE_OLD_TAG`), verifies its `.sha256`
  asset (the release publishes no signature for the image) and records the digest. A release image
  trusts only its baked RAUC keyring, so a scratch copy in the job workspace is patched offline
  with `losetup -Pf`: the dev signing certificate is appended to `/etc/rauc/keyring.pem` beside the
  release certificate, `/etc/pithead-variant` is set to `debug` (the dev-chain candidate is a debug build, and the dashboard refuses a variant change), and a oneshot unit seeds the update-seam base URL and the chain-data
  sentinels once the stack checkout exists on `/data`. The planted paths and the certificate counts before and after go
  into the evidence file; the keyring is the only trust anchor the update path checks (it has no
  separate cosign key). If the copy will not mount or boot, the phase fails and reports; it never
  falls back to a nightly image. The release image has no SSH, so the guest is provisioned through
  the wizard and aged through the dashboard API (pinned host name, non-default stratum port,
  changed password) with a bench-side stratum client attached. The candidate is built from this
  tree with the dev chain through the existing `_build_bundle` path, and the update runs through
  the dashboard (check, download, verify, install, ordered reboot). The commit must arrive inside
  the boot-gate timeout plus 50% with no reboot offered while the new slot verifies. A 10-minute
  soak with one extra reboot then checks doctor, failed units, slot state, config, login, wallets,
  sentinels, TLS fingerprint and SANs, mDNS and the stratum client. The negative control hard-resets
  the uncommitted slot until RAUC falls back and requires a `rolled_back` verdict and a still-saveable configuration. From v2.0.3 (the first build carrying the #3909/#3910 fixes) the verdict must also be flagged `interrupted` with a blocking list naming
  "interrupted before the update was verified"; on older N-2 images the cause row is a counted `missing` leg skip ("the N-2 image predates v2.0.3, the first build with the #3909/#3910 fixes (#4338)") and the leg passes on `rolled_back` alone. A head-built old slot cannot stand in: with the candidate's VERSION it records `updated` after a hard reset, and with a lowered baked VERSION the first-boot wizard asks the staging registry for images tagged with that lower version, which it does not hold (#4338). The stratum row asserts only that the port accepted a connection after the extra reboot; accepted shares need a synced chain and are not covered. The typed `REBOOT`
  confirmation is a dashboard UI gate with no API surface, so the phase posts the reboot action and
  the Playwright suite owns the typing. Every leg logs a timestamped `realupgrade-leg` line.
  `--phase realupgrade-main` runs the upgrade and soak legs and `--phase realupgrade-negctl` the
  negative control, each on its own fresh guest, so the 240-minute cap can be met by two jobs;
  `PITHEAD_REALUPGRADE_LEGS` (comma list of `upgrade`, `soak`, `negctl`) selects legs for a local run.
  On failure the job keeps the pithead-boot journal, verdict JSON, grubenv and doctor output in
  `pithead-os-serial.log.realupgrade-<leg function>` (for example `realupgrade-_ru_upgrade_and_soak`). Guest-less logic is covered by
  `tests/os/selftest-realupgrade.sh`.
- **stack** — one stack suite, two channel harnesses (#2062, `docs/dev/testing-strategy.md` § J):
  provisions a guest in remote-node mode from the first wizard submit (`monero.mode=remote` at an
  already-synced bench node; `tari.mode=remote`, or `off` per #1855 when no reserved Tari node is
  set) so the sync gate clears in minutes instead of never, then runs `tests/integration/run.sh` —
  the DIY gate, which has never once driven the appliance runtime
  (podman through the docker shim, read-only root, `/data/pithead`, the control runner as a systemd
  unit) — against it: a non-destructive `--check`, then `--lifecycle --fault-injection --hardening
  --auth-fail-closed --stratum-tls-repair` against the `remote-main-secure-tari` scenario, then
  `remote-main-stratum-tls`. The latter runs the shipped XMRig against the guest proxy: wrong
  and unconfigured passwords and a changed TLS pin must be refused with no job, active
  connection or accepted share for 120 seconds each. A separate raw probe omits the wire
  password. Fixture setup authenticates without submissions and disconnects to retain a
  numeric zero accepted counter; refused clients create no worker row. Correct-pin TLS and
  same-port cleartext must each produce a new proxy-owned accepted share within 600 seconds.
  The scenario uses the appliance's enabled local miner without a borrowed-rig credential
  transport. The shared gate verifies appliance identity and the enabled miner before apply;
  a named borrowed rig still requires runner-owned handoff and exact credential restoration.
  `selftest-stratum-controls.sh` checks miner lifecycle, counters, pinning, suite dispatch and
  the authenticated appliance scenario boundary with mining assertions enabled.
  The probe reads XMRig's private `log-file`, separate from stdout: the pinned binary disables
  console output when stdout is a regular file. The fixture reproduces that behavior.
  The first live remote-node
  coverage on either channel (#1446). Reuses the same reserved-node env vars as the `provision`
  phase's remote-node consumer row below; without them the phase records a counted `missing`
  skip (#2356) rather than a bare line, so a bench that cannot run it says so in the tally. Measured cost: about
  fifteen minutes to a mining guest, then the existing lifecycle checks; authentication controls
  add eight minutes of negative observation and up to twenty minutes for accepted shares. The scenario
  invocation names `--scenario` on purpose — the harness's default is its whole 15-scenario matrix,
  nearly all `monero.mode=local`, which this guest has no chain for. Two parity rows are out of
  scope here for want of inputs this guest cannot give them: the `monero.mode=local` scenario
  (#2443, needs a seeded chain) and `--xvb-routing-smoke` (#2444, its probe discards its own
  diagnostics, so the red is unreadable).
  The guest runs with `xvb.enabled` false. One short leg (`appliance-xvb-short-leg.sh`,
  `selftest-xvb-short-leg.sh`) runs right after provisioning and before the DIY gate. It first reads
  the dashboard's mode as `P2POOL (XvB Disabled)`. It then checks that the guest reaches the XvB
  endpoint through Tor, and records a counted `missing` skip with the reason when it cannot. Next it
  sets `xvb.enabled` through the host-side config edit and `./pithead apply -y`, waits for the
  dashboard to show XvB active with a zero fetch-failure count, and routes the live proxy to XvB with the
  controller's own actuator. The proxy's one enabled pool must be the XvB pool over Tor under the
  stack wallet's donor id. It restores the P2Pool route and the snapshotted config, and requires the
  dashboard to read XvB off again. Each wait is bounded (180 s state, 150 s proxy API and route), so
  the leg adds a few minutes.

`--keep` leaves the VM and disks for inspection; `--phase boot|update|install|provision|setup-defaults|rig|rigmedia|media|fault|reset|image-upgrade|crossupdate|realupgrade|realupgrade-main|realupgrade-negctl|stack|tor-heal|tor-heal-saturated|tor-heal-exhausted|tor-heal-dropcells|p2pool-heal|monerod-redial|all`
scopes the run. A failed assertion is recorded and the run carries on, so one bench boot collects
the whole battery; the run exits non-zero if anything failed. Standalone `all` means every phase
except crossupdate, the realupgrade phases and the opt-in heal and re-dial phases, including image-upgrade, fault, reset and stack.

Every RC candidate needs the full battery, but not as one bench-ci `phases: ["all"]` job: that
exceeds the 240-minute cap, and bench-ci refuses it before job creation. Submit the phase groups in
[the release procedure](../../docs/dev/releasing.md#which-gates-are-automated-and-which-are-not).
Completed rows stay valid when a later phase fails or times out.

Every phase is called through `_run_phase` (#2356), the one place `run.sh` invokes them from: if a
phase call adds nothing to the pass/fail count or any skip bucket — the shape a required input
being absent produces, when the phase's own code has nowhere to record that — the wrapper itself
counts it as a `missing` phase skip. And a run where every requested phase skipped this way is not
a clean pass: `0 passed, 0 failed` now prints "no requested phase ran" and exits non-zero, instead
of reading as an empty success. A run that executed at least one row, pass or fail, keeps today's
exit code.

The image-upgrade phase fails closed unless `PITHEAD_OS_MONERO_NODE_HOST`,
`PITHEAD_OS_MONERO_RPC_PORT`, `PITHEAD_OS_MONERO_ZMQ_PORT`, and `PITHEAD_OS_TARI_NODE_HOST` are
set, the same inputs the stack phase reads. These are endpoint names, never values committed to
the repository. The harness resolves each node host on the bench host with `getent ahostsv4` and
gives the guest only the first IPv4 address; a host with no IPv4 address fails as a
`monero-node-address` or `tari-node-address` input failure that does not print the host. The guest
script prints `stage=<name> passed` or `stage=<name> failed` (with `primitive=tcp zmq` or
`primitive=rpc http` for the remote-node probe) to its serial console and the harness log. These
lines never include a host or port. During the gate the script runs the shipped
`pithead-miner-recovery` agent every 30 seconds against the install directory (`current`), because the guest has
no `/data/pithead` for the appliance timer, and prints `miner recovery agent restarts during the gate: N`
(#4783). Local-chain directory
continuity runs as the phase's last leg (#2225) when `PITHEAD_OS_LOCAL_CHAIN_ROOT` names a bench
directory holding `chain.img` (a prepared Monero chain filesystem image) and a writable `copies/`
directory. The leg clones `chain.img` into `copies/` with `cp --reflink=always`, attaches the clone
to a fresh guest, runs the gate in local-Monero mode and removes the clone when the run ends. An
aborted run removes it in the EXIT cleanup after the guest is destroyed, and a `--keep` run leaves it
for the kept guest. Each run first deletes `gate-*.img` clones older than 12 hours from `copies/`,
which bounds what a killed run or a host reboot leaves behind, and a `--keep` clone goes the same way once it is that old. The source image is never written;
the leg fails if its size, mtime or inode changes. The root path may use only letters, digits and `/ . _ -`. With the variable unset the leg
records one counted `by-design` skip.

The final summary carries the same missing/by-design/covered skip vocabulary as the integration
harness (`tests/integration/lib/skip-accounting.sh`, #1083/#1444), sourced rather than
re-implemented so the two tier-4 summaries read the same way (#2064). It prints the three buckets
separately — scenarios, phases, legs — and the class breakdown under them in the integration
summary's own wording, so the two can be compared line for line. For a run with no other skips,
the rig and update phases contribute six skip rows:

```
os harness: <N> passed, 0 failed
skipped: 0 scenarios, 0 phases, 6 legs
  of which: 2 missing (an input would have run it), 3 by-design (this run's mode excludes it), 1 covered elsewhere
```

These six rows are the rig phase's three by-design rows, the update phase's two missing rows,
and leg 4's covered row. Two of the rig phase's rows are the RigForge `POST /update-check` calls,
skipped while the pinned RigForge does not ship that route; a RigForge that ships it runs both,
which leaves four rows with one by-design. `--phase update` contributes three rows (`2 missing,
0 by-design, 1 covered`), and `--phase rig` contributes its three by-design rows. These counts
assume update leg 4 reaches its commit verdict; otherwise its covered row becomes missing.

Conditional skips add to these counts. An unset `PITHEAD_OS_LOCAL_CHAIN_ROOT` adds the
image-upgrade phase's by-design row, and a reserved Tari node that is unset or given as an IPv4
address adds the provision phase's missing accepted-by-name row (#2351). Without Node.js on the
harness host, the rig phase adds one missing leg for the card's rendered text (#1867). Without
reserved Monero-node inputs, it adds two missing legs for coordinator mining (#2063) and recovery
after a coordinator power cut. Other phases also count their unavailable-fixture skips. The provision
phase's reserved-node row is a mandatory assertion, including when the node requires an RPC login;
missing required inputs fail rather than add a skip.

A passing `stack` channel also prints the DIY gate's `did NOT run:` block under its channel label
(#4697): each entry's class, kind, name and reason, once. Only the block that follows the gate's own
summary line is replayed, so an earlier diagnostic that carries the same words is ignored, and every line of the block is kept even when its class is unknown or its reason spans lines.
Terminal controls are stripped and the text is redacted. The per-skip warnings and bullets that the
`(#1397)` row selector would otherwise forward a second time are dropped on a pass. The gate's
capture is still deleted afterwards, and a failing channel still prints the whole capture.

`--require-complete` (#3996) turns `missing` into failure material: the release rig/rigmedia/media
split is submitted with it (`docs/dev/releasing.md`; the flag goes to each phase of that split), and the run then prints a failed row and exits non-zero when
any row skipped for a missing input, so the accepted-share row can never pass as a skip on the job
that gates a release. Until bench-ci#2480 puts `node` on the tier4-kvm harness host, the rig
phase's #1867 card-render row is itself one of those missing skips, so that split fails closed on
it by design. `by-design` and `covered` skips stay accepted — the flag asks one question: did the
job get every input it said it would run with? The verdict is the pure `require_complete_verdict`
in `tests/os/require-complete-verdict.sh`, covered by `selftest-require-complete.sh`.

A row that cannot apply to the guest under test is a named, counted skip, not a silently absent
row or a folded-in early return. Which class it takes is decided by one question, and the answer
is not a matter of taste: **could a different invocation of this same harness against this same
box have covered it?**

- `by-design` — no. A rig guest has no dashboard, control API or compose stack, so the
  dashboard-scoped legs cannot apply to it under any phase. Recorded at phase entry, before the
  first fallible step, because a fact known before anything runs must not be reported only by the
  runs that get far enough to reach it. A RigForge that predates `POST /update-check` is the same
  class: the pin fixes what the image ships, so a release run cannot supply the route. That is read
  from the rig, so it is recorded where the leg runs.
- `covered` — it was proven elsewhere in THIS run, and the reason says where. The update phase's
  legs 1-3 never provision, so nothing pithead-boot owns runs there; leg 4 provisions the same
  guest and asserts the commit verdict, so the row is recorded **after** leg 4, classed on what
  leg 4 actually did. A leg 4 that returned early downgrades it to `missing` — a skip that claims
  cover on a run where nothing covered it is worse than no skip at all.
- `missing` — yes, and this is the only class that is a gap. The held-chain release and the
  /data-floor restore (#2055 G1) belong to pithead-boot, remain unexercised by `--phase update`,
  and are proven by `--phase provision` or `--phase all`. Calling them `by-design` would book
  a real, reachable gap as accepted.

Boot-menu version repair runs through `pithead-boot-version.service` on provisioned and
unprovisioned guests, once the ESP is mounted. The update phase replaces the initial slot's
version metadata with the plain version, restarts that service, and requires the build label
restored in grubenv. It also checks both slot titles in the serial menu after the committed
update. This repair is an assertion, not a missing skip.

This is distinct from the remote-node row below, where a missing input stays a counted
**failure**: the classes are for rows the configuration excludes, never for inputs the bench
forgot.

The battery has no wallet defaults. `PITHEAD_OS_PAYOUT_MONERO` and `PITHEAD_OS_PAYOUT_TARI` are
required on every run and every phase; the test host passes in the owner's addresses. When either
is unset or empty, `run.sh` exits non-zero before `require_host`, before any guest exists, naming the
missing variable and never a value. Every guest the battery configures pays those wallets,
including the media sticks, whose guest never reaches a chain node. GitHub-hosted checks run no
battery, so they need neither variable.
The v1.20.0 restore fixture (`tests/os/fixtures/v1.20.0`) deliberately restores a
throwaway identity and a fixture donor id on a guest whose node hosts are the unreachable fixture
address, so it never mines; the restore leg asserts that host is unchanged after the restore. XvB keeps its default
`xvb.donor_id` of `auto`, the first 8 characters of that Monero address, so XvB hash is the
owner's; `selftest-owner-payouts.sh` fails if any guest config sets the donor id explicitly.

The provision phase's remote-node consumer row is mandatory and takes reserved, reachable test
nodes from `PITHEAD_OS_MONERO_NODE_HOST`, `PITHEAD_OS_MONERO_RPC_PORT`,
`PITHEAD_OS_MONERO_ZMQ_PORT`, `PITHEAD_OS_TARI_NODE_HOST`, and
`PITHEAD_OS_TARI_GRPC_PORT`. Like image-upgrade, the provision, stack and rig phases resolve the
Monero node host on the test host and give the guest its first IPv4 address, because Pithead
refuses a name there. `PITHEAD_OS_MONERO_NODE_USERNAME` and
`PITHEAD_OS_MONERO_NODE_PASSWORD` may be empty when the test node allows it; when supplied they
must be disposable test-only credentials, never an operator credential. Supply these to the
root-run battery without overriding `HOME`. The login is a Monero-node credential, not endpoint
identity, but the dashboard carries it with the endpoint under the typed confirmation: the preview
warns without echoing either credential, then the confirmed commit stages mode, endpoint and login
together for the host-side reachability preflight. This never leaves local mode with a foreign
login attached to the still-running local monerod/wallet-rpc containers, or remote mode short the
login its own preflight needs. Before that edit, the fixture sets `p2pool.clearnet=true` host-side:
p2pool otherwise routes its Tari merge-mining connection through Tor, and Tor's exit policy refuses
a private address — which the reserved test nodes always are — while the dashboard cannot commit
that setting on an appliance. The row checks the current p2pool container's narrowly extracted
Monero and Tari endpoints and, for each nonblank proposed login part, that p2pool's live
`--rpc-login` carries it (compared on the harness, never printed). It then binds the
current-startup `uses chain_id` verdict to that Tari endpoint (or its documented SOCKS loopback
bridge). It then restores the original local-node
configuration. Missing node inputs are a counted failure, never a skipped release gate.

On a failed current-startup Tari round trip, the row first searches the full current P2Pool log
(not a retained tail), then records the opaque runner-selected provider ID, the first failed
runtime predicate as a bounded reason, and allowlisted Monero/Tari RPC and sync fields from the
guest's existing authenticated dashboard clients. Those readiness fields are diagnostic only: the
current-process `uses chain_id` handshake remains the pass assertion.

The `stack` phase's lifecycle reset-restore leg also restores while firstboot is starting.
After the ordinary open-page restore, it resets again and restarts the guest's firstboot
service with a temporary test wrapper. The wrapper pauses console announcement after the
entry check and before round opening; the real encrypted CLI restore lands configuration
before startup resumes. The leg requires successful firstboot exit, removal of the wizard,
free HTTP/HTTPS ports before `up`, a stable Caddy and a dashboard response. It removes the
runtime service override afterwards. `selftest-wizard-startup.sh` covers startup, round
preparation, retained retry configuration and installer behavior without a guest.

## Static verification

`tests/os/verify-image.sh` is the cheapest gate and runs without KVM — it mounts a built image
read-only and checks that no test material shipped, that every baked fix is in the artifact, and
that the boot path's files sit where the firmware and GRUB will look. It compares the shipped
compose with its stamped source after removing only the five first-party digest pins.

```bash
sudo tests/os/verify-image.sh os/rauc/build/system.img          # release: test artifacts REFUSED
sudo tests/os/verify-image.sh os/rauc/build/system.img --test   # harness build: SSH key expected
```

## Soak probe

`tests/os/soak-probe.sh HOST LOGDIR [--start|--read]` is the 7-day unattended soak's daily
reader (#1652). It streams `tests/os/soak-read.sh` in one non-interactive, read-only SSH
session. Keep `soak-probe.sh`, `soak-read.sh`, `soak-record.sh` and `soak-selftest.sh` together
with `soak-local.py` when copying the probe into the test kit. Run the local probe on
Linux or macOS with Bash 3.2 or newer, Python 3 and jq. GNU coreutils are not required
on the workstation: Python handles UTC timestamps, SHA-256, base64 decoding and the
180-second SSH timeout. The streamed collector still runs on the Linux appliance.
The self-test also reads
`dashboard/mining_dashboard/helper/http.py`; preserve all six repository-relative paths
in copied kits (the four shell scripts and Python helper under `tests/os/`) to exercise the real bounded HTTP helper. Nothing is installed in the guest.

Run `--self-test`, then `HOST LOGDIR --read` before opening the window. `--read` saves
`read.env` and `read.firewall.json` locally without creating a baseline or counting a soak day.
The KVM `provision` phase exercises this mode on its disposable provisioned appliance. Its
assertion requires measured memory and an egress table, plus every optional reading present
as a number or `?`; it does not prove seven days of mining. Run the scheduled daily probe
from the build host, never from a resident session.

Open day 0 with `--start` only after both chains are synced and no migration is pending,
as required by the kit's pre-soak step. `--start` refuses an absent or unreadable egress
table, or a live Monero/Tari first-sync clearnet exemption. An unreadable exemption check
also refuses the start. It preserves the attempted reading in `refused-start.env` and
writes no new baseline or start marker. The steady Tor-first rules must be present first.
A new `--start` opens a new window and resets the sampled memory maximum.

Each daily read appends one line to `LOGDIR/soak.log`, scored against these rules:

1. One boot: boot time and journal-directory count agree with day 0.
2. Container restart counts and start times remain flat.
3. Every day-0 container runs and is healthy, except `xmrig-proxy` health (#1098).
4. Exactly the probe's own SSH login occurred since the previous read; no interactive
   sessions occurred. Each read saves its journal cursor in `ssh.cursor`. The next read
   counts from that cursor, so no login falls between two reads or gets counted twice.
   A count of 0 fails because the probe's own login is the instrument's positive control.
5. Chain state, resources and useful mining are recorded, without gating the soak.
6. The `inet pithead_egress` table is present and its stateless ruleset hash equals day 0.
   An absent table, an unreadable listing or hash, or a changed hash fails.

The owner approved rule 6 and the sampled-memory definition on 2026-10-06. The firewall
collector checks `nft list tables`, then reads `nft -s -j list table inet pithead_egress`.
It hashes sorted-key JSON with SHA-256, excluding nft metadata, object handles and dynamic
set elements. Counters are omitted by `-s`. Static set elements and dynamic set definitions
remain in the hash. This proves sampled policy stability, not continuous enforcement or
packet delivery between reads. A missing daily line or a failed SSH read fails the soak.
The probe compares recorded UTC sample dates, including failed SSH attempts, to detect
skipped dates. It records their count as `missing_days` and fails that read with
`schedule:missing-days(N)`. A retry on the same UTC date preserves the gap; the next daily
sample can resume normal scoring. Unreadable or backwards timestamps record `?` and fail
the schedule check. Keep every day's line when assessing the whole soak window.

`--start` writes `day0.env`, `day0.firewall.json` and the start marker. Its own login count
uses the preceding 25 hours, so setup logins can make its rule-4 verdict fail: day 0 is the
baseline, not a soak day. Only `--start` writes the baseline; a cron read never does.
Every line carries `read=N`, its `soak.log` line number, because a read under 24 hours after
`--start` can share `day=0`. Read numbers identify records; recorded time determines daily
continuity. Each successful reading and its derived values are kept in `readN.env`, with
`sample_epoch` captured before SSH so the log timestamp and rate interval use the same clock.
On a rule-6 failure, `readN.firewall-baseline.json` and `readN.firewall-current.json` retain
both stateless listings beside that reading. An unavailable current listing is `?`.
These files contain local topology: keep them private. They and the logs use owner-only
permissions; neither firewall listings nor credentials appear in the daily summary.

The recorded readings are:

| Reading | Instrument and interpretation |
|---|---|
| Memory and swap | `/proc/meminfo` MemTotal, MemAvailable, SwapTotal and SwapFree, in KiB. Used memory is MemTotal minus MemAvailable. `mem_sampled_max_kib` is the maximum across sampled reads since day 0, retained across missing samples; it cannot measure peaks between reads. |
| Container resources | `podman stats --no-stream --format`, container name, memory usage/limit and CPU percent. |
| Chain size and growth | `du -sx -B1M` on the configured Monero/Tari directories resolved under `/data`, allocated MiB on that filesystem. Growth is the difference from the previous successful read when its recorded UTC date is the same or the preceding date and there is no recorded gap; MiB/day uses elapsed sample seconds. Day 0 has no rate. Missing readings, a failed SSH predecessor, or a skipped UTC date give `?` for both chains' growth and rate. With samples on days 0/1/3/4, day 3 records one missing day and unavailable growth/rate; day 4 resumes from day 3. Same-day retries cannot clear the gap. Negative growth remains visible. |
| Tari height | The local node's `GetTipInfo` through the dashboard's installed gRPC client. Remote/off Tari and unreadable readiness give `?`. |
| Useful mining | P2Pool local data-api 15-minute hashrate, cumulative shares found/failed and pool sidechain height; xmrig-proxy summary connected miners and accepted/rejected work counters. No worker identities are recorded. Proxy HTTP reads use the dashboard's bounded helper (1 MiB response cap, five-second timeout); oversized replies leave proxy readings `?`. |
| Privacy route | Egress presence/hash and Tor's cookie-authenticated bootstrap healthcheck. A successful check records 100%; incomplete progress is recorded when reported; unavailable progress is `?`. |

Every missing recorded value appears as `?` in the reading and summary. Missing daily
samples and failed SSH reads fail independently of rules 1–6; missing optional readings
do not gate the soak. `--self-test`
uses canned readings, pure instrument parsers and stubbed SSH to prove these contracts,
including clock-advanced missing-day recovery, failed SSH recovery, refusal to start with
a sync exemption and retention of mismatch evidence. Linux CI runs it through the
shell suite; the Shell workflow also runs it on `macos-latest` with system Bash 3.2
and Homebrew Bash in one job, keeping GNU utilities off PATH. The macOS job is
requested only when the probe, its libraries, the dashboard HTTP helper the
self-test loads or the workflow change (or on a push),
and an always-reporting check passes when it is skipped.

## Focused two-slot config-reset recovery

Run `--phase recovery`; the phase is not part of `--phase all`. It downloads the latest
published appliance image, verifies its `.sha256`, and gives a scratch copy the candidate's
test signing certificate, the harness SSH key and the `debug` variant stamp. It provisions
that release in slot A, installs the candidate into B with `os-update` and waits for B to commit itself, then runs
`config-reset -y` and wizard setup. The reset runs through `reset-config-probe.sh` with its
unmount retry off, so Compose shutdown must exit 0 on its first attempt. It records every
project container ID, including stopped instances, and requires each of them to be gone
before provisioning, after setup and after the extra reboots. The first readable census decides;
an engine that stays unreadable fails.

Monero and Tari chain sentinels, the machine identity and the Tor hidden-service keys must
survive. The dashboard must own the web ports, B must remain committed, and A must still
hold the previous release. Factory reset, archive restore and Set up again are not covered.
`selftest-recovery.sh` and `selftest-recovery-flows.sh` are the tier-1 controls, run by
`make test-os-selftest`.
