# Operations & Maintenance

Command reference for `pithead`, the CLI that manages the stack. Run `./pithead help` for the same
list. The commands that only mean something on [the appliance image](appliance.md) are grouped
separately, [below](#appliance-only-commands).

## Command reference

| Command | Description |
|---|---|
| `./pithead setup` | First-time setup (interactive): dependency check, config, Tor provisioning, kernel optimization, and start. `--skip-optimize` skips kernel/GRUB tuning; `--skip-deps` skips the dependency check/install. |
| `./pithead apply` | Preview and apply `config.json` changes. Warns before disruptive ones and recreates only what changed. With nothing changed it starts no stopped service; it names the stopped ones and says to run `./pithead up`. `-y` / `--yes` skips the prompt. |
| `./pithead up` | Start the stack. |
| `./pithead down` | Stop the stack. |
| `./pithead restart [tor\|monerod]` | Restart the stack, or one container. `restart tor` rebuilds circuits when Tor clearnet egress is stuck (#424) — every Tor circuit drops and rebuilds, mining onions included, and a local monerod restarts once the host has seen tor report bootstrapped (it polls for up to five minutes, then fails and names `restart monerod` instead of re-dialling a dead Tor) so it re-dials its peers (#972, #4063). A bare `restart` re-dials monerod the same way after the whole stack restarts. `restart monerod` re-dials peers on its own when the node reports not synchronized after a Tor restart. See [Tor egress broken while mining works](#troubleshooting). |
| `./pithead upgrade` | Re-render the generated config, then **pull** (release bundle) or **rebuild** (source checkout) the images and restart. Run after downloading a newer bundle or a `git pull`. |
| `./pithead logs [service]` | Follow logs for all containers, or a single service (e.g. `logs p2pool`). |
| `./pithead status` | Show container status and health-check every expected service. Warns about anything down/unhealthy and exits non-zero if so (handy for cron/monitoring). Profile-aware, and treats a stopped `p2pool`/`xmrig-proxy` as intentional during a node-down failover or while the miner is held until the chains sync. |
| `./pithead test-alert` | Send one marked test message through every configured Telegram, webhook, and ntfy sink. Prints one result per sink without exposing URLs or tokens and exits non-zero if any configured sink fails. Healthchecks is reported as excluded because a ping would move the dead-man switch. |
| `./pithead doctor` | Read-only diagnostics: deps, Docker, AVX2, HugePages, RAM/disk, `.env`/onion state, and container status — plus runtime checks: the Tor container is actually running while the mining stack runs (a loud FAIL when it's down — the privacy backbone is dead), the Tor-egress firewall rules are actually installed (a reboot silently drops them while the containers auto-restart), something is listening on the stratum port (`p2pool.stratum_port`, default `3333`, and whether that port sits on a public IP), the dashboard app answers behind its container, a clearnet request through Tor's SOCKS succeeds (a failing Tor guard breaks Healthchecks/Telegram/XvB while mining still works — fix with `./pithead restart tor`, or set `tor.auto_heal: true` with a dashboard login and `dashboard.control.enabled: true` to automate it), a local monerod reports `synchronized` from its own RPC (a node stranded at 0 peers by a Tor restart keeps a green healthcheck while mining sits on a stale tip — fix with `./pithead restart monerod`, #972), and, on the appliance, Caddy has no wildcard or public-address dashboard listener and the served certificate covers every name Caddy answers on without expiring within 30 days (fix either with `./pithead apply`; an unreadable certificate file warns instead of failing, so a read hiccup can't reboot-loop the box). A paste-able health report. |
| `./pithead backup` | Save `config.json`, `.env`, `Caddyfile`, the Tor onion keys, and the dashboard's database (your hashrate history & settings) to a timestamped, passphrase-encrypted archive under `backups/` (checks free space first; stops a running stack, except caddy, for a clean copy, then restarts everything). If startup fails with unhealthy Tor and its circuit history has the saturated signature, backup discards only Tor's `state` file before retrying; onion keys remain. Other startup failures retain their original error and diagnostics. `--with-chains` also includes the blockchain data; `--no-encrypt` writes a plaintext `tar.gz`; `-y` / `--yes` skips the prompts (low free space and stopping the stack). |
| `./pithead restore <archive>` | Restore configuration, data, and validated generated secrets from an encrypted or plaintext backup; regenerate `.env`, `Caddyfile`, and the masked dashboard configuration from the configuration (asks before overwriting; fixes Tor key ownership). `-y` / `--yes` skips the prompt. |
| `./pithead reset-dashboard` | **DESTRUCTIVE**. Wipes and recreates the dashboard and P2Pool data. `-y` / `--yes` skips the prompt. |
| `./pithead rotate-secrets` | Regenerate the stack's internal credentials after a suspected leak: the local Monero RPC password, the stratum access-password (only when `p2pool.stratum_password` is `"auto"`), and the xmrig-proxy control-API token. Recreates the affected containers. `-y` / `--yes` skips the prompt. See [Rotating the internal secrets](#rotating-the-internal-secrets). |
| `./pithead onion-client-key` | Print the Tor client-auth line for the dashboard onion. This is the client *private* key, deliberately kept out of `status` — add it to your Tor client's `ClientOnionAuthDir`. With the config editor on, the dashboard header's **Show client key** button gets the same line without a shell, which is how an appliance operator gets it. See [Remote access over Tor](configuration.md#remote-access-over-tor-onion-service). |
| `./pithead rotate-dashboard-onion` | Mint a new dashboard onion address and client-auth keypair, retiring the old one. Run after a leaked address or key. |
| `./pithead control-run-pending` | Drain the dashboard's control-request spool once. Fired by the `pithead-control` systemd path unit; run it by hand only when debugging the control channel. See [Editing config from the dashboard](#editing-config-from-the-dashboard). |
| `./pithead egress-status` | Check the Tor-only egress firewall the way `doctor` does and write the verdict, with the host egress audit counters and the watchdog verdict (`clean`, `allowlisted`, `operator-choice`, `leaking` or `not-observed`), to `data/control/results/egress-status.json` for the dashboard. It never changes the firewall rules. Fired every two minutes by `pithead-egress.timer`; `up`, `apply` and `upgrade` install the timer, and `network.tor_egress_firewall: false` or `uninstall` removes it. The timer's service runs as root, so the check reads `nft` and `iptables` directly; run as a normal user (`doctor`) it uses `sudo -n`, and a refused `sudo` reads as verdict 3 (`unreadable`), never as `absent` (#4886). |
| `./pithead lan-guard-check` | Check the live LAN-only source rule. If it is missing, remove the node start marker and stop the nodes that publish LAN ports; if a stop cannot be verified, try restoring the rule on all three fixed node ports and keep reporting failure until the stop is verified. With the rule current, start the nodes this check stopped itself and any that crashed (at most three times in a row). Fired every two minutes by `pithead-lan.timer`; `up`, `apply` and `upgrade` install the timer while a LAN port is configured or still published by a node. Run `./pithead up` after fixing the firewall to restore access. |
| `./pithead render` | Regenerate every derived file (`.env`, the Caddyfile, service configs, host units) from `config.json` without touching containers. The appliance runs this every boot; run it by hand after replacing the program under an existing config. |
| `./pithead support-bundle` | Collect one `chmod 600` `support-bundle-<UTC timestamp>.zip` in the current directory for a bug report, the same zip the dashboard's **Support bundle** card downloads on a Docker host. The window is `--since TIME` and `--until TIME` (RFC 3339, for example `2026-11-15T10:00:00Z`; the end second is included whole; the end defaults to now, the start to 72 hours before it), or `--hours N` (default 72, clamped to 168); a start after the end, an unparsable time or an end in the future is refused and nothing is written. The zip holds `containers/<name>.log` for every container of the stack, stopped ones included, read in full with the engine's `logs --since --until` for the window (no 200-line limit); `logs/<unit>.log` from the host journal for `pithead-egress.service`, `pithead-egress.timer`, `pithead-lan-guard.service`, `pithead-lan-hold.service` and `pithead-lan.timer`; host facts, `doctor` in prose and JSON, a masked config, a redacted `.env`, the container list and `manifest.json`. Launch-line credentials, wallet addresses and the service onion are scrubbed from every container and journal file, as is any Monero address or onion written anywhere else in the text, the value on the appliance's generated dashboard login line and the setup wizard's one-time token. The same goes for the rest of the line after `NAME=`, when the name ends in an upper-case credential word such as `PASSWORD`, `TOKEN`, `KEY`, `USER` or `WALLET`; in a line of JSON, only the rest of that string is hidden. The manifest has the same fields and size policy as `recovery-bundle` below; a container engine that is stopped, or a system journal this user cannot read (including a user outside the `adm` and `systemd-journal` groups who sees only their own journal), does not fail the bundle: it is listed under `failures` with the reason and no unit file is written, and a unit that is not installed shows as `missing`. Docker's log driver keeps only what its rotation retains, so a window older than that is shorter than asked without a flag. On an appliance the verb collects the journal bundle `recovery-bundle` writes. Read-only, and nothing leaves the box — review it, then share it. |
| `./pithead recovery-bundle` | The appliance's journal-only twin of `support-bundle` ([#4038](https://github.com/p2pool-starter-stack/pithead/issues/4038)): no dashboard and no network egress — it reads the system journal, the host state and the local service endpoints over the window you ask for, passes every line through the same redactor, writes one `chmod 600` `support-bundle-<UTC timestamp>.zip` under `/data/pithead/support-bundles/` and prints its path. The window is `--since TIME` and `--until TIME` (RFC 3339, for example `2026-11-15T10:00:00Z`; the end second is included whole; the end defaults to now, the start to 72 hours before it), or the older `--hours N` (default 72, clamped to 168). A start after the end, an unparsable time or an end in the future is refused and nothing is written. The zip holds `journal/all.log` (the whole system journal for the window, every boot in it), `journal/kernel.log` (`journalctl -k` for each boot in the list, so the boot before a power loss is included when the journal holds it), `journal/boots.txt` (`journalctl --list-boots`), `containers/<name>.log` for every container `ps -a` lists, stopped ones included (read with the engine's `logs --since --until`, redacted like the journal; `tor.txt` is built from `containers/tor.log`), one `logs/<unit>.log` per Pithead service and timer and per quadlet-generated unit installed on the box (the list is read from the installed unit files when the bundle is collected), the host facts and `manifest.json`, plus the state snapshots listed under **Snapshots** below. The manifest lists every file with its window, size, state (`ok`, `empty` for a unit with no lines in the window, `missing` for a unit that is not installed and has no lines, `failed` when the disk could not hold the file's working copy, with the reason beside it, `journal_short` when the file has lines but the journal starts after the requested start; the window block carries the same fact for the whole bundle), the time range of the lines it kept (`kept_range`), the time ranges it dropped (`dropped_ranges`, one per cut), the routine lines it collapsed (`collapsed`) and truncation, every step that failed or timed out with its reason, the requested and the effective window, the oldest retained journal entry, the journald disk usage and settings, the Pithead version and the collection time. A start older than the oldest retained entry is clamped to it. **Snapshots** (#4128): `doctor.json` (`doctor --json`); `status/monerod.json`, `status/tari.json` and `status/p2pool.json`, each with height, peer count and a sync flag, or `reachable: false` and the reason when the service cannot answer (monerod answers `get_info` with the `.env` login, Tari answers its base node gRPC `GetTipInfo` and `GetNetworkStatus`, and P2Pool is read from its data-api files, so its sync flag is derived: every readable file under ten minutes old and a known sidechain height; a node that is remote is skipped and the manifest says so); `tor/control.txt` (bootstrap phase, version, entry guards and circuit state from the control port, authenticated with the cookie, which is read in memory and never written, with onion-service and SOCKS isolation fields dropped) and `tor/state-guards.txt` (only the `TorVersion`, `LastWritten` and `Guard` lines of the Tor state file, so no key can pass); `network/` (`networkctl status`, `ip addr`, `ip route`, `resolvectl status` and the `nft` ruleset with every IPv4 and IPv6 address redacted); `time/` (`timedatectl status` and the time-sync units); `containers/ps-a.txt` (state, exit code and image of every container) and `containers/images.txt` (image digests); `rauc.txt`, `rauc-detailed.txt` and `boot-slot.txt` (the kernel command line, which names the booted slot); `coredumps.txt` (`coredumpctl list`, metadata only, or "not installed"); `caddy/access.log` (the window's lines from the current and rotated generations, with every header but a short safe list (user agent, content type and length, accept, host, forwarded-for) replaced, every URL query replaced and every long path segment masked); `support-dir/` (every file under `/data/pithead/support/`, redacted); `state-markers.txt` (a bounded listing of `/data/pithead`, with the contents of marker files of 256 bytes or less whose names and contents do not look like a secret, URL or token); and `dashboard-history.jsonl` (every row in the window of the history, event, share, block, raffle, XvB, network, disk, worker, ping-failure and control-audit tables, with no row cap; payout rows are left out; a missing database or table is a manifest entry). **Time limits:** every capture runs under `timeout` (the host facts and unit-list reads under 15 seconds), 20 seconds for a snapshot (`PITHEAD_SUPPORT_SNAP_TIMEOUT`), 90 for doctor, 300 for a journal step, and the whole collection under 1500 seconds (`PITHEAD_SUPPORT_TOTAL_TIMEOUT`); a step that times out, fails, is skipped because the total ran out or is not installed is listed in `manifest.json` `failures` with its name, status, reason and elapsed seconds, the manifest states the limits in `limits`, and the bundle is still produced. **Size policy:** routine Podman lines in the journal (healthy health checks, container inspect and `_ping` API requests, and exec events on the dashboard container that exited cleanly) are collapsed to one count line per hour and every other line stays. The appliance writes Podman events to a file rather than the journal, so the bundle collects them separately: `podman-events/health.log` holds the window's non-healthy `health_status` events from `podman events`, redacted like the other files, with healthy events dropped; the event file lives under `/run`, so events from before the last reboot are missing, rotation drops the older half of the file, and an empty file is not proof that no check failed; read the full stream on the box with `podman events` ([below](#appliance-podman-events)). A file over its 16 MiB budget splits the budget equally between its boots and keeps the oldest quarter and the newest three quarters of each boot's share, with a marker line inside the file saying how many lines and bytes were dropped and from which time to which (the newest hour of the last boot is kept even when it overshoots its share, up to twice the share); the files together are held to 64 MiB uncompressed by shrinking the largest first, and the manifest records every cut. Nothing is refused for size. Journald keeps up to 400 MiB (`SystemMaxUse`), enough for the 168 hours the dashboard offers at the log volume of about 2 MiB per hour the issue reports for a loaded test box (the 200 MiB cap held about 102 hours there; not re-measured when the cap was raised); a window older than the retained journal is flagged in the manifest rather than failing. It is the console recipe for a box that failed boot gating, where the machine stays up for diagnosis and the console advisory names this command (`/opt/pithead/pithead recovery-bundle`) beside the journal. Run it on tty1 or the serial console as root; the path it prints is the archive to copy off. Refuses where no journal exists: there, use `support-bundle`. Review the archive, then attach it to a bug report as the card's steps describe; a box whose dashboard answers collects the same artifact from the browser instead — the **Export logs** card in [Dashboard › Backup view](dashboard.md#backup-view), which works with or without the dashboard control channel. |
| `./pithead config-reset` | **DESTRUCTIVE**. Clear the configuration and reopen the setup wizard, keeping every data directory — chains, wallets, Tor onion keys and dashboard history all stay, so reconfiguring costs no resync. Type-to-confirm unless `-y` / `--yes`. If Compose shutdown fails, print its error and warn that containers may still be running, then continue the wipe (exit 0 on completion). The Tor-only egress rules come off only when the container engine shows no stack container still active; otherwise they stay, with a warning, until `./pithead down` stops the stack. |
| `./pithead uninstall` | **DESTRUCTIVE**. The clean exit: removes everything pithead put on this host, including the egress firewall rules with their `pithead-egress.service` boot unit and `pithead-egress.timer` check, the LAN-only source rule and its `pithead-lan.timer` check, and deletes NO data, on any flag. One exception: while the container engine shows a stack container still active, or cannot be asked, the egress firewall rules stay for the current boot, with a warning; run `./pithead down` before rebooting, because their boot unit is already gone. Prints the three-column inventory below, resolved for this box, and the exact command to delete the rest. Refuses in a `pithead-vX.Y.Z` directory that `current` does not point at, because every version directory drives the same live stack: run it in the live directory, and delete an old version directory by hand. Type-to-confirm unless `-y` / `--yes`. |
| `./pithead version` | Print the installed stack version on one line (also `-V` / `--version`). Offline; no update check. `doctor` repeats it in its header. |
| `./pithead help` | Show all commands. |

Service names for `logs` match the containers: `p2pool`, `xmrig-proxy`, `tor`, `dashboard`,
`docker-proxy`, `docker-control`, and `caddy` always; `monerod` only with `monero.mode: local`,
`tari` only with `tari.mode: local`, and `wallet-rpc` / `tari-wallet` only when the matching
`view_key` turns payout confirmation on. A service that isn't running has no logs to follow.

On the appliance dashboard, **Advanced → Service diagnostics → Run health check** runs the same
read-only `doctor` report once and groups its existing checks under each service and the machine.
Open **Recent log** under a service to fetch its last 200 redacted lines on demand. A dashboard
wait limit means the request may still be queued or running on the host; it does not by itself
show that the control runner is stuck. The `wallet-rpc` and `tari-wallet` checks still appear,
but their logs stay in the owner-only support bundle because their ordinary output can carry
wallet material the browser log redactor cannot safely recognize.

Each service card with a **Restart** button (`tor`, `monerod`, `wallet-rpc`, `tari`, `tari-wallet`,
`p2pool`, `xmrig-proxy`) restarts only that service after a confirmation that names what else is
interrupted. The host refuses while another pithead operation holds the lock, while the LAN-only
source rule is not in place, and within 120 seconds of the last restart of the same service; see
[Restart a service](dashboard.md#restart-a-service).

### Appliance-only commands

These exist on every install but only do something on [the appliance image](appliance.md), where the
boot path drives most of them for you:

| Command | Description |
|---|---|
| `./pithead os-update BUNDLE` | Install an OS update bundle into the spare A/B slot (`rauc install`). Refuses a bundle older than the running OS — a signed downgrade re-opens fixed holes — and refuses one below the `/data` migration floor outright. `--allow-downgrade` overrides the first, never the second. A bundle that declares `data_migration` is refused when a local Tari node's data volume lacks free space of `data.mdb`'s size plus 5 GiB, the room its migration needs for the compacted copy; the refusal names the volume, the size needed and the size free, the same check `upgrade` makes (#2645). A floor above the running OS is a migrating update that fell back before its migration ran, not migrated data: the next boot of a fixed slot restores the floor, and the refusal says so and names the open route (the floor version or newer) rather than a reset. On a debug build (SSH baked in) installing a non-debug bundle, it warns first: that install removes the SSH channel you're driving it over. `-y` / `--yes` skips the prompt, except across a debug/release variant change in either direction or for a bundle with no variant stamp: there it refuses, and you answer the prompt at the machine. On success it says the update is written to the spare slot, that this machine keeps running the current version until it reboots, that the reboot boots the new slot and commits it only if the stack comes up healthy (otherwise the next boot falls back), and the exact reboot command. `--reboot` reboots to finish the update once installed — it asks first unless `-y` is also given. |
| `./pithead factory-reset` | **DESTRUCTIVE**, appliance only. Erase the whole data partition back to a blank machine — chains, wallets, Tor keys and settings all go — then reboot into the setup wizard. The resync that follows costs days, so reach for `config-reset` first. Type-to-confirm unless `-y`. |
| `./pithead firstboot-wizard` | Browser-first setup for an unconfigured install: serves a token-gated form on `http://<this-host>/`, validates the answers host-side, then runs setup. A pre-seeded `config.json` skips the form; `--cli` runs the terminal wizard instead. The one-time token prints to the console. Five wrong tries from one network peer start a 60-second cooldown for that peer; retry the same token afterwards. |
| `./pithead load-images` | Load the baked container-image archives from `/opt/pithead/images` into the engine when their content changed since the last load. The boot path runs this every boot, so a reinstall or update that ships new images converges with no wizard involvement. |
| `./pithead local-miner` | Converge this machine's RigForge worker to what the machine is: on a coordinator it follows `local_miner.enabled` (RigForge setup in appliance mode when on, the miner stopped when off); on a rig it follows `rig.json`. Run every boot; a no-op outside the appliance. |
| `./pithead render-quadlet` | Render Podman Quadlet units from a rendered `.env`. Defaults to `--env .env` and `--out ./quadlet`. Upstream image references come from the `docker-compose.yml` service pins, so a compose bump reaches the units with no renderer or fixture edit. The `os/quadlet/` fixtures pin its output byte for byte. Appliance boot remains Compose-managed. |

For stack-owned Quadlet images, nonempty `PITHEAD_REGISTRY` and `STACK_VERSION`
values in the input file take precedence independently. Missing or empty values
use the process build provenance computed by the CLI. The shared provenance
contract honors a nonempty process `PITHEAD_REGISTRY` override, otherwise using
the default registry. It computes `STACK_VERSION` as `dev` for a source checkout,
`v<VERSION>` for a release bundle, or `dev` when `VERSION` is absent or empty;
an inherited process `STACK_VERSION` does not override that computation.
The normal environment renderer keeps these build values out of `.env`.
Direct callers of `render_quadlet_units` must initialize build provenance or
supply both values in the input file; unresolved values are refused before
creating output. Upstream image references — the Tari node and console wallet, Caddy, and the two
socket proxies — are not repeated in the renderer: they are read from the `docker-compose.yml`
pins at render time, so a compose bump reaches the units with no renderer or fixture edit. The
compose file is chosen, in precedence order, by a `QUADLET_COMPOSE_FILE` value in the input file,
a process `QUADLET_COMPOSE_FILE`, or `docker-compose.yml` in the working directory. A missing file
or missing service pin is refused before creating output.

#### Appliance Podman events

The appliance writes Podman events to a file (`events_logger = "file"`) instead of the journal, so
routine health checks do not fill it (#4884). To see health-check events, run as root:

```bash
podman events --stream=false --since 24h --filter event=health_status
```

The event file is under `/run` and Podman rotates it, so events do not survive a reboot and old ones
are dropped. The shipped cap is 128 MiB (`events_logfile_max_size`), and rotation drops the older
half, so at the measured 1.76 MB per hour of health events the file keeps at least 24 hours even
just after a rotation. `podman inspect <container>` shows the current health state and its recent check log.

### With a node running elsewhere

`monero.mode: remote` and `tari.mode: remote` leave that node's container out of the stack, and the
commands above follow suit:

- `logs` and `restart` have nothing to address for that node — its chain runs on the other host, so
  read its logs there.
- `doctor` drops it from every check it owns: its data directory leaves the disk budget, its inbound
  onion reports "not needed" rather than missing, and the Monero sync check skips when there is no
  local `monerod` to ask.
- `status` is profile-aware, so a container that mode turned off is not reported as down.
- Switching a node between local and remote takes effect on `./pithead apply`. Going remote stops and
  removes that node's container first, so the switch can't leave the old one running against a config
  that no longer points at it. Going local mints the inbound onion that mode never provisioned.

### Chaining commands

Run several commands in one invocation — each step in order, left to right:

```bash
./pithead apply upgrade      # apply config changes, then upgrade
./pithead upgrade status     # upgrade, then health-check the result
```

Chainable commands: `apply`, `up`, `down`, `restart`, `upgrade`, `status`, `doctor`, `backup`.
The whole chain is validated before anything runs; a nonsense chain is rejected with nothing
executed. Rejected: a command that isn't chainable (`setup`, `logs`, `restore`,
`reset-dashboard`, and the info commands run alone), a duplicated command, more than one of
`up`/`down`/`restart` in the same chain (`up down` contradicts itself), and `down` anywhere but
last (the steps after it would act on a stopped stack).

A chain fails fast: the first step that exits non-zero stops it, pithead reports which step
failed and what did and didn't run, and the failing step's exit code becomes the chain's.
Flags don't chain — `apply -y upgrade` is a single `apply` invocation (and `apply` rejects the
stray argument), so run flagged commands separately.

### Two commands at once

Commands that change the stack take a lock, so a second one waits instead of running alongside
the first. `uninstall` joins that window before its first destructive step. Without it a
`backup` — which stops the stack to take a consistent archive — could remove a container out from
under a `setup` or an `apply` that was still using it.

The waiting command says what it is waiting for:

```
[WARNING] Another pithead operation is in progress (pid=4821 verb=backup since=2026-08-24T14:42:32Z) — waiting up to 300s for it to finish.
```

It then runs as soon as the first command finishes. If the wait runs out it stops without
changing anything, and you can re-run it once the other command is done. Set
`PITHEAD_LOCK_TIMEOUT` (seconds) to wait longer or give up sooner.

It only names a command it can show is still running. Where it cannot — the line was left behind
by a command that was killed, or the lock is held by something that is not pithead at all — it
says `holder unrecorded` in place of the name rather than reporting one that may have gone. The
wait is the same either way: it is the lock that decides it, never the line.

The lock covers the parts of a command that change things, not the whole command. A `backup`
takes it after its prompts, so a passphrase you have not typed yet holds nothing up, and the
first-boot wizard holds it only while it deploys. `os-update` takes it just before it writes the
spare slot, so a confirmation it is still waiting on holds nothing up either, and
`rotate-secrets` takes it after its own confirmation and before it writes the copies of your old
secrets, so a rotation that ends up waiting has not yet changed a credential. A one-click
upgrade from the dashboard takes it before it writes over the install, so one that arrives while
another command is running comes back refused with nothing changed, instead of overwriting the
install underneath it. Read-only commands — `status`, `doctor` and `logs` among them — never take
it and never wait.

`apply` holds the lock while it reads and renders the configuration, releases it for
confirmation, then checks the configuration and live `.env` again after reacquiring it.
If either changed, it discards the staged render and stops before publishing it or
changing services. Re-run `./pithead apply` to review the current changes and confirm
any payout-wallet redirect again. `apply -y` also rejects a stale render.

The dashboard takes the same lock for each container start or stop it sends through its control
proxy. This keeps the sync gate, node-down failover, clearnet-to-Tor transition and Tor self-heal
from changing a container while a CLI mutation is recreating the stack. The dashboard receives a
read-only bind mount of the same inode: it can hold the advisory lock, but it cannot alter the
holder record. Each start or stop waits at most 30 seconds for the lock. If a CLI command still
holds it then, the dashboard sends nothing for that request and logs `pithead lock still held after
30s`. The sync gate, node-down failover and the clearnet-to-Tor transition try again on their next
cycle. The Tor, P2Pool and monerod self-heals count a restart whose stop was never sent as not
attempted: it uses no attempt, daily restart or cooldown, and they try again on a later cycle. When
the monerod restart that follows a Tor restart is not sent, the monerod watchdog restarts monerod
instead if it stays peerless after the Tor start. Once a self-heal has stopped Tor, monerod or
P2Pool, a start the lock still holds up after 30 seconds is handed to a background task that sends
it as soon as the lock is free, so a CLI command that takes the lock between the stop and the start
cannot leave the container stopped. Until that start is sent, further starts of the same container
return at once without waiting. While the CLI holds the lock, a dashboard cycle can still pause for
30 seconds per pending request, but it does not stall for the whole `apply`, upgrade or backup.

The control proxy is a separate `docker-control` socket proxy. Its only write calls are
`POST /containers/<id>/start` and `POST /containers/<id>/stop`; it also answers the proxy's read-only defaults such as `/_ping`, which its
healthcheck uses. Both proxies refuse Podman's own `/libpod/…` paths: their rules ship with Pithead
(`build/socket-proxy/haproxy.cfg.template`) and replace the image's. The read-only `docker-proxy` the
dashboard uses for stats and logs accepts no POST at all. The dashboard stops containers rather
than pausing them: a stopped container closes its published port, so miners disconnect cleanly and
fail over to their backup pools, while a paused one leaves the port open and they stall.

The lock covers one stack, not one directory. A bundle install keeps each release in its own
`pithead-vX.Y.Z` directory beside the one before it (see [The deploy-box
layout](#the-deploy-box-layout)), and every one of those directories drives the same containers
and the same data — including the fresh directory a one-click upgrade creates and runs from. They
share a single `.pithead.lock` in the directory that holds them all. A plain `pithead/` checkout
has no siblings and keeps its lock in the checkout. `PITHEAD_LOCK_FILE` overrides the path.

The lock belongs to the running process rather than to the file: if a command or dashboard request
ends, the lock is released with it. A leftover `.pithead.lock` after a crash is an ordinary file,
not a stale lock, and there is nothing to clean up by hand. Do not delete or replace it while the
stack is running: the CLI and dashboard must keep locking the same inode. The line inside it can
outlive the command that wrote it, which is why the next command checks it before quoting it back
to you. Where the file cannot be opened at all — a directory only root can write, a read-only
mount — pithead says so and runs anyway rather than refusing every command that changes the stack.
Dashboard container control instead fails closed if its read-only lock mount cannot be opened.
A compromised dashboard can hold the lock and make a CLI mutation time out, so the lock protects
operation ordering rather than availability.

### Tab completion

`pithead-completion.bash` (in the repo root and the release bundle) completes subcommands for
`./pithead <TAB>`, service names for `./pithead logs <TAB>`, and `tor` or `monerod` for
`./pithead restart <TAB>`.

bash — add to `~/.bashrc`:

```bash
source /path/to/pithead/pithead-completion.bash
```

zsh — add to `~/.zshrc` (`bashcompinit` needs `compinit` loaded first):

```zsh
autoload -U +X compinit && compinit
autoload -U +X bashcompinit && bashcompinit
source /path/to/pithead/pithead-completion.bash
```

Service-name completion reads `docker-compose.yml` next to the `pithead` you're completing, so
it works from any checkout or bundle directory.

---

## Day-to-day

**Check status and watch logs:**

```bash
./pithead status
./pithead logs                 # everything
./pithead logs p2pool          # one service
```

`status` prints the usual compose table, then a per-service health check: a green ✓ for each
running (and healthy) service, and a ⚠/✗ for anything unhealthy, restarting, stopped, or missing.
It compares two container-engine snapshots three seconds apart. An explicit `restarting` state
fails without requiring a metadata change, including while Docker is backing off with an unchanged
restart count and start time; an increased restart count or changed start time catches loops between
point-in-time Podman or Docker reads. An old, unchanged restart count on a running service is history
and does not fail the check.
A miner deliberately created/exited/stopped by the sync gate or node failover is the sole stopped
exception during normal operation. A pending appliance data migration also withholds its chain
services until the slot commits. Restarting or unhealthy services always make `status` exit non-zero;
`doctor` applies the same observed-restart check to every Compose service, including Caddy.
The appliance boot health gate runs both commands with the internal `PITHEAD_BOOT_GATE=1`, which
skips the three-second restart window so its 10-second poll keeps the 2.0.0 pace. Like 2.0.0, the
gate does not look for restart loops between reads; do not set the variable in a shell.
Every container carries its own healthcheck — including the dashboard, Caddy, xmrig-proxy and the
two Docker-socket proxies — so a ✓ usually means the service answered its probe, not merely that a
process exists. xmrig-proxy is the one exception: its healthcheck script ships in the same image
the control API runs in, and if a running image ever predates its own healthcheck script (an
appliance whose compose was rendered ahead of its pinned images), the check reports ✓ without ever
dialing the API — a caveat, not a bug, since it only trades a permanent false ✗ for a rare false ✓
on a release you're already about to update past. A service whose check hasn't passed yet shows as
starting, which is normal for a minute after a start or upgrade. The Monero payout wallet stays
healthy while it scans, on its first run and while it catches up after each restart, but only
while its scan marker is less than 24 hours old; the marker is cleared once the wallet reaches
monerod's tip. After that, a silent wallet is unhealthy; `PAYOUT_SCAN_GRACE_SEC` defaults to 86400
seconds in the wallet-rpc environment. The Tari payout wallet probes gRPC `GetVersion` instead of
process liveness. Its first-scan marker survives restarts and allows at most 24 hours of silent
gRPC (`PAYOUT_SCAN_GRACE_SEC`, default 86400 seconds); a successful probe clears the marker, so
later silence is unhealthy. This container grace never hides dashboard wallet reachability.
It exits non-zero when something needs attention, so you can wire it into a cron/monitoring check.
A stopped `p2pool`/`xmrig-proxy` is reported as intentional, not an error: the dashboard stops it
either to fail workers over a node-down outage or while the miner is held until the required chains
finish their initial sync. While the dashboard's global sync gate (`/api/state.syncing`) is on,
`status` reads `/api/state` and prints each chain's progress inline — a line per chain with the
percent and the number of blocks left, so you don't have to open the dashboard to see how far off
release is. A Tari row is never listed while `TARI_REQUIRED=false`, and neither is a remote Monero
node refused because its address is not a private IP address: it is not read and does not hold the
miner. No ETA is shown: block rate isn't sampled, so the blocks-remaining count is the honest figure. The lines are skipped when the
gate is off, or when the dashboard app isn't answering yet. When the gate is off and a miner is
stopped anyway, the reason reads "the dashboard reports no chain sync in progress — check the
dashboard and the container logs" instead of claiming a sync hold.

**Start / stop / restart:**

```bash
./pithead up
./pithead down
./pithead restart
```

**Change a setting:** edit `config.json`, then run `./pithead apply`. See
[Configuration › Changing settings later](configuration.md#changing-settings-later).

**Preview without applying:** `./pithead apply --dry-run` prints the change rows and stops —
nothing is written or recreated. `--porcelain` makes the output machine-readable
(`FLAG<TAB>KEY<TAB>MESSAGE` per row); the dashboard control runner uses exactly this.

**Changing the payout wallet:** `apply` asks you to type the last 8 characters of the new address
(a bare `y` is not enough for the one change that redirects every future reward; `apply -y` skips
the prompt for automation). Changing both the Monero and Tari addresses in one `apply` prompts
once per address. Cancelling keeps the live environment and Tari wallet secret file unchanged;
unpublished staged files are removed. After confirmation, apply checks that the configuration
and live environment still match the preview, then publishes under the mutation lock.
If either changed while waiting, re-run `apply` to review the current changes.
If sidecar publication fails, apply restores the previous environment; a failed restoration
reports the saved environment file to use for recovery.
The dashboard also watches the wallet p2pool actually mines to: any
change raises a `wallet_changed` [Telegram alert](telegram.md) and a 72-hour top-bar banner —
including a change you made yourself. Treat that pair as confirmation; if you didn't change it,
your rewards are being redirected — check `config.json` and re-apply the correct address.

**Reboot resilience:** every service runs with `restart: unless-stopped`, so the stack restarts
after a reboot or power loss, provided the Docker daemon starts at boot. Ubuntu's packaged Docker
enables this by default; a custom/rootless install (or `setup --skip-deps`) may leave it disabled.
`./pithead doctor` checks this and warns if Docker isn't boot-enabled. Fix it with
`sudo systemctl enable --now docker`.

The Tor-egress firewall lives in the kernel, so a reboot clears it while the containers restart.
`up`, `apply` and `upgrade` install `pithead-egress.service`, which Docker's own start requires and
waits for: it puts the rules back into `DOCKER-USER` before any container starts. If it fails,
Docker does not start, and stopping or restarting the unit by hand stops or restarts Docker too. `doctor` warns
when the rules are live but the unit is not enabled, and FAILs when the rules are missing. The
dashboard learns the same state from `pithead-egress.timer`, which runs `pithead egress-status`
every two minutes, and alerts when the rules go missing while the stack runs. Each boot unit
records the checkout that installed it in a `# pithead-owner=` line; `uninstall` and a firewall
opt-out keep a unit whose owner is another checkout that still exists, and log that they did. If
the owner cannot be checked, the unit stays: `uninstall` stops before it deletes `.env`, and an
opt-out fails with a warning.
A superseded version directory kept for rollback counts as an existing checkout. To take the units
over, run `PITHEAD_STEAL_CONTROL_UNITS=1 ./pithead up` from the current directory with the
protection on. The variable also moves the timers that check the rules, without which `up` stops
when another checkout owns the LAN check; an `apply` with no configuration change does not rewrite
boot units. After that, an opt-out or `uninstall` there removes them. A unit with no owner line,
such as one installed by an earlier release, is removed. See
[Privacy › Enforced fail-closed](privacy.md#enforced-fail-closed-not-just-configured-270).

---

## Editing config from the dashboard

With `dashboard.control.enabled: true` (default off; needs a `dashboard.auth.password`), the
dashboard gains a [Configuration view](dashboard.md#configuration-view) that stages config changes
for a host-side runner. `apply` (and `setup`/`upgrade`) install two systemd units when the flag is
on, and remove them when it is off:

- `pithead-control.path` — watches `./data/control/requests/` for request files.
- `pithead-control.service` — a root oneshot running `pithead control-run-pending` from the
  install directory. Fixed command, no parameters from the container. It retries on failure
  (`Restart=on-failure`, 15s) with systemd's own start-limit disabled, so a request that lands
  while the stack momentarily isn't fully set up — recovering from a setup fault, mid-apply — gets
  picked up once it is, instead of leaving the runner wedged until a reboot (#2219). A stack that
  never finishes setup keeps retrying every 15s rather than wedging — check `./pithead doctor` or
  `systemctl status pithead-control.service` if requests never seem to land.

The unit names are global to the host, so removal is ownership-checked: a checkout with the flag
off only removes units whose `ExecStart` points at itself, comparing physical paths so the
`current` symlink and the versioned directory it targets count as the same checkout. A path unit left
without its service is removed unless it watches another checkout's requests. Another
checkout on the same box (an e2e harness, a bundle smoke test) therefore cannot delete the live
stack's runner and strand its queued requests. That physical-path comparison also decides whether
`apply` needs to touch the runner at all: an `apply` whose config did not change re-provisions
only when the installed units genuinely differ (a stale checkout path, a container-engine change,
a missing hardening field) — never on a routine, unchanged apply, however the checkout was reached
(`current` symlink or its versioned directory).

When re-provisioning is needed, `apply` holds the shared mutation lock while it stops
`pithead-control.path`, waits up to 30 seconds for a request the runner has already claimed to
write its result, rewrites the units and enables the path unit again. The runner itself never
takes the lock, so a request that changes nothing on the stack (a preview, a diagnostic) is never
delayed by a `pithead` command running in a shell, and never delays one. A request that changes
the stack (a commit, a lifecycle verb, an upgrade) takes the lock inside its own handler like any
shell command. If one is in flight when `apply` re-provisions, it is waiting for the lock `apply`
holds, so the 30-second wait runs out, `apply` finishes, and the request then runs. None of these
calls stops a runner that is working a request: on systemd 255 the running service finishes and
writes its result. Only [`uninstall`](#what-uninstall-removes) stops one, after the same 30 seconds.
A request still sitting in `requests/` is
untouched, and `pithead-control.path` fires for it as soon as the path unit is enabled again.
A first install, and the `pithead render` that runs on every appliance boot, have no runner to
drain and take no lock.

Installation is ownership-checked the same way: when the units already name a different install
that still exists on disk, `apply` refuses to overwrite them and names the owning directory — a
sibling checkout turning the flag on can no longer repoint the live stack's runner at itself,
which would leave the live dashboard's requests sitting unread with no error on either side.
Units whose install directory is gone are adopted, a unit this tool did not write is left
untouched, and a successful one-click upgrade takes the units over as part of moving `current`
(the previous version's directory stays on disk as the rollback, so the upgrade is the one
takeover that must not be refused). For the remaining deliberate cases — migrating an install by
hand, or repairing after a failed upgrade — setting `PITHEAD_STEAL_CONTROL_UNITS=1` forces the
takeover.

The runner dispatches a fixed set of actions and rejects everything else: `apply --dry-run
--porcelain` (preview), `apply -y` (commit), a release upgrade — the dashboard's
[Upgrade button](dashboard.md#upgrading-from-the-dashboard), for which the runner re-derives the
target from the GitHub release API itself and refuses any other version — the two worker actions
(`worker-apply`, `worker-upgrade`), which forward a config change or an upgrade to a rig's own
control API rather than touching this host, and the `restart` / `apply` lifecycle pair. An
unrecognized action is rejected and audited, never run.

The spool lives under `./data/control/`: `requests/` (the only directory the dashboard container
can write), `staged/` (host-only), and `results/` + `audit/` + `masked/` (container read-only).
`masked/config.json` is a host-rendered copy of the config with every set secret replaced by a
sentinel ([#440](https://github.com/p2pool-starter-stack/pithead/issues/440)); the Configuration
form prefills from it, and the raw `config.json` is never mounted into the container. It is
re-rendered on every `setup`/`apply`/`upgrade` and on every runner pass.
`audit/control.log` records one JSON line per handled request: timestamp, logged-in dashboard
user, action, outcome, and the names of the changed settings (never their values). A commit's
audit line is written before its result is published. The container cannot rewrite the log. The
writer trims it to its newest 2000 entries once it passes
512 KiB, so it never grows unbounded.

To disable the channel, set `dashboard.control.enabled: false` and run `./pithead apply`: the
units are disabled and removed, the routes disappear from the dashboard (404), and the spool
directory is left in place. To inspect or drain the queue by hand, run
`./pithead control-run-pending`. A commit keeps the previous config at `config.json.bak-control`;
a failed apply names it in the result. Before publishing changed configuration, `apply` records
a retry marker. If service configuration or container recreation fails, fix the reported error
and re-run `./pithead apply`: it regenerates service configuration and retries container recreation
even when the environment already matches. The marker and any pending sync-gate reset scope
remain until apply succeeds. The dashboard and CLI use the same recovery path. The commit checks
preview freshness and approval, publishes `config.json`, and runs its child `apply -y` under one
mutation lock. A preview made against an older configuration is rejected after the wait, as is a
commit that times out waiting for the lock; make a fresh preview before committing again.

---

## Watching for intruders

Caddy writes a JSON access log — one line per dashboard request, with timestamp, HTTP status,
method, path, and the authenticated user — to `./data/caddy-logs/access.log`
([#349](https://github.com/p2pool-starter-stack/pithead/issues/349)). It is always on. Caddy
redacts credential headers by default, so no password material lands in it, and Caddy's native
rolling caps it at 4 MiB per file, the current file plus two rolled ones (~12 MiB worst case).
The dashboard reads the active file and at most two timestamped `access-*.log` or
`access-*.log.gz` generations. Each plain-file tail and each gzip decompressed prefix is
capped at 4 MiB; compressed input is also capped at 4 MiB per generation. One summary
reads at most 12 MiB of JSON and 8 MiB of compressed input. Oversized files, missing or
corrupt generations, and Caddy retention can omit records from the last-24-hour count.
The dashboard's Configuration view surfaces these bounded records:
[recent accesses and a failed-login count](dashboard.md#access-log-and-recent-config-changes).

How to read it, given the dashboard is reachable over a Tor onion
([#343](https://github.com/p2pool-starter-stack/pithead/issues/343)): every request arrives via
the local Tor daemon, so there is **no source IP** to trace or block — the attack signal is the
rate and pattern of failures, not identity.

- **A burst of 401s** means someone who can already reach the dashboard — they have the onion
  address, and the client-auth key if `dashboard.onion.client_auth` is on (the default) — is
  guessing the password. Rotate it: set a new `dashboard.auth.password` in `config.json` and run
  `./pithead apply`. Check `control.log` for an `onion-client-key` entry you did not make: that is
  the one place a client key can be handed out while the stack is running.
- **Unexplained traffic on a client-auth-off onion** means the address itself has leaked (it is
  online-guessable in that mode). Rotate the address: `./pithead rotate-dashboard-onion` mints a
  fresh onion and client key; the old ones stop working immediately
  ([details](configuration.md#remote-access-over-tor-onion-service)).

Config tampering shows in the other log: `./data/control/audit/control.log` (above) names every
change staged through the dashboard and who committed it. A change you didn't make is the same
rotate-now signal. Secret rotation beyond the dashboard password is tracked in
[#378](https://github.com/p2pool-starter-stack/pithead/issues/378).

`control.log` only sees requests that went through the dashboard. The dashboard's own poll loop
additionally watches for three changes it did NOT make and appends them to the same audit trail
([#530](https://github.com/p2pool-starter-stack/pithead/issues/530), [#1551](https://github.com/p2pool-starter-stack/pithead/issues/1551),
[details](dashboard.md#catching-changes-made-outside-the-dashboard)): a `config.json` edit with no
matching commit (`host-edit`), a worker's control API reporting a change the dashboard never sent
(`rig-edit`), and a rig whose config revision moved with nothing recording the change at all
(`rig-drift`) — the hand-edit underneath RigForge that reports no change to notice. All three name
only what changed — settings, a worker, a revision, never a secret value — and all three are the
same rotate-now signal as an unexplained `control.log` entry.

Unlike `control.log`, which the writer trims to bound its size, the audit trail served by the
dashboard persists to its own database — mirrored `control.log` rows plus the three out-of-band
kinds above — so the Security panel's range presets, date fields and search look back further than
the log's own trimmed window. Because `rig-edit` and `rig-drift` both read off the unauthenticated
worker feed, they share one rate cap per worker ([#724](https://github.com/p2pool-starter-stack/pithead/issues/724)): a rig reporting a fresh
change_id, or a fresh revision, every poll can add only a bounded number of rows per hour between
them before the rest are dropped behind a single `rate-limited` marker. They share one budget
rather than holding one each, since two would double what that device can make permanent. That cap
bounds how many rows arrive and not how large each one is, so every audit row's own identifier is
length-capped and whitelisted where it is written ([#1561](https://github.com/p2pool-starter-stack/pithead/issues/1561)) — the one field the trail's
sanitizer used to skip, and the one a rig picks the input to. The parts a rig chooses are escaped
before that identifier is assembled ([#1566](https://github.com/p2pool-starter-stack/pithead/issues/1566)),
so no rig can land a row on another rig's identifier — which used to drop the second detection
rather than record it. Between these bounds, a rig holding one worker name is bounded in how many
rows it adds, how large each one is, and whose rows it can displace. The cap is
keyed on the name the device presents and a device chooses that freely, so how many names may hold
a live window at once is bounded as well ([#1695](https://github.com/p2pool-starter-stack/pithead/issues/1695)):
past that ceiling a name not already holding a window is refused, which is what stops a device
rotating names from drawing a fresh budget per name. A ceiling on names rather than one overall row
budget, because an overall budget would be spent on every other rig's behalf; a name that already
holds a window keeps it. It does NOT leave every established rig alone: holding a window means
having produced an out-of-band detection within the last hour, so a rig whose changes all go
through the dashboard holds none, and during a flood its first detection is refused and dropped.
Read the protection as "a name already being audited keeps its budget", and expect that residual.
It surfaces the same way the per-worker cap does, as one `rate-limited` marker for the episode
that names no rotated name. A genuine occasional rig change still records
normally; only a flood is capped, and the cap is visible — the marker names which detection tipped
it, and the dashboard logs a warning.

---

## Archiving the XvB winners feed

`scripts/watch/xvb-winners-archive.sh` saves a dated snapshot of the public XvB winners feed
(`https://xmrvsbeast.com/p2pool/winners_recent_full_pub.txt`) — the full round schedule with
per-round prize hashrates and qualifier counts — before the feed's ~45-day rolling window drops
the oldest rounds. The fetch runs inside the dashboard container, so it rides the stack's Tor
SOCKS like every other XvB call; the feed is public and carries no wallet. The stack must be
running.

This is optional. The reason to run it: the dashboard's XvB earnings estimate rests on a
measured delivery band — the fraction of the advertised prize that actually arrives on-chain,
measured once in the [XvB delivery study](research/xvb-delivery-study/README.md) (Jun–Aug 2026:
point 0.33, 95% CI 0.28–0.39). XvB can change its payout behaviour at any time, and the winners
feed is the raw material for re-running that measurement; without an archive, anything older
than ~45 days is gone.

Run it daily from cron on the deploy box, and give it an archive directory **outside** the
version directories:

```
10 0 * * * $HOME/mining/current/scripts/watch/xvb-winners-archive.sh $HOME/mining/xvb-winners-archive
```

Snapshots land there as `winners-YYYYMMDD.txt` (UTC date). The directory argument matters:
without it the script defaults to `xvb-winners-archive/` inside the stack directory, and the
deploy layout above rotates old version directories away on upgrade — taking any archive
inside them along. The explicit directory survives every upgrade. Each snapshot is ~90 KB,
so a daily archive grows about 3 MB a month.

---

## Updating the stack

The update path depends on how you installed (see [Getting Started](getting-started.md#2-get-the-code)).

**From the dashboard:** with `dashboard.control.enabled: true`, a release install can run this
whole sequence from the browser — see
[Dashboard › Upgrading from the dashboard](dashboard.md#upgrading-from-the-dashboard). The steps
below are what that button performs, and the only path for source checkouts.

**Release bundle (the default):** from the install directory, download the latest bundle and its
signature, check them against the `cosign.pub` already in the install directory, unpack over it,
then upgrade. A bundle that does not verify is never unpacked. `upgrade` **pulls** the new
published images:

```bash
d=$(mktemp -d)
base=https://github.com/p2pool-starter-stack/pithead/releases/latest/download
curl -fsSL --proto =https --proto-redir =https -o "$d/pithead.tar.gz" "$base/pithead.tar.gz"
curl -fsSL --proto =https --proto-redir =https -o "$d/pithead.tar.gz.sig" "$base/pithead.tar.gz.sig"
cosign verify-blob --key cosign.pub --signature "$d/pithead.tar.gz.sig" --insecure-ignore-tlog=true "$d/pithead.tar.gz" &&
    tar xzf "$d/pithead.tar.gz" --strip-components=1 &&
    ./pithead upgrade
```

**Source checkout:** pull the latest code, then upgrade. `upgrade` **rebuilds** the first-party
images locally and pulls only the pinned third-party images (Tari, Caddy, the socket proxies) that
are not on the host. After the build, it recreates any container whose image ID differs from its
Compose declaration and fails if the IDs still differ. `setup` and `up` fetch missing third-party
images the same way:

```bash
git pull
./pithead upgrade
```

Either way, `upgrade` re-renders the generated config (`.env`, the Caddyfile, and the Tari config) for
the new release *before* pulling/rebuilding, so a release that changes a config template or adds an
`.env` var takes effect, not just the new image. Data directories and `config.json` are untouched, so
blockchain sync and settings survive an upgrade.

An upgrade to a new Tari major version, such as 5.x to 6.x, migrates the node database on its first
start by writing a compacted copy beside the old one. Before it starts or recreates any container,
`upgrade` compares the major version of the existing `tari` container with the one the new release
starts. When the major goes up, `upgrade` checks free space on the volume that holds Tari's
`data.mdb` against the file's current size plus 5 GiB. That is a conservative bound, since the
compacted copy is smaller than the original. If there is less, `upgrade` stops, names the volume,
the size needed and the size free, and leaves the running containers as they were. Free space on
that volume, or move `tari.data_dir` to a larger one, and run `upgrade` again. If no `tari`
container exists (for example after `./pithead down`), `upgrade` cannot tell which version wrote
the database, so a shortfall is a warning instead.

That migration is one-way, takes hours on a synced node and must not be interrupted. An upgrade on
the [versioned layout](#the-deploy-box-layout) that cannot start the new stack or see it become
healthy normally restarts the previous release. It does not do that once a `tari` container of a
newer major has started, or when it cannot check whether one has, for example because Docker does not
answer: `upgrade` leaves the new stack as it is and says so. Do not stop or restart the stack while
`docker logs tari` shows the migration running. When it ends, fix what the upgrade reported and run
`./pithead upgrade` in the new version's directory. The older Tari cannot open the migrated database,
so do not go back to the previous release.

The Tari payout wallet has a one-way database change of its own, without a new major. If the failed
upgrade had already started a different wallet version, `upgrade` restarts the previous release but
leaves `tari-wallet` stopped, and says so. Mining and payouts go on; only the payout confirmation
pauses. Run `./pithead upgrade` again in the new version's directory to continue with the same
database, or clear the wallet volume as the message describes to stay on the previous release. The
wallet stays stopped after a second failed upgrade too: `.tari-wallet-db-image`, beside `current`, holds
the version that changed the database until an upgrade succeeds.

On a release install with the release public key on disk (`cosign.pub`, shipped in every signed
bundle), `upgrade` verifies each image's cosign signature before pulling and aborts on any failure.
There is nothing to install for this: the verifier runs as a digest-pinned container, so Docker —
already a prerequisite — is the only thing it needs. The first upgrade fetches that image once and
never mentions it again. See
[Releasing › Verifying a release](dev/releasing.md#verifying-a-release) for what is checked.

Verification fails closed. A bad signature, a stripped `pithead.tar.gz.sig`, or an image the bundle
does not pin by digest each abort the upgrade before anything is pulled, and the stack keeps running
the version it was on. The one and only way to end up unverified is an install older than the first
signed release, which carries no `cosign.pub` at all — that case warns loudly and proceeds.

If your install is still on **v1.18.1 or v1.19.0**, the upgrade refuses with *"cosign is not
installed on the host"*. Those versions verify with a host binary rather than the container, and an
upgrade is driven by the code the box is already running — so the fix has to happen on the box once,
before it can move forward. See
[Releasing › Upgrading an install older than v1.19.1](dev/releasing.md#upgrading-an-install-older-than-v1191).

Run `./pithead version` to see what is currently installed before and after an upgrade.

### Switching a source checkout to release images

A cloned repo builds `:dev` images locally and shows a `dev@<short hash>` version badge. To run
the published images instead (clean version badge, working update-checker, no local build), convert the
install in place. `config.json`, `.env`, the Tor onion keys, and data directories are preserved. The
bundle is checked against the checkout's own `cosign.pub` (needs cosign v2.6.3): stop if
`cosign verify-blob` reports a failure, before anything is unpacked:

```bash
./pithead backup -y          # safety snapshot: config.json, .env, onion keys, dashboard db (chains excluded)
d=$(mktemp -d)
base=https://github.com/p2pool-starter-stack/pithead/releases/latest/download
curl -fsSL --proto =https --proto-redir =https -o "$d/pithead.tar.gz" "$base/pithead.tar.gz"
curl -fsSL --proto =https --proto-redir =https -o "$d/pithead.tar.gz.sig" "$base/pithead.tar.gz.sig"
cosign verify-blob --key cosign.pub --signature "$d/pithead.tar.gz.sig" --insecure-ignore-tlog=true "$d/pithead.tar.gz" &&
    tar xzf "$d/pithead.tar.gz" --strip-components=1 &&   # overlay the release files; config.json, .env, .git and data dirs stay
    rm -f build/*/Dockerfile dashboard/Dockerfile &&      # remove the image Dockerfiles → pithead switches from build to pull
    ./pithead upgrade                                     # re-render config, pull :vX.Y.Z, recreate
```

`pithead` chooses build-vs-pull by whether `dashboard/Dockerfile` is present (the one Dockerfile
`is_source_checkout` keys off). Deleting the Dockerfiles flips it from building `:dev` locally to
pulling the published `:vX.Y.Z`. To go back to
building from source, `git checkout vX.Y.Z` (or `git pull`) restores the Dockerfiles, then
`./pithead upgrade` rebuilds locally. `upgrade` refuses to start on a non-primary Monero payout address,
so confirm yours is a `4…`/95-char address first (see [Configuration](configuration.md)).

> **Moving the install?** Data directories are stored as absolute paths in `.env`, so relocating or
> copying the stack to a different path (or running a second checkout) points it at a *different,
> empty* `data/`: a full re-sync, and the dashboard history is orphaned. If you move the install,
> move its `data/` with it, or set absolute `data_dir` paths in `config.json` and run `./pithead
> apply`. `./pithead up` and `./pithead doctor` now warn when a data directory named in `.env` is missing.

---

### What `uninstall` removes

`uninstall` tears down and removes everything pithead put on this machine. It deletes **no**
data, on any flag — then prints where the data is and the exact command that removes it, if you
want it gone.

**Removed:**

| item | what |
|---|---|
| containers + networks | the `pithead` compose project, `mining_net`, `proxy_net` |
| images | every ref from `docker compose config --images`; an image another container still uses stays |
| named volumes | `caddy_data`, `wallet_data`, `tari_wallet_db` — pithead's, not yours: the wallet volumes are view-only wallets that rebuild from the view keys in the kept `config.json`, and `caddy_data` is ACME state Caddy re-issues. On startup, `tari-wallet` repairs a root-owned volume before running as uid 1000. Uninstall removes the Tari wallet volume even when its payout profile is disabled, after checking its Compose ownership labels. If Docker cannot list, inspect, or remove that volume, uninstall stops before deleting `.env` so the operator can retry. |
| systemd units | `pithead-control.path` / `.service` and `pithead-egress-sync.path` / `.service`, this checkout's only; the firewall boot services and check timers. Each unit is stopped and its failed state cleared before its file is deleted, then systemd is reloaded and must hold no record of it. Another checkout's runner, sync, check and boot units are preserved. When a unit cannot be removed, uninstall names it, stops before deleting the rendered files and derived state below, so `.env` and both view-key files stay, and returns non-zero without printing “Uninstalled.”. A unit that could not be stopped or deleted keeps its file, and a second `./pithead uninstall` retries it. When the reload or the record check failed, the file is already gone and a second run does not check that unit again: run `sudo systemctl daemon-reload` and look at `systemctl list-units --all 'pithead-*'` first. |
| firewall | the Tor-egress rules this checkout installed, and their `pithead-egress.service` boot unit; the LAN-only source rule, its `pithead-lan-guard.service` boot unit, `pithead-lan-hold.service`, and `pithead-lan.timer` check |
| rendered files | `.env`, `Caddyfile`, `build/tari/config.toml`, `.pithead-first-run-done` |
| derived state dirs | `data/control/` (control spool + audit trail), `data/clearnet-state/`, `data/caddy-logs/`, `data/proxy-tls/` (the stratum TLS keypair), `data/tari-wallet-secret.env` (the Tari view-key secret), and `data/monero-view-key.secret` (the Monero view key) — each removed individually by path, never `rm -rf data/` |
| version symlink | `<parent>/current`, only when it points at this checkout |

A running LAN check is never stopped: `uninstall` waits up to three minutes for it to finish, so its
emergency stop of LAN-publishing nodes still lands, and removes the pair only once those nodes are
confirmed stopped. The control runner gets 30 seconds to finish a request it has already claimed. A
request still running after that is stopped and may leave no result.

`systemctl list-units --all` can show a removed unit as `not-found inactive dead` while another
installed unit orders itself against it, as `pithead-lan-guard.service` does with
`pithead-egress.service`. That line holds no state, and `uninstall` does not count it as a record.

**Kept — yours, never touched:** the Monero, Tari, P2Pool, Tor, and dashboard data dirs;
`config.json`; `backups/`.

A derived directory is removed only at the path setup gives it. If `.env` names it anywhere else,
or at, above or inside a kept path, `uninstall` leaves it in place with a warning. After
`uninstall`, `./pithead setup` re-provisions from the kept `config.json` and data dirs. The chains
are reused rather than re-synced, and the kept Tor data gives back the same onion addresses.
Secrets that lived only in `.env` or in a removed directory are generated anew: the proxy token,
an `auto` stratum password and the stratum TLS keypair. Rigs that use the generated password or
pin the TLS fingerprint need the new values.

**Left behind — installed by setup, shared with the machine, not removed:**

| item | why it stays | to remove it by hand |
|---|---|---|
| apt packages `jq`, `openssl`, `docker.io`, `docker-compose-v2` | other software on the box may use them | `sudo apt-get remove <pkgs>` |
| GRUB HugePages cmdline | reverting needs `update-grub` and a reboot the verb must not trigger | remove `/etc/default/grub.d/zz-pithead-hugepages.cfg`, restore `/etc/default/grub.bak` if an older setup edited the defaults, `sudo update-grub`, reboot |
| runtime HugePages pool | resets on reboot anyway | `sudo sysctl -w vm.nr_hugepages=0` |

## The deploy-box layout

A box that installs each release into its own directory keeps code and data apart. This is the
canonical layout — one parent directory holds the version dirs, a `current` symlink, and a shared
data root:

```
~/mining/
├── current -> pithead-v1.5.0      # the live install — maintained by setup/upgrade
├── pithead-v1.5.0/                # code + config.json + generated config (.env, Caddyfile)
├── pithead-v1.4.0/                # ONE previous version dir, kept for rollback
└── data/                          # shared data root — survives every upgrade
    ├── monero/  tari/  p2pool/  tor/
    └── dashboard/                 # the dashboard database lives here too (see below)
```

- **`current`** — `./pithead setup` and `./pithead upgrade` update it (`ln -sfn`) whenever the
  install directory is named `pithead-vX.Y.Z`; the dashboard's one-click upgrade runs the same
  `upgrade` and moves it too. Only a *successful* upgrade moves the pointer, so `current` always
  names the version that last came up. It is informational — the containers mount the absolute
  paths in `.env` — but it makes the live install discoverable without `docker inspect`. Any
  other directory name (a source checkout, a plain `pithead/` extract) leaves the symlink alone.
- **Version dirs** — keep `current`'s target plus one older dir for rollback; delete anything
  older by hand. `./pithead uninstall` refuses in a version dir that `current` does not name,
  because it would stop the live stack. Each release lands in a fresh dir: extract the bundle, copy `config.json` and `.env`
  from the previous dir, run `./pithead upgrade`. Rollback is the same two steps from the older
  dir. The single-directory overlay under [Updating the stack](#updating-the-stack) also works;
  the per-version layout is what a long-lived box converges to. The dashboard's one-click
  upgrade follows the same discipline on this layout: it extracts the new release into a fresh
  `pithead-v<new>/` beside the running one, seeds `config.json`, `.env`, and the control spool,
  and leaves the previous dir intact for rollback. Only when a data directory resolves *inside*
  the install dir (the pre-shared-root default) does it extract in place instead — a dir swap
  would strand that data — and says so in the journal.
- **Shared data root** — point `monero.data_dir`, `tari.data_dir`, `p2pool.data_dir`, and
  `tor.data_dir` at absolute paths under one parent (here `~/mining/data`). When all four share
  a parent, the dashboard database defaults there as well (`<root>/dashboard`) instead of inside
  the version dir — no data moves with the code. Installs that pre-date this carry the dashboard
  data at the old in-install default (`./data/dashboard`); the first `upgrade` (or `apply`)
  moves it to the shared root automatically, stops the dashboard for the move, and verifies the
  database arrived. That automatic migration leaves an explicit `dashboard.data_dir` alone. When
  you confirm a change to that setting, `apply` instead copies and verifies the live database at
  the new path; a non-empty target refuses rather than guessing which database is live.
- **Config archives** — `./pithead backup` writes under `backups/` inside the dir that ran it.
  Before deleting an old version dir, keep any `backups/` archives you still want.

---

## Backups

State lives in the data directories (by default under `./data/`, or wherever each `*.data_dir`
points; see [Configuration › Data directories](configuration.md#data-directories)):

- **`config.json`**: settings. `chmod 600`; keep a copy off-host.
- **`config.json.bak-upgrade-*` / `.env.bak-upgrade-*`**: pre-upgrade copies the dashboard's
  one-click upgrade keeps before an in-place extraction
  ([#637](https://github.com/p2pool-starter-stack/pithead/issues/637)). The newest three pairs
  are kept; older ones are pruned automatically. The `.env` copies carry secrets — handle them
  like `.env` itself.
- **`data/tor/`**: onion service keys retain the same addresses across a rebuild. Restore discards
  Tor's disposable circuit `state`, so it builds fresh circuits on the next start.
- **`data/monero/`**, **`data/tari/`**: the blockchains. Large; backing them up saves a re-sync,
  but they re-download from the network if lost.
- **`data/dashboard/`**: the dashboard database (hashrate history and settings). Small and
  irreplaceable — it does not re-sync — so it is part of the default `backup`.

Stop the stack (`./pithead down`) before copying data directories by hand, so files are consistent.

### `backup` / `restore`

Instead of copying files by hand, run:

```bash
./pithead backup
```

This prompts for a passphrase, then writes a timestamped, encrypted `tar.gz.enc` under `backups/`
holding the irreplaceable state: `config.json`, `.env` (secrets), the `Caddyfile` (if present), the
Tor onion keys, and the dashboard database (hashrate history and settings). Blockchains are
excluded (they re-sync), so the archive is small. The archive is `chmod 600`, and `pithead` prints
its path when done. Before touching anything, `backup` checks that `config.json` and `.env` are
still there as regular files, then checks free space and prompts if it looks tight — either check
can refuse before the running stack is stopped for an archive that would fail anyway. On a
source checkout, `backups/` is git-ignored — the archive carries `.env` and the onion private keys,
and secret scanners can't see inside a tarball.

Backup refuses when the resolved data directories in `config.json` disagree with the applied
paths recorded in `.env`, even when blockchains are excluded. Revert an unapplied data-path edit
to take a safety backup, or complete the intended apply before retrying. Backup checks again and
rebuilds its file list under the mutation lock, before stopping services or creating an archive.

The file list uses absolute paths, so a `PITHEAD_CONFIG_FILE` override that already names an
absolute path is archived as given. The free-space estimate reads every item with `sudo du`
(the Tor data directory is owned by UID 100) and adds a 5% margin. If `du` cannot read part of a
tree, or the size or free space cannot be read at all, backup warns and proceeds without the
check instead of aborting. The estimate covers the file list built before the prompts, because
the space prompt must not wait for an answer while holding the mutation lock. `tar` gets one
retry after five seconds, so a container finishing its last write during the stop does not fail
the backup. Each failed attempt removes its partial archive. A second failure is fatal: backup
prints the resolved state of every archived path, then starts the stack again if it stopped it.

Encryption is `openssl enc -aes-256-cbc -pbkdf2` with 600,000 PBKDF2 iterations (`openssl` is
already a stack dependency; AEAD modes like GCM are not available through `openssl enc`, so CBC is
the portable choice). The tar stream pipes straight into `openssl` — no plaintext archive ever
touches the disk — and the passphrase passes over a file descriptor, never the command line.
`chmod 600` protects the archive on this disk only; the encryption is what protects it once it is
copied off-box. The archive is unreadable without the passphrase, onion keys included, so store the
passphrase somewhere other than this host.

Losing the passphrase loses the backup — there is no recovery!

For unattended runs (cron), set `PITHEAD_BACKUP_PASSPHRASE` in the environment. An unattended run
(`--yes`) with no passphrase set **refuses** rather than downgrading — a job whose passphrase line
is typo'd away must fail loudly, not archive your onion keys in plaintext while reporting success.
To write a plaintext archive on purpose, pass `--no-encrypt` (an empty passphrase at the interactive
prompt does the same, with a warning).

If the stack is running, `backup` stops it (except caddy, the reverse proxy, which stays up — none
of its own state is in the archive) for a consistent copy and restarts everything when done. A
failed backup (disk full mid-archive, for example) removes the partial archive and still restarts
the stack before reporting the error. If startup fails, it prints Tor's health-check history and
last 40 container log lines before retrying, while retaining the original startup error. Failed
Tor health checks record bootstrap progress and tag, or a cookie, control-query, authentication,
or invalid-reply failure. Raw control replies and relay summaries are omitted. Every health check
also reads `status/circuit-established` from the same control session and publishes it in the
history as a `pithead-tor-circuit {"established":true|false}` line, which the dashboard reads with
`docker inspect` to prove Tor is carrying circuits (#4076); a malformed or duplicated circuit value
is dropped without a line (the dashboard then reads no proof), and the verdict gate itself stays the bootstrap `TAG=done`. Pass `-y` / `--yes`
to skip both prompts (low-space warning, stop-the-stack question).

Include the blockchains (larger, slower) with:

```bash
./pithead backup --with-chains   # also include the blockchain data
```

To recover a DIY installation, run from the original installation directory. After
`config-reset`, no setup or manual `.env` is needed: the reset retains only the trusted data
paths in an owner-only `.restore-paths` record. Restore removes that record after success.
On a fresh installation, default data directories need no prior configuration. For custom data
directories without a reset record, configure the original paths in `config.json` and run
`./pithead render` before restoring; an archive cannot authorize new destination paths.

On the appliance, `config-reset` reboots into the setup wizard. After a successful provisioned
boot, the reset records the current good slot and exact image source. When the wizard container
starts, firstboot restores that same slot's good state on each configless boot, including a
reboot while setup is still open. The record remains until a provisioned boot passes its health
gate, so reset, CLI restore and setup followed by a normal reboot keep the intended slot. An
unverified slot keeps its normal fallback; the next provisioned boot still requires the stack
health gate. If you restore from the shell instead of the wizard page, firstboot detects a
configuration that appears after its entry check, including while it prepares the page.
It closes the page and frees ports 80 and 443 for Caddy; run `./pithead up` after that.
A retry round that opened with a retained configuration does not automatically detect its
replacement by a CLI restore. On the appliance, `up` re-renders the miner's derived config
from the restored stratum port and password and reinstates the enabled built-in miner; disabled
local mining stays stopped. Boot-owned startup leaves miner provisioning to its bounded
post-commit step, so miner setup cannot delay the A/B commit gate.

Copy the archive back and run:

```bash
./pithead down                       # stop the stack first so files restore cleanly
./pithead restore backups/pithead-backup-YYYYmmdd-HHMMSS.tar.gz.enc
./pithead up
```

`restore` detects the format from the archive itself — encrypted backups ask for the passphrase
(or read `PITHEAD_BACKUP_PASSPHRASE`), and plaintext archives from earlier releases restore
unchanged, no flag needed. A wrong passphrase, or a corrupt or truncated archive of either format,
fails before anything on disk is touched. `restore` also refuses while services are running,
restarting, or paused. With `.env` absent, restore checks the engine's project labels directly;
`down` stops and removes those containers without interpolating Compose, keeping data and named
volumes. Networks remain until a configured Compose shutdown. The pinned `pithead` project and
this directory's legacy project are checked; legacy containers must also carry this directory's
working-directory label. It stages the archive privately, accepts only the configured files and data
directories, rejects redirected destinations, and clamps restored secrets to owner-only modes
before committing them. `.env`, `Caddyfile`, and the masked dashboard configuration are regenerated
from validated `config.json`. The next `up` serves the restored configuration and energy cost
without an intervening `apply` or another restart;
the validated proxy token, wallet RPC and database passwords, and Tor identities are retained
exactly from the archived environment. The dashboard login hash and fingerprint are retained with
them while the fingerprint matches `dashboard.auth.password` and the hash is well-formed bcrypt;
otherwise restore hashes the configured password again. An archive is trusted as far as its own
`config.json`: whoever can edit it can change the login, so keep backups private and encrypted.
`--yes` skips the overwrite prompt, not these checks. Restore fixes Tor key ownership so the
onion address returns unchanged, and restores hashrate history and dashboard settings — including
the sync gate's own released/held state, since this is the same-box recovery door: the machine's
chains have not gone anywhere. Restore discards Tor's circuit `state`, including from older archives;
Tor rebuilds that history on startup without changing the onion keys.

#### Restore collision rules

The restore door determines which copy wins when both the archive and destination have a file at
the same path. `./pithead restore` is an explicit recovery command on an already deployed box, so
the archive replaces the destination's file. The appliance wizard's restore-at-setup path instead
preserves the destination's file in `data/monero`, `data/tari`, and `data/p2pool`: a `wipe=keep`
install may already have synced chain data, and replacing it would force a resync. It still adds
files that only the archive has. The wizard replaces its Tor and dashboard directories normally.

The fixed files have specific permissions: `config.json` and `.env` carry secrets and stay owner-only
(600); the `Caddyfile` is restored as world-readable (644) because the `caddy` container runs as root
with `cap_drop: ALL` and no `CAP_DAC_OVERRIDE`, so a 600 file would leave it permission-denied on
its bind mount for the rest of the appliance's life (#2329).

`./pithead restore` copies the archive once into a private staging directory, so every check and
the extraction read the same bytes. Restore removes that directory when it exits, but not after
`kill -9` or a power loss.

`./pithead restore` changes no live file until it has unpacked and checked the archive and taken the
lock that keeps other `pithead` commands out. Ctrl-C or `kill <pid>` before then ends restore and
removes the staging directory, after the running step, such as the unpack, has finished. While
restore waits for the lock, `kill <pid>` ends it at once; `kill -INT <pid>` ends it when the wait is
over.

If `./pithead restore` fails, or is interrupted, while it installs a fixed file, clears the dashboard
database sidecars or copies a data directory, it puts `config.json`, `.env` and the `Caddyfile` back
as they were before the restore and removes any of them that the restore added. While it does that it
ignores Ctrl-C and `kill`. If you stop restore with `kill <pid>`, it first finishes the copy that is
running. Restore does not undo the data: directories copied before the failure keep the archive's
files, the one being copied when it failed holds a mix of archive and previous files, and dashboard
database sidecars it had removed stay removed. A failure after the last data directory is copied
leaves the restored files in place. A previous file restore cannot put back stays beside its original
name as a `.restore-old` copy, and restore names that copy.

After a `./pithead restore` that was interrupted, killed or cut off by a power loss, look beside
`config.json`, `.env` and the `Caddyfile` for files it left behind:

- `config.json.restore-old.*`, `.env.restore-old.*` and `Caddyfile.restore-old.*` are the versions from
  before the restore. `kill -9` and a power loss put nothing back, so the file in place can be the
  archive's version and the copy your only previous one. A copy that restore was still writing can be
  incomplete. Compare each copy with the file in place, and keep the version you want before you
  delete the copy.
- `config.json.pithead.*`, `.env.pithead.*` and `Caddyfile.pithead.*` are the archive's versions, which
  restore had not finished installing. Delete them.

Then delete the leftover staging directory, a `tmp.*` directory under `$TMPDIR` or `/tmp` that contains
`.archive`. All of these can hold secrets, and neither the next restore nor `config-reset` removes them.

When the administrative archive contains `mining_data.db`, restore removes the destination's
WAL, shared-memory and rollback-journal sidecars before copying the archived database and its
sidecars. A crashed destination writer's committed rows cannot override the archived rows.
Without an archived database, restore does not perform this sidecar cleanup.

If a signal such as TERM or HUP ends `./pithead restore` after it has started replacing files, the command prints that the restore did not finish and is not complete, and says to run restore again. A restore that finishes, or one that ends before it changes any file, does not print that message. Only the `Restore complete.` line confirms a finished restore: a signal that runs no cleanup, such as KILL, or a power loss prints nothing, so the absence of the unfinished message alone does not prove the restore finished.

> NOTE: The archive stores the source box's absolute paths, and `restore` puts every file back
> exactly where it came from, after validating the destinations. A different installation path
> is refused rather than redirected into the old directory tree. Recreate the original
> installation path and configure any custom data paths before restoring.

> NOTE: A same-machine restore preserves the dashboard TLS certificate and key when the settled
> names are unchanged. On the appliance, a certificate covering the current canonical names also
> survives temporary address loss and dashboard password changes. A genuinely new, uncovered name
> requires a new certificate; verify its fingerprint before trusting it.
>
> If your browser warns after a DIY restore,
> [verify and trust the installation's root CA](configuration.md#exposing-the-dashboard-safely).
> Accepting only the current certificate can produce another warning after renewal.

---

## Rotating the internal secrets

`.env` and `config.json` carry three credentials that are generated once and otherwise live
forever. If either file may have leaked — a backup left the box, a `.env` was pasted into a bug
report, an operator with access left — rotate them:

```bash
./pithead rotate-secrets
```

The command previews exactly what your config rotates, asks for confirmation (`-y` / `--yes`
skips it), regenerates the secrets, re-renders `.env`, and recreates the containers that consume
them (a brief restart; chain data and dashboard history are untouched):

- **Monero node RPC password** (`monero.node_password`) — rotated in local mode only; internal to
  the stack, no follow-up needed. With `monero.mode: "remote"` the credential belongs to the
  remote node and is skipped.
- **Stratum access-password** (`PROXY_STRATUM_PASSWORD`) — rotated only when
  `p2pool.stratum_password` is `"auto"`. Get the new value from the dashboard's **Connect a miner**
  block. Every rig is rejected until its stratum `pass` is updated to it — see
  [Workers › Authentication](workers.md#authentication). A literal password lives in
  `config.json`: change it there and run `./pithead apply`. When stratum auth is off there is
  nothing to rotate.
- **xmrig-proxy control-API token** (`PROXY_AUTH_TOKEN`) — always rotated; internal to the stack,
  no follow-up needed.

Before changing anything, `rotate-secrets` saves owner-only copies of `config.json` and `.env` as
`config.json.bak-<timestamp>` and `.env.bak-<timestamp>`. They hold the OLD secrets: delete them
once the stack is confirmed healthy. If the container recreate fails, the new values are already
committed — fix the cause and run `./pithead apply` to retry the recreate, or restore the two
copies and run `./pithead apply` to roll back.

The dashboard's `.onion` address and client-auth key have their own command,
`./pithead rotate-dashboard-onion` — see
[Configuration › Remote access over Tor](configuration.md#remote-access-over-tor-onion-service).

---

## Troubleshooting

**The dashboard is stuck on Sync Mode.**
A chain is still downloading. Confirm steady progress:

```bash
./pithead logs monerod
./pithead logs tari
```

If a node is stalled (no new blocks over a long period), restart it with `./pithead restart`. To
skip the wait, point the stack at an existing synced blockchain or a remote node. See
[Configuration › Reusing an existing node](configuration.md#reusing-an-existing-node).

**Tari shows high memory use.**
Most of it is reclaimable disk cache, not a leak. Tari runs under an auto-sized memory limit
(`tari.mem_limit`) that caps a runaway from affecting the rest of the stack. Change it only if Tari
restarts repeatedly (raise it) or you need RAM for other apps (lower it), then run `./pithead apply`.
This covers the bundled node only: with `tari.mode: remote` no Tari container runs here, the limit
is never applied, and that node's memory is the business of the host running it.

**Browser warns "your connection is not private."**
With `dashboard.secure: true`, DIY installs use Caddy's local certificate authority.
[Verify and trust its root CA](configuration.md#exposing-the-dashboard-safely) to avoid repeated
warnings after certificate renewal. To use plain HTTP, set `dashboard.secure: false` and run
`./pithead apply`.

**Workers don't show up in the dashboard.**
Check that each rig points at `YOUR_STACK_IP:3333` and that port `3333` is reachable from the
worker (firewall on the stack host?). See [Connecting Miners](workers.md).

**Hashrate reads zero or the chart is blank.**
Stats take about a minute to populate after a worker connects. Confirm the worker is hashing
(`./pithead logs xmrig-proxy`).

**P2Pool can't connect to a remote Monero node.**
The node must be set up for mining: **ZMQ publishing enabled** (`zmq-pub`) and its RPC reachable
by P2Pool. Public "open node" endpoints don't qualify; use a node you run and control. It also has
to sit in a private range — the Tor-egress firewall drops the dial otherwise. See
[Configuration › Connecting to a remote Monero node](configuration.md#connecting-to-a-remote-monero-node).

**Tari isn't merge-mining against a remote node.**
The base node must publish its gRPC where this stack can reach it: a stock Minotari node binds
`18142` to localhost only. If that node is another Pithead stack, the switch is
`tari.grpc_lan_access: true` on it. Check `./pithead logs p2pool` for the merge-mine bridge line —
with Tor on, p2pool bridges the gRPC through loopback `socat` to keep it off the SOCKS proxy, so a
failure shows up there rather than as a Tor error. Same private-range requirement as Monero. See
[Configuration › Remote Tari node](configuration.md#remote-tari-node).

**HugePages shows as disabled / low.**
Persistent HugePages require a GRUB change and a **reboot**. Re-run `./pithead setup` (without
`--skip-optimize`). Setup writes its own `/etc/default/grub.d/zz-pithead-hugepages.cfg`, preserves
user drop-ins and console arguments, and verifies the generated kernel entries. If verification
fails, check later GRUB drop-ins and the generated `/boot/grub/grub.cfg`, then re-run setup.
Reboot only after verification succeeds; confirm `HugePages_Total` in `/proc/meminfo` afterwards.
An unchanged setup with those flags already in the running kernel does not request another reboot.
Setup automatically repairs its managed drop-in and recognizable legacy Pithead reservations.
Other reservations, including differently ordered legacy flags or a plural THP typo, require
interactive confirmation; setup preserves the main defaults rather than rewriting the typo there.

**Tor logs "giving Tor only an IP address" warnings.**
Expected in the Tor-only stack: `monerod` and Tari resolve peer addresses themselves and dial
those literals through Tor's SOCKS port, and the Tor 0.4.9 in the image logs, rate-limited,
`Your application (using socks4 to port 18080) is giving Tor only an IP address` for `monerod`; Tari's
warning reads `using socks5 to port 18189`. Tor has no dedicated replacement for `WarnUnsafeSocks`,
which was removed upstream long before 0.4.9; setting it today only adds a `Skipping obsolete
configuration option` line at every start (#4755). The warning costs no privacy: the dials it
describes still leave through Tor, and the name-based lookups that could leak are disabled per
[Privacy](privacy.md).

**Tor egress broken while mining works.**
Healthchecks reports the host down and Telegram commands go quiet, yet workers keep hashing.
Tor can bootstrap to 100% and then sit on a **failing guard**: new circuits time out, so every
feature that exits Tor to the clearnet — Healthchecks pings, the Telegram bot, XvB stats — breaks
at once, while mining rides established onion circuits and keeps working. `./pithead doctor`
confirms it: the Tor clearnet-egress check WARNs while everything else reads healthy. Fix:

```bash
./pithead restart tor
```

The restart rebuilds circuits through the retained guards; all Tor circuits drop and rebuild. p2pool re-peers on its
own within minutes; monerod does **not** — it keeps its dead SOCKS connections and can sit at
0 peers for hours while its healthcheck stays green (#972) — so a local monerod is restarted
right after tor is healthy again and re-dials in about a minute. Re-run `./pithead doctor` to
confirm egress recovered. To enable bounded automatic recovery, set `tor.auto_heal: true` in `config.json` and run
`./pithead apply`. Its circuit refreshes and state recovery go through the host control runner,
so the heal also needs
`dashboard.control.enabled: true` (the appliance sets it only when a dashboard login exists);
without it the heal only probes and logs warnings, and sends a recovery note when egress returns.
Doctor reports this configuration as INFO and names the login and control prerequisite or manual Tor restart. The dashboard probes every five minutes with a new SOCKS circuit per request.
A failed request is corroborated against a second target before it counts toward the outage
window: 5 minutes to the first NEWNYM, 15 minutes to any later one. A Healthchecks ping that has failed on two circuits makes the healer probe every minute until its first action, and the window counts from that ping's first failure once a probe fails too; a ping failure alone never acts. The host control runner permits NEWNYM at most twice per 24 hours, 30 minutes apart.
When Tor has run for at least five minutes, bootstrap sits at 95% (`circuit_create`), `status/circuit-established` is 0 and a guard reads `up` (the first-hop refusal a relay's circuit-creation defence causes, #4121), the host sends `DROPGUARDS` over the control port instead of NEWNYM, draws on the same budget and audits it as `tor-dropguards`.
The ladder has four rungs, each taken one per cooldown and only while the probes still fail: two
NEWNYM refreshes, a host-gated `tor-recover` state reset, then one Tor container restart at least
60 minutes after the reset. A reset the host refused before touching Tor, or one that could not be
submitted, is not a disruptive action: it leaves its place in the daily cap to the restart, which
then follows after the 30-minute cooldown. The
reset runs the host's gates (a reset reason, onion identity checks, the mutation lock and the
persistent six-hour cooldown) and backs up state before resetting guards. A refused or failed reset
is logged and alerted. When Docker reports Tor's start time, the alert says whether Tor started while the reset was pending: a refused reset
leaves Tor untouched, while a reset that fails its final Monero peer check has already restarted Tor
with the new state. Any Tor start between the request and its result counts as the heal's own, so it does not open a fresh outage
window, unless the host says it refused the reset before touching Tor: that start came from outside the heal and opens one.
Unless a guard rotation preceded the reset or the daily cap is spent, the next round performs the restart, which also re-dials
a running local Monero once Tor's start is confirmed; the alert says which of these applies. The reset and the restart share a cap of four
per rolling 24 hours. After a guard rotation the heal never restarts Tor, because that re-picks the same refusing state at
the cost of a new circuit burst: it logs a warning and waits for egress. The one exception is the
state reset: when the history reading is saturated (below), the third rung still requests
`tor-recover` after a rotation, since the reset replaces the guards a rotation chose and also clears
the history. That reset counts toward the daily cap like any other. A failed or timed-out stop/start response
is an uncertain mutation: the restart attempt and cooldown remain spent, including when both
responses are unconfirmed. A stop that was never sent because a CLI command held the lock spends
nothing (see [Two commands at once](#two-commands-at-once)). The stop request waits up to two minutes (15 seconds of grace, then the
kill), and the dashboard issues the start even when the stop times out, because an API stop is not
undone by the restart policy. An unconfirmed stop is given up to 30 seconds to settle before the
start, so a start cannot be answered "already running" by a Tor that is still going down, and an
unconfirmed start is retried up to three times, five seconds apart (#3032). A confirmed start after an unconfirmed stop still re-dials a running
local Monero; a stopped or remote node stays untouched. Logs record each control result and
retain the distinction between a confirmed restart, a confirmed start with an unconfirmed stop,
and an unconfirmed restart in the recovery note. A NEWNYM the host rejects
(budget or cooldown) spends its rung and skips the second one: the next round requests the state
reset, then the restart, instead of repeating NEWNYM. A NEWNYM that fails or times out is retried
once per outage before it counts as spent. Each step and its probe
evidence is logged. Two consecutive successful probes confirm recovery and carry the targets,
circuits, duration and preceding action into the Telegram note; the action is not credited as the
cause of recovery. On the first heal round, 5 minutes into sustained failure, the
monitor asks the host for a read-only reading of Tor's circuit-history state, then refreshes it
on later rounds. A saturated
history (abandoned count and total build times both at 1000, no `CircuitBuildTimeBin`) is logged
on each such round, sent once per outage to the alert sinks (failed delivery retries on later rounds), and names `./pithead tor-recover`;
`./pithead doctor` reports it as a FAIL, also shown in the Tor section of Service diagnostics after a health check. The doctor check does not require an outage record or auto-heal: saturated history plus live egress failure is enough for a FAIL. Each reading also carries the control-port view of
Tor (`status/circuit-established` and the number of pending circuits). No established circuit, or
64 or more pending circuits (the `MaxClientCircuitsPending` Pithead sets), is named in the failed-probe
evidence and is one of the reasons the host accepts a state reset; an answering probe is never
overridden by it, because a busy Tor can sit at that ceiling while egress works. The reading also lists the circuits that are built;
a circuit that was not in the previous reading means circuits are completing, and the state reset and the restart are held until a
reading shows none, for at most two hours after the last action. The reset and the restart are at least 60 minutes apart. When the host's mutation lock is held, the reading
comes back as `lock_refused` and is logged as such; the monitor does not request a reading in a round that restarts Tor. A refused
NEWNYM submit is refunded once per outage, so an unwritable control spool still reaches the exhausted alert, and the Docker restart
does not need the spool. The action budget is four per outage, and the reset and
restart together are capped at four per rolling 24 hours, a count held in the dashboard's memory
(a dashboard restart clears it; the host's six-hour reset cooldown persists); at either limit the monitor logs once,
asks the host to write a `tor-heal-exhausted` entry to its audit log, then keeps probing at most
every 15 minutes and re-alerts at most once an hour — naming that it is past its cap and how long
the outage has lasted — until a probe passes, which sends one recovery notice and clears the
exhausted state. A Tor start the monitor did not cause (an operator, `./pithead` or
Docker restart, outside a pending state reset) opens a fresh outage window and resets the clock, budget and cooldown, so a Tor that
restarts more often than every 5 minutes never reaches an action or the warning. DIY installs stay opt-in; appliances enable `tor.auto_heal` when the key is absent. A confirmed
state reset sends one alert per outage explaining the circuit state and guard reset.

**The pending-circuit cap stays at 64 (#4263).** It is the Tor half of the #4088 dial budget: monerod's default
24 outbound peers plus Tari and P2Pool onion dials budgeted at about 20 leave roughly 20 pending circuits of
headroom at boot, sized in `monero.out_peers` in [Configuration](configuration.md). Upstream Tor developers
advise against raising the cap: a client in trouble then pushes twice as many circuit builds into a network that
is already stressed. Pithead neither raises it above 64 nor returns it to the 32 default — the current defaults
dial about 44 at boot, so the 32 cap does not fit the budget before any peer is connected — and an adaptive cap
would rise exactly when the network is stressed, which is the failure upstream warns about. The wedges of
2026-11-19 happened with the new cap in place: the budget lowers wedge frequency, a cap does not cure a wedge,
and recovery stays the auto-heal's job above. Revisiting the number — including capping Tari's simultaneous
outbound dials when HSDir lookups dominate — waits for the diagnostics measurement of what fills the pending
queue during a wedge; the support bundle's `tor/control.txt` carries `status/circuit-established`, the circuit
list and, since #4263, the Tor version, so the 0.4.9.17 floor is auditable from the bundle. The floor itself is
enforced when the image builds, and the pin bump tool refuses a version below it.

**Saturated Tor circuit history while chains stop advancing or egress stays down.** A completed
bootstrap, a failed clearnet probe, or unavailable chain RPC alone cannot authorize a state reset. If Tor repeatedly
reports invalid circuit build timing, run `./pithead tor-recover check`. A refused precondition
prints its warning and exits 1 without the unexpected-abort diagnostic; no recovery is applied.
This read-only check
validates the live Tor data mount and one reset reason. It checks a stale directory cache and a
peerless node first (both below), so a saturated history never hides them; then the saturated history
signature; then, without that signature, the egress-dependent reasons below. For a saturated history,
when local Monero RPC answers, it requires peerless, stalled Monero across three minutes (0 outgoing peers at one height,
whatever `synchronized` says: monerod keeps its last value after losing every peer), with real
outgoing peer counts read through the authenticated in-container admin helper. When RPC is unavailable,
it instead requires two cookie-authenticated Tor observations three minutes apart: bootstrap
95% at `circuit_create`, no established circuit, and the same running Tor instance. At least
two invalid circuit-timing warnings must appear in the last 200 log lines from that interval;
unreadable diagnostics refuse recovery. A third class covers a synchronized Monero behind dead
egress: two failed heal rounds from the same sustained outage, recorded by the host at least
15 minutes apart, plus a live check that both clearnet targets still fail through Tor's SOCKS.
The healer requests these readings from the first round after 5 minutes of corroborated failure. Recovery clears the outage evidence, and a delayed
request from before it cannot restore that evidence; the persistent 24-hour
NEWNYM budget remains separate. After the automatic action budget is spent, read-only observations continue every 30 minutes.
The host retains the last two spaced rounds. Evidence older than one hour since the last observation is
refused. A Tor whose egress answers is refused, unless its cached consensus
is stale or the dashboard names a peerless node (both below). Without a saturated history, a reset needs both clearnet targets to fail through
Tor's SOCKS at that moment and one of: the sustained heal outage above; two control-port readings
a minute apart that both show no established circuit or 64 or more pending circuits; or the
bootstrap observations above (the same progress below 100%, no established circuit, the same Tor
instance, three minutes apart, so a Tor stuck at 45% qualifies as well as one at 95%).

A stale directory cache is its own reason, `stale-consensus`, and needs no egress failure: Tor
refreshes `cached-microdesc-consensus` about hourly, so one more than 12 hours old means the
directory is not refreshing even when clearnet probes pass and only onion peers (Tari, monerod)
suffer. A reading taken before Tor last started, or before a reset that may have touched Tor, is
discarded, because that cache has since been moved aside or reloaded. The Tor container applies the same fixed 12-hour test at start and
moves `cached-microdesc-consensus`, `cached-microdescs`, `cached-microdescs.new` and `cached-certs`
to `stale-directory-cache/` before Tor starts, after a random wait of up to 30 seconds so a fleet
does not reach the directory authorities together. Neither value is a setting. While
probes pass, the dashboard heal reads the cache age from the host every 30 minutes, first 30 minutes after it starts and never while a host operation holds the pithead lock (so it cannot collide with `setup` or `apply`); a stale
consensus requests `tor-recover` after a random delay of up to 30 minutes, counts as one
disruptive action under the daily cap above, and is retried no sooner than the six-hour
cooldown. This request and the peerless one below share the outage ladder's limits: they wait
60 minutes after the last disruptive action, including a restart the ladder made, and until the
host's reset cooldown has passed, whoever started it. The host returns the time left with every
`tor-recover` result. A request it refuses before touching Tor spends no daily action, and one
refused inside that cooldown (after an operator's reset or a dashboard restart) is repeated when the
cooldown ends.
When the daily cap is spent while either cause holds, the heal logs it, writes one
`tor-heal-exhausted` audit entry and sends one alert, and reports again only after an action has aged out. A routine reading is written to the control audit only when it finds a stale consensus or a saturated history,
and none is requested while `dashboard.control.enabled` is off, nor a clear of the outage record after one ends, nor a reset for a peerless node. Readings resume after an outage once egress
returns, including when an operator or Docker restarted Tor during it.

A Tari node or local monerod with no peers for 20 minutes while probes pass is the reason
`peerless-tari` or `peerless-monerod`. After a failed probe the 20 minutes start again at the next passing one. The heal logs it with the cache age, then requests
`tor-recover` naming the service, under the same jitter, daily cap and six-hour cooldown, and never
while a host operation holds the pithead lock. A peerless node gets one reset request per episode: once a
reset was refused for a reason other than the cooldown, failed, went unconfirmed for 15 minutes or
did not bring its peers back (a refusal because a host operation took the lock first counts too), the heal requests no other reset for
that node until it reports peers again, so a node that is peerless for a reason other than Tor uses one of the daily
disruptive actions, not all of them. The host
accepts `peerless-tari` only while the Tari container runs, and `peerless-monerod` only when its
own Monero RPC reading shows no outgoing peers. After an applied reset the heal waits up to
15 minutes for every peerless service to report peers again: it alerts that the service
reconnected, or names the one still without peers, says that no further automatic reset follows
for it, and gives the command to restart it. A refused or
failed reset raises an alert with the host's reason; no heal round follows while probes pass. The
next attempt for a stale consensus waits for the six-hour cooldown; a peerless node waits until it has
reported peers again and the six-hour cooldown has passed. The dashboard's "Monero node offline"
banner names the last of these resets, its outcome, its age and its cause, and says when the daily
cap is spent. It does not count them as outage attempts.

Every automatic reset keeps its trigger and evidence on the host: the request's result has a
`reason`, and its control audit entry holds the same text under `keys`, which the Security view
shows. A stalled bootstrap reads `bootstrap-stalled - bootstrap 45 percent with no circuit in two
samples 180 s apart and both clearnet targets failing`. For a wedged control port the text quotes both
readings in order, such as `circuit-established 0 pending 3 then circuit-established 1 pending 64 in
two readings 60 s apart`. The text holds only fixed words and numbers.
The host uses sudo for read-only access to Tor-owned state and identity keys.

Tor runs with `AvoidDiskWrites 1` ([#4445](https://github.com/p2pool-starter-stack/pithead/issues/4445)), so the
`state` file that `tor-recover`, `doctor`, the dashboard's history observation and the support bundle's guard snapshot
read can lag the running Tor. Tor 0.4.9 repairs a saturated circuit-build history itself. A repair made when Tor loads the file is
written shortly after the start. A repair made while Tor runs is written within an hour instead of at once, and a guard
change within 10 minutes instead of 30 seconds; until then the file can still read saturated. A clean Tor stop always
writes the current state, and `tor-recover apply` reads the file again after stopping Tor. If a history that read
saturated no longer does, `apply` keeps the state, starts Tor again and reports failure; that attempt starts the
six-hour cooldown.

`./pithead tor-recover apply` rechecks the evidence under the mutation lock, verifies onion
identity keys, backs up Tor's `state` (when one exists, for a reason other than a saturated
history) and the four directory-cache files above (an explicit list, never a glob), and restarts
Tor. It re-dials a running local Monero
and Tari after the actual restart; if either re-dial fails, or Docker cannot say whether the node
runs, the reset is reported as failed and the warning names the node to restart. A node counts as
absent only when Docker's container list shows Tor and not that node. If Compose left Monero Created behind unhealthy Tor, recovery starts
that existing node once Tor is healthy. The command verifies Tor health and Monero peers, and
records the attempt in the control audit; this connectivity result does not prove chain sync.
It needs no Monero peers when the local monerod was absent or stopped before the reset and still is.
Restore the remaining baseline services through the caller's normal workflow and independently
verify baseline health and authenticated Monero and Tari sync before admitting new work.

The `state.backup.*` files remain for inspection until an operator removes them. Each reset attempt
that moves the cache keeps the backup it just made and the newest other
`directory-cache.backup.<epoch>` directory, and removes older ones; other names and symlinks are
left alone. A persistent six-hour cooldown includes failed attempts. Its record, `tor-recovery-at` in
the control directory, must be a regular file that holds a time: a link or a special file in its
place refuses the reset and is never opened.
The command refuses an ambiguous or symlinked Tor mount, an active mutation, ordinary warnings,
or an advancing chain. It never removes onion keys, wallets, configuration or chain data.
If verification fails, the command reports failure and leaves the backup for diagnosis;
inspect Tor and Monero before retrying. This is an explicit operator operation, not an automatic
watchdog. A trusted CI caller must hold its fleet reservation and exclude active consumers
through recovery, baseline restoration and independent sync verification. Pithead enforces
local mutation exclusion; it does not acquire or attest fleet reservations.

**Monero node out of sync after a Tor restart.**
Anything that restarts or recreates the tor container outside the stack's own operations — a
Docker daemon restart, a manual `docker restart tor` — kills every SOCKS connection, and monerod
keeps the dead sockets: 0 in / 0 out peers, `get_info` reporting `synchronized: false`, height
creeping on occasional lucky dials, every healthcheck green. Detection: the dashboard alerts
through the `node_down` toggle once the node has been out of sync for 10 minutes (only after it
was in sync at least once, so initial sync never trips it), and `./pithead doctor` (Monero sync
check) WARNs on the live state. Fix:

```bash
./pithead restart monerod
```

Stack operations don't need the manual step: compose restarts monerod automatically whenever it
restarts or recreates tor (`up`, `apply`, `upgrade`), and `restart tor` and a bare `restart` (and so the dashboard's Restart all) wait for Tor to report bootstrapped and then restart a running monerod themselves, whether or not compose already cycled it (a bare `restart` then restarts the tari container too, when the stack has one, so it starts after Tor instead of alongside it); the final `tor.auto_heal` container restart restarts monerod itself once Tor is running, drawing on the same shared monerod restart budget as the dashboard's own triggers so no two restarters act back to back (#4076). NEWNYM does not restart monerod. (#972, #4063)

The dashboard also covers a Tor start it did not see happen, with or without `tor.auto_heal`
(#4076). It notes every start of the tor container (an operator, `./pithead`, Docker or an
update). Once Tor reports healthy (bootstrapped), a monerod that has held 0 outgoing peers for five
minutes is restarted, once per Tor start. Peers read right after the start may be dead sockets
that have not dropped yet, so the re-dial is cancelled only once the node has held outgoing peers
for ten minutes. A monerod that was itself restarted in the meantime (by compose or the Tor heal)
gets its own five minutes first.

Local node only. With `monero.mode: remote` there is no `monerod` here to restart and doctor's
Monero sync check skips, so a stranded node is the remote host's problem to detect and fix.

**P2Pool has no peers.** P2Pool can log `no connections to other p2pool nodes` for hours while
monerod and Tor look healthy; it then mines a private sidechain and its shares never reach the
pool (#4077). The dashboard restarts P2Pool by itself, with no opt-in and no setting to tune. The
bounds are fixed:

- **Trigger:** the dashboard reads zero outgoing and zero incoming P2Pool connections continuously
  for 15 minutes. A stats file it cannot read or that stopped updating, a stopped or restarting `p2pool` container (the
  sync gate holds it stopped while the node syncs) and a box with no local `p2pool` container are
  never a trigger.
- **Recovery is the sidechain tip, not the container.** After a restart the outage stays open until
  peers are back and the sidechain height then advances. A real rejoin took about 16 minutes (#4045), so the
  next restart waits 20 minutes, then 40, then 80 if P2Pool is still peerless.
- **Cap:** at most 3 automatic restarts in any 24 hours. After the third, the dashboard logs
  `No more automatic action` once and stops until a restart ages out or the tip resumes; restart
  by hand with `./pithead restart p2pool`.
- **Trail:** every restart logs a `P2PoolHeal` warning in the dashboard log and writes a
  `p2pool-heal` row (action `restart`, status `applied` or `unconfirmed`) to the audit log.

**Monero node isolated or not advancing.**
A local monerod can keep `synchronized: true` and a green RPC healthcheck while it has no outgoing
peers, or while its tip stops moving because every peer sits on the same stale block (#2499). The
XMR Network card shows **Node Health**, **Peers** and **Height Moved**; the tick means the node is
at the tip with peers. The published RPC is restricted, and a restricted `get_info` answers 0 for
every peer count, so the counts come from a second, unrestricted RPC that monerod binds to its own
container's loopback on an unpublished port (it needs the same login and is not reachable from the
host, the LAN or other containers). The container's healthcheck reads it and prints one line that
the dashboard reads from `docker inspect` (`State.Health.Log`); `./pithead doctor` and
`./pithead tor-recover` read it with `docker exec`. A reading that is missing, older than 90 seconds,
from before the container's current start, with an end before its start, or malformed shows as
"peers not visible", never as 0
peers and never as green; the container healthcheck fails until the local reading returns. A
restart resets the peerless and height clocks even when it falls between dashboard polls. A
stalled height still turns the card red without peer visibility. The container healthcheck
also fails after 30 minutes without a rise past its best height, even with outgoing peers;
its monotonic height clock resets on a new container run or an unavailable height reading.
A syncing local node has no at-tip verdict; a node marked stale by the sync monitor is red.
Doctor omits the last-block age when the RPC timestamp is zero, absent, malformed or outside
its positive-integer bound. An unavailable tip time does not imply a stale node; peer and
initial-sync warnings still apply. The chain verdict turns red, with the numbers, when monerod has had 0 outgoing peers for
10 minutes (`NODE_STALE_AFTER_SEC`) or its height has not moved for 30 minutes (Monero blocks
arrive about every 2). A red local verdict adds a “Monero chain unhealthy” header badge with the
reason and recovery advice. It also fails `./pithead doctor` (the Monero sync check prints the
peer counts and last-block age) and adds a `monero chain` line to `./pithead status`.
Each condition sends a `node_down`-toggle alert and a recovery note. A measured height stall
alerts and recovers even while peer counts are unavailable; only the peerless edge needs visible
counts. Remote and unreachable nodes have no chain verdict. The container's `docker inspect`
health becomes `unhealthy` after 600 seconds without outgoing peers
(`MONERO_HEALTH_PEERLESS_SEC`) or 30 minutes without height progress; it still prints its peer
counts, so the card keeps reading them. A local monerod whose verdict stays peerless for five more
minutes, while Tor reports healthy, is restarted by the dashboard (#4076), and so is one whose
height has stopped moving while its target height sits above it — a node wedged mid-sync behind
live outgoing peers (#4076). The stall trigger acts only while Tor is PROVEN: the container reads
healthy (bootstrapped 100%) and Tor's own healthcheck reports `status/circuit-established` for five
consecutive minutes (the same `State.Health.Log` channel the peer counts travel on; a missing or
malformed circuit line is no reading, never a proven Tor). Its stall clock starts when Tor becomes
proven, so a height frozen through a Tor outage is never counted and never fires at the moment Tor
recovers. The stall threshold is 10 minutes, or 30 minutes until the dashboard has seen this monerod run
report itself synchronized (initial sync, and again after a restart) or while the target sits more
than 72 blocks above the height; the trigger reads the target height `get_info` reports only while the node is not
synchronized, so a node that stays synchronized while wedged is not seen by it (the 30-minute
height verdict still alerts); it never fires while the height is advancing. A
peer gap shorter than 90 seconds pauses the stall clock without resetting it and never fires the
trigger; after a longer gap the clock starts afresh. Before a stall restart the dashboard records
the height, target height and peer counts — and nothing else — in the log line and the audit row.
Neither trigger ever restarts P2Pool or touches chain data.
All three monerod restarters — the peerless watchdog and stall trigger, and the tor healer's own
cycle after its Tor restart (#972) — draw on one shared budget: restarts are spaced at least 30
minutes apart, capped at three per rolling 24 hours, logged
(`Restarting monerod to re-dial its peers through Tor`) and recorded in the audit log. At the cap
the dashboard logs once that it has stopped, and the manual fix stays:

```bash
./pithead restart monerod
```

Only a running local monerod is cycled: a stopped one (held by the LAN-access guard on a DIY host, see #2749)
is never started, and a remote node is never touched. The cap and spacing are held in the dashboard's
memory, so a dashboard restart clears them.

The clocks start when the dashboard first sees the node and again whenever it stops answering, so
a dashboard restart or a monerod restart never reads as a stall; a node that does not answer shows
no verdict here, because the node-down alert already covers it. With `monero.mode: remote` the peers of the remote node are not visible to this stack, so the
card says so and gives no verdict.

**Tari node stuck or forked.**
A running Tari node can stop following the chain while every healthcheck stays green: the process
lives, its gRPC answers and P2Pool's merge-mine channel reads READY, so every merge-mined Tari
block is built on a stale tip (#2464). The dashboard judges the node on three signals: its tip
unchanged for 30 minutes, 0 peer connections for 10 minutes, and its height more than 50 blocks
behind a public explorer fetched through Tor once an hour (`tari.explorer_url`). One signal turns
the Tari status amber with the reason; two, or explorer lag on its own, turn it red, fail
`./pithead doctor`, add a line to `./pithead status` and send an alert. Only a height above the best
one seen counts as progress, so a reorg or a rewound node does not reset the 30-minute clock, and
neither does an unreachable node. A reading without a peer count restarts the 10-minute clock.
These verdicts only report: they restart nothing and P2Pool keeps merge-mining against the node, so
Tari work stays wasted until you recover the node. The one automatic step is the `peerless-tari` Tor
reset described above, when `tor.auto_heal` is on. Monero mining is not affected. Recover in this order:

1. **Restart the node.** Do not restart it while it is migrating its database after an upgrade
   (its gRPC answers only once the migration finishes, #2593):

   ```bash
   ./pithead restart tari
   ```

   A restart clears the node's list of rejected blocks. That list is what locked out the canonical
   chain in #2465: the node banned every peer that served it. Catch-up then takes minutes, and the
   status returns to green once the tip moves again with peers connected and the explorer lag is gone.
2. **Still red after a restart or two**: likely a chain fork or an upgrade required. A node on the
   wrong side of a hard fork rejoins the same dead branch after every
   restart. Check the Tari release notes for a required upgrade first. A node that followed a dead
   branch past a fork height has to be rewound below it before it can sync; #2618 covers that
   rewind for the 350,000 fork.
3. **Resync from scratch** as the last resort: stop the node, move its chain data away (`tari.data_dir`,
   `./data/tari` by default) and start it again. Over Tor this takes days. `tari.clearnet_initial_sync:
   true` cuts it to hours at the cost of exposing the host's IP to Tari peers while it runs (see
   [Privacy](privacy.md#optional-clearnet-initial-sync-off-by-default)).

**The dashboard data looks broken and you want a clean slate.**
`./pithead reset-dashboard` wipes and recreates the dashboard and P2Pool data. This is
**destructive**: it drops P2Pool sidechain state and dashboard history (blockchains and wallets are
unaffected). Targets come from `DASHBOARD_DATA_DIR` and `P2POOL_DATA_DIR` in the live
`.env`, including absolute paths with spaces. Directory values containing CR or LF are refused
before containers stop or data is removed, including encoded line breaks in quoted `.env` values.
Pass `-y` / `--yes` to skip the confirmation prompt.

---

## For developers

- **Run the test suites locally** (mirrors CI): `make test`, or individually `make
  test-dashboard`, `make test-stack`, `make test-compose`, `make lint`.
- **Dashboard development**: see [`dashboard/README.md`](../dashboard/README.md) for
  the package layout, local dev setup, and the hermetic test suite.
