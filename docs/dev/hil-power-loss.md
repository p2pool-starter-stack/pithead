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
| `tests/os/hil/lib.sh` | The guard, outlet backends and checks it uses. |
| `tests/os/hil/power-loss.example.conf` | Config template. Copy it to a private file outside the repository. |
| `tests/os/selftest-hil-power-loss.sh` | Tier-1 selftest against a fake outlet and fake target. Runs in `make test-integration-selftest`. |

```sh
export HIL_ACK_TEST_HARDWARE=yes HIL_ALLOWLIST=/path/to/private/allowlist.txt
bash tests/os/hil/power-loss.sh update-cuts /path/to/private/appliance.conf
bash tests/os/hil/power-loss.sh mining-cut /path/to/private/appliance.conf
bash tests/os/hil/power-loss.sh rig-check /path/to/private/rig.conf
```

Exit 0 is a pass, 1 a failed check, 2 a refused run or a missing config value. Keep one config per
role (appliance and rig). Save the full output to an ignored private log.

## What each subcommand checks

- **`update-cuts`**: starts `HIL_UPDATE_CMD` on the target, polls `HIL_PROGRESS_CMD`
  (it prints `written total` bytes of the slot write) and cuts the outlet at each of
  `HIL_CUT_PERCENTS` (default 60, 85 and 99 percent). After each restore it waits for SSH and the
  dashboard URL, then requires `HIL_SLOT_CMD` (the template prints the booted root device) to print the same
  non-empty value as before the update: the old slot booted. A cut is made only while the update
  process is still running. No SSH, no dashboard or a different slot fails the run, and the run
  stops at the first failure.
- **`mining-cut`**: requires `HIL_MINING_CMD` to succeed, cuts power, and requires it to
  succeed again within `HIL_BOOT_TIMEOUT` with no human action. When `HIL_HEIGHT_CMD` is set
  (the appliance case) it prints the chain height and the height after recovery must not be lower.
- **`rig-check`**: runs `HIL_DOCTOR_CMD` (`pithead doctor --json`) on the rig and requires an
  `ok` HugePages-reserved check and no failing check, requires `HIL_MSR_CMD` to succeed, and
  compares `HIL_HASHRATE_CMD` with the recorded baseline for `HIL_RIG_MODEL` in
  `HIL_BASELINE_FILE` (`model hashrate [tolerance_pct]` per line; the optional column overrides
  `HIL_TOLERANCE_PCT`, default 10) within that tolerance.

The progress, MSR and hashrate commands in the template are unverified on real hardware. The
progress command reads the written-sector counter of the inactive slot's partition, which is
cumulative since boot, and assumes slot B is the target: set it for the booted slot. `HIL_MSR_CMD`
and `HIL_HASHRATE_CMD` ship as `false`, so a run fails until you supply an MSR probe that exits 0
only when the tuning is applied and a command that prints the hashrate. A baseline of 0 is refused.

## Safety

- The run refuses (exit 2), before it touches the outlet, unless all of these hold:
  `HIL_ACK_TEST_HARDWARE=yes` and `HIL_ALLOWLIST` come from the environment, not the config; the
  allowlist has a line `<target> <outlet key>` that matches both `HIL_TARGET` and the outlet
  (`host/channel` for `shelly`, a short hash of the off and on commands for `cmd`, or whatever an
  `outlet_<backend>_key` function prints for a custom backend, which is required; print it with
  `. tests/os/hil/lib.sh; hil_outlet_key` after setting the outlet variables); `HIL_SSH_OPTS` does
  not redirect the connection and `ssh -G` resolves the target to its own host name; and
  `HIL_CUT_PERCENTS` lists at least one integer. Never list a production host or its outlet.
- Put the hardware on an isolated network segment with test wallets and a test pool only.
- Outlet backends: `shelly` (Shelly Gen1 HTTP relay) and `cmd` (your own off and on commands).
  The outlet is an interface (`outlet_<backend>_off` and `_on`); add a backend as one pair of
  functions. The hardware choice is not fixed by the code.
- Once a cut starts, the script switches the outlet back on at exit, on interrupt and after any
  failure, retrying three times. If that fails it exits 2 with `OUTLET STILL OFF`: switch the
  outlet on by hand before anything else.
- The update runs as its own `ssh -tt` process, which the harness ends on every exit path,
  including an interrupt, so the remote update gets a hangup. A hangup is not a guarantee that
  the remote `rauc install` stops: after a run that reports "never reached", still check the slot
  state before the next run.
- The allowlist path and the acknowledgement are read from the environment and made read-only
  before the config is sourced, so the config cannot override them.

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
