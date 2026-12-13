# Hardware power-loss harness

KVM cannot prove what happens after a wall-power cut: a KVM `destroy` is a clean process
kill. This harness cuts power through a network-controlled outlet on real test hardware
and checks that the box returns without a person. It covers manual rows M8 and M10, and the
rig-role check of M11 ([#4354](https://github.com/p2pool-starter-stack/pithead/issues/4354)).
It is an operator-run script, not a CI tier: bench-ci has no hardware tier.

**Status.** The harness and its fake-backend selftest exist. No real hardware run has been
recorded, so the update power-cut, mining power-cut and rig-role proofs below are unproven
until an operator wires hardware and records a run.

## Files

| File | Role |
|---|---|
| `tests/os/hil/power-loss.sh` | Entry point with three subcommands: `update-cuts`, `mining-cut`, `rig-check`. |
| `tests/os/hil/lib.sh` | The guard, bounded probes, outlet backends and restore. |
| `tests/os/hil/subcommands.sh` | The three subcommands' checks. |
| `tests/os/hil/power-loss.example.conf` | Config template. Copy it to a private file outside the repository. |
| `tests/os/hil/fake-ssh.sh`, `fake-curl.sh`, `fake-outlet.sh` | The selftest's fake target, dashboard and outlet. |
| `tests/os/selftest-hil-power-loss.sh` | Tier-1 selftest: runs the real driver against fake `ssh`, `curl` and outlet executables on `PATH`. Runs in `make test-integration-selftest`. |

```sh
export HIL_ACK_TEST_HARDWARE=yes HIL_ALLOWLIST=/path/to/private/allowlist.txt
bash tests/os/hil/power-loss.sh update-cuts /path/to/private/appliance.conf
bash tests/os/hil/power-loss.sh mining-cut /path/to/private/appliance.conf
bash tests/os/hil/power-loss.sh rig-check /path/to/private/rig.conf
```

Exit 0 is a pass, 1 a failed check, 2 a refused run or a missing config value. Keep one config per
role (appliance and rig). Save the full output to an ignored private log.

## What each subcommand checks

Every probe runs over SSH under a deadline: a probe that hangs is killed, and an answer that
arrives after the deadline counts as no answer. A reboot is observed, never assumed: before each
cut the harness reads `/proc/sys/kernel/random/boot_id`, and after the outlet is back on it
requires a different boot id. A target that still answers with its old boot id never lost power,
and the run fails.

- **`update-cuts`**: reads the slot write counter (`HIL_PROGRESS_CMD` prints
  `<bytes written> <slot size>`), starts `HIL_UPDATE_CMD`, and measures progress as the bytes
  written since that first read. It cuts the outlet once progress reaches each of
  `HIL_CUT_PERCENTS` (default 60, 85 and 99 percent), and only if the observed value is below
  100 percent, at most `HIL_CUT_SLACK` points (default 5) past the cut point, and
  `HIL_WRITING_CMD` still reports the install running. The counter is read again right after
  that check, and the limits apply to that last reading, which is the percentage reported.
  Otherwise it makes no cut and fails. After
  each restore it requires a new boot, a dashboard answer, and `HIL_SLOT_CMD` (the template
  prints the booted root device) to print the same non-empty value as before the update: the old
  slot booted. The dashboard counts as up on any 2xx or 3xx answer, or 401 or 403 when login is
  enabled. The run stops at the first failure and prints the observed percentage for every cut.
- **`mining-cut`**: `HIL_ROLE` is `appliance` or `rig`. `HIL_MINING_CMD` must print a hashrate
  above 0 before the cut and again, after a new boot, within `HIL_BOOT_TIMEOUT`, with no human
  action. For `appliance`, `HIL_HEIGHT_CMD` is required and prints the chain height; the height
  after recovery must not be lower.
- **`rig-check`**: runs `HIL_DOCTOR_CMD` on the rig (the template runs `./pithead doctor --json` from `/data/pithead` with the Podman engine) and requires an
  `ok` HugePages-reserved check and no failing check. It also requires `HIL_MSR_CMD` to succeed,
  and `HIL_HASHRATE_CMD` to succeed and print a number. It compares that number with the recorded
  baseline for `HIL_RIG_MODEL` in `HIL_BASELINE_FILE` (`model hashrate [tolerance_pct]` per line;
  the optional column overrides `HIL_TOLERANCE_PCT`, default 10). A baseline of 0 is refused.

The template's commands are unverified on real hardware. The progress command reads the
written-sector counter of the slot that is not booted. The writing check reads RAUC's D-Bus
`Operation` property. The mining and hashrate commands read the RigForge miner's local summary
API. The doctor command follows the appliance phases' form in `tests/os/phases/reset.sh`. The height command reads monerod's `get_info` without RPC login: if the node requires a
login, use the authenticated form from `tests/os/phases/provision-power-cut.sh`. `HIL_MSR_CMD`
ships as `false`, so a rig check fails until you supply an MSR probe that exits 0 only when the
tuning is applied.

## Safety

- The run refuses (exit 2), before it touches the outlet, unless all of these hold:
  - `HIL_ACK_TEST_HARDWARE=yes` is set in the environment. It is checked before the config is read.
  - `HIL_ALLOWLIST` is set in the environment and names an allowlist file. The harness resolves
    it to an absolute path and makes that path read-only before it sources the config.
  - The config file argument is resolved to an absolute path, so a bare name never finds a file
    on `PATH`.
  - The config and the allowlist, and the directories that hold them, are owned by you or root
    and are not writable by group or others. The config is sourced as bash.
  - The allowlist has a line `<target> <outlet key>` that matches both `HIL_TARGET` and the
    outlet. The key is `host/channel` for `shelly`. For `cmd` it is a hash of the length-prefixed
    off and on commands, and both commands must be non-empty. A custom backend's key comes from
    its required `outlet_<backend>_key` function. To print the key, source
    `tests/os/hil/lib.sh` and the config, then run `hil_outlet_key`.
  - `HIL_SSH_OPTS` does not redirect the connection, and `ssh -G` resolves the target to its own
    host name with no proxy.
  - `HIL_CUT_PERCENTS` lists at least one integer, each from 1 to 99 with no leading zero; `HIL_CUT_SLACK` and `HIL_CUT_SECONDS` are whole numbers; the timeouts and `HIL_RESTORE_TRIES` are whole numbers of at least 1; `HIL_POLL_SLEEP` and `HIL_TOLERANCE_PCT` are numbers; and every value the subcommand needs is set.

  Never list a production host or its outlet.
- Put the hardware on an isolated network segment with test wallets and a test pool only.
- Outlet backends: `shelly` (Shelly Gen1 HTTP relay) and `cmd` (your own off and on commands).
  The outlet is an interface (`outlet_<backend>_off` and `_on`); add a backend as one pair of
  functions plus its key function; a backend missing its off or on function is refused before
  any cut. The hardware choice is not fixed by the code.
- Once a cut starts, the script switches the outlet back on at exit, on interrupt and after any
  failure. It tries `HIL_RESTORE_TRIES` times (default 3); each `cmd` outlet command is killed
  after `HIL_OUTLET_TIMEOUT` seconds (default 30). An INT or TERM that arrives during
  restoration is held until power is back on, then ends the run with exit 130 and no further cut.
  If every attempt fails it exits 2 with `OUTLET STILL OFF`: switch the outlet on by hand before
  anything else.
- The update runs as its own `ssh -tt` process. The harness ends that process on every exit path,
  including an interrupt and an unexpected abort (an EXIT trap is set when the update starts), so the remote update gets a hangup. A hangup does not guarantee that the
  remote `rauc install` stops: after a run that makes no cut, check the slot state before the
  next run.

## Reflash after a failed run

A brick fails the run and needs a person: write the current image to the box's boot media
(the same procedure as a fresh install), then restore the baseline config and re-run. Keep the
rig on a bundle you can rebuild from the release it ran.

## One-time per-board steps

Do these once per board, by hand, and record the board model and firmware version privately:

1. **Restore on AC Power Loss**: set it to Power On (firmware menus name it "Restore on AC
   Power Loss", "AC Back", "After Power Loss" or "Power State after G3"). Without it a cut
   leaves the board off and the run fails by design.
2. **Secure Boot**: turn it off unless the image is signed for the board's keys.
3. **Boot order**: internal disk first, the install media second (the M3 fall-through).
4. Confirm the firmware menu names you used, and write them next to the board record.
