# Configuration

`config.json` is the stack's only config file. `./pithead setup` writes a minimal one, asking only
for what only you can answer plus a few high-level shape questions — see
[Getting Started › Run setup](getting-started.md#3-run-setup) for the exact list. Everything else
keeps its default below; edit `config.json` directly for anything the wizard doesn't ask. To change
the stack afterward, edit `config.json` and run `./pithead apply`.

Every JSON object must have unique keys, including nested objects and objects in arrays.
`setup`, `apply`, `up`, and dashboard configuration previews refuse duplicate keys and name
their path. Dashboard control requests return HTTP 400 with the duplicate or placeholder path;
malformed JSON returns `Body must be JSON.` without parser or exception details.
Edit the existing block when adding settings. Every string value beginning with
`PASTE_` or `YOUR_` (case-insensitive) is a placeholder and is refused, including secrets,
hosts, and optional fields. Replace it with a real value, or omit the key to use its default.
The host checks raw config before refreshing the dashboard’s masked copy. Invalid input
replaces the editor prefill with a path-only refusal and removes cached worker read credentials;
the Configuration view shows that refusal until valid config is rendered again.

## Profiles

The top-level `profile` selects a coordinated set of privacy and performance defaults:

| Profile | Local node sync | P2Pool peers | Outbound services | Worker API auth |
|---|---|---|---|---|
| `performance` | clearnet | clearnet | Tor | none |
| `balance` | Tor | Tor | Tor | none |
| `privacy` | Tor | onion-only | Tor | generated token |

An absent `profile` means `balance`. Explicit values for governed keys always win over the
profile. Selecting a profile in setup or the Configuration view clears its governed overrides so
the preview shows the effective profile values; unrelated Advanced settings remain unchanged.
The profile does not change dashboard onion access, remote-node access, dashboard security, or
whether the dashboard is enabled. Status reports the profile or Custom when governed overrides
differ; if configuration is missing, it reports the profile as unavailable.

All profiles keep `--no-upnp` enabled. The privacy profile also sets P2Pool's
`--no-clearnet-p2p`; an explicit `p2pool.clearnet: true` override wins and restores clearnet
peering. Inbound onion peering remains available: Privacy uses a source-restricted Tor
service bridge on the existing P2Pool peer port, without a host or LAN publish. RPC and stratum
are never forwarded by that bridge.

## The minimal config

Only the Monero payout address is required for a new install. Tari merge-mining is off;
enabling it also requires a Tari payout address. The Monero node runs locally, on the `mini`
pool, with a secure dashboard and generated internal RPC credentials.

The DIY starter file is [`config.minimal.json`](../config.minimal.json):

```json
{
  "tari": {
    "mode": "off"
  },
  "xvb": {
    "enabled": false
  },
  "dashboard": {
    "tari_required": false,
    "host": "auto"
  },
  "local_miner": {
    "enabled": false
  },
  "monero": {
    "wallet_address": "your_monero_wallet_address"
  },
  "profile": "balance",
  "p2pool": {
    "stratum_password": ""
  }
}
```

The appliance image ships [`config.minimal.appliance.json`](../config.minimal.appliance.json)
as `config.minimal.json`. It uses the appliance values below. Both starter files explicitly
pin these new-install choices.

The starter configuration has no [stratum password](workers.md#authentication). The appliance
setup wizard asks **Enable stratum password?**, default off; `./pithead setup` does not ask.
Choose Yes to generate a password; set `p2pool.stratum_password` to `"auto"` or a chosen value to enable it later. Upgrades and
restores keep the current setting and saved generated secret.

The shared defaults table is
[`defaults.json`](../dashboard/mining_dashboard/config/defaults.json). It contains every
reference key, the appliance overlay, the profile rows, the tier of each key and the 2.1.0 migration inputs. The CLI,
browser prefill and submit, and no-JavaScript form use this table. Run
`python3 scripts/build-config-defaults.py` after editing it; `make pithead` checks its
CLI, reference and minimal-config exports for drift.

| Key | New DIY install | New appliance install |
| --- | --- | --- |
| `tari.mode` | `off` | `off` |
| `xvb.enabled` | `false` | `false` |
| `dashboard.tari_required` | `false` | `false` |
| `dashboard.host` | `auto` | `pithead` |
| `local_miner.enabled` | `false` | `true` |

An absent key reads the table default, so the parser, the dashboard and the editor agree.
Configs written by 2.0.0 are migrated first; see [Upgrading from 2.0.0](#upgrading-from-200).
The reference table below lists each key's new-install default.

### Removed in 2.1.0

`./pithead apply` migrates a 2.0.0 config in place, backs nothing up, and prints one warning that
names what changes.

| Removed key | Replacement |
|---|---|
| `telegram.enabled` | Delivery exists when `telegram.bot_token` and `telegram.chat_id` are both set |
| `telegram.events.*` (27 switches) | `telegram.level`: `off`, `critical`, `important` or `all`. The migration picks the level whose alert set differs least from your switches (ties go to the more verbose; credentials without `enabled: true` map to `off`). The payout-wallet change and clearnet-exposure alarms have no switch. |

> The string `"auto"` means "let the stack pick the default": a default path, the machine's
> hostname, a derived donor id, and so on.

---

## Upgrading from 2.0.0

The first apply, render, appliance boot render or restore that reads a config stamped below
2.1.0 and carrying no `profile` migrates it before anything else reads it. The old file is kept
as `config.json.bak-2.0` (mode 600, same owner); the new file is written atomically. A dry run,
a config stamped 2.1.0 or later, and a config that already has `profile` are never changed. If
the backup or the write fails, the apply stops and the original file is untouched.

1. `profile` is inferred from the 2.0.0 effective value of every governed key (an explicit value,
   or the 2.0.0 default when absent). A profile is chosen only when every governed key matches
   its row, with any non-empty stratum password or worker token matching `auto`: a config that
   sets the clearnet, firewall and Tor keys the way Performance does becomes `performance`, one
   shaped like Privacy becomes `privacy`, and anything else becomes `balance` with its explicit
   values kept. A partial match is never promoted, because Performance keeps clearnet open after
   an initial sync finishes and Privacy turns off clearnet inbound peering.
   `donation.tor` joins the match only when the file sets it explicitly: 2.0.0 had no project
   donation, so an absent value never blocks a profile. It is written as `true` when
   `donation.enabled` is `true` and the chosen profile would select the direct route.
2. Every governed or default-changed key that is absent and whose 2.0.0 value differs from the
   chosen profile or the new default is written out with its 2.0.0 value, so the running stack
   does not change: `tari.mode` `local`, `xvb.enabled` `true`, `dashboard.tari_required` `true`,
   `tor.auto_heal` `false`, and on appliances `local_miner.enabled` `false` and
   `dashboard.host` `auto`. Explicit values are never touched.
3. The one deliberate difference is Privacy: a config inferred as `privacy` also gets the
   profile's Tor-only inbound peering for P2Pool.

No key is removed by this migration, so there is nothing to warn about. The next table lists
keys that later 2.1.0 changes drop; each drop warns once when the config is applied.

| Removed in 2.1.0 | Replacement |
| --- | --- |
| _none yet_ | |

Each key has one tier in the defaults table: Essential (at most 15, also written to
[`config.core-keys.json`](../config.core-keys.json)), governed by the profile, automatic (hidden
but overridable), alert level, machines, or Advanced (everything else).

## Changing settings later

1. Edit `config.json`.
2. Run `./pithead apply`.

`apply` is safe to run anytime:

- It previews what will change, diffing your edited `config.json` against the running configuration.
  A P2Pool pool switch warns that the sidechain re-syncs and the PPLNS window resets. A routing-only
  edit describes proxy routing, DNS and peer visibility; it keeps the selected sidechain. The
  clearnet exposure and subnet-topology warnings still apply to their respective settings.
- It prompts to confirm before anything disruptive: switching the Monero node local↔remote, switching
  `tari.mode` between `local`, `remote` and `off`, toggling pruning, changing a payout address,
  exposing the RPC to your LAN, or moving a data directory. For a Monero or Tari payout-address
  change, type the last 8 characters of each new address. A wrong suffix or missing input cancels
  the apply; `-y` skips confirmation for scripting.
- It regenerates the `.env`, Caddy, and Tari configs and recreates only the containers that need it.
  Enabling or disabling payout confirmation does not restart Tor; its onion services follow the
  local Monero and Tari node modes.
- It does not touch GRUB or rotate the proxy token. It re-provisions Tor only when a node switches
  remote→local, to mint the inbound onion that remote mode never provisioned. If nothing changed, it
  does nothing.

```bash
# edit config.json, then:
./pithead apply        # shows the changes and asks before disruptive ones
./pithead apply -y     # skip the confirmation prompt (for scripting)
```

For example, to switch P2Pool from `main` to `mini`, or to flip the dashboard from HTTPS to
plain HTTP, edit `config.json` and run `./pithead apply`.

---

## Setup vs. day-2

`./pithead setup` and the dashboard's first-run web wizard collect the Monero payout address,
Monero node mode, Tari mode and related Tari details when enabled, plus the other first-run choices
listed in [Getting Started › Run setup](getting-started.md#3-run-setup). They do not ask for a pool
tier or dashboard login choice. New installs inherit the `mini` pool default and generate a random
32-character alphanumeric dashboard password shown once in the final handoff. The DIY setup never
asks for a hostname and uses the machine's own, unless `dashboard.host` is set; the appliance
wizard keeps its machine-name question. To run without dashboard login, explicitly set
`dashboard.auth.password` to an empty string in **Advanced** or `config.json`; the setup flow does
not offer a no-login prompt. Tari merge-mining is an opt-in beta, so new installs default it off:
a blank Tari wallet at `./pithead setup` leaves it off, and only the browser wizard keeps it on
when an existing Tari data disk is there. The wizards write `dashboard.tari_required: false`
and `xvb.enabled: false` without asking. Fast initial sync is opt-in and applies to every locally
run chain; it warns that your IP is exposed to the Monero network and, when Tari runs locally, the
Tari network until initial sync finishes. These are explicit new-install choices shared with the
starter configs; upgrades and restores keep their 2.0.0 behavior through the
[migration](#upgrading-from-200). Every other key in
[`config.reference.json`](../config.reference.json) is day-2: not asked by either wizard,
deliberately out of scope for a first run. Set it by editing `config.json` directly (then
`./pithead apply`) or through the dashboard's config editor once the stack is up. Examples include
stratum TLS and the stratum password (`p2pool.stratum_tls`, `p2pool.stratum_password`), onion
client authentication (`dashboard.onion.client_auth`), the rest of the XvB raffle settings (`xvb.*`
including `xvb.enabled`), energy pricing (`dashboard.energy.*`), and notification webhooks
(`notifications.webhooks`).

The web wizard leaves both payout-address inputs empty on a new machine; the example strings in
`config.reference.json` are documentation, not saved answers. Questions with two to four answers
show every answer as a radio choice. The target-disk inventory remains a select list.

---

## Configuration reference

> **(beta in 2.0.0)** marks an optional feature that is off unless you turn it on; a defect seen only
> with it enabled may ship as a known issue (see the [changelog](../CHANGELOG.md)).
>
> Only `monero.wallet_address` is always required; `tari.wallet_address` is required unless
> `tari.mode` is `off`, which merge-mines nothing and so needs nowhere to be paid. Settings below
> are optional and have defaults. Add a setting only when you want to change its behavior. Editing `config.json`
> changes nothing by itself — run `./pithead apply` afterward (see
> [Changing settings later](#changing-settings-later)).

`config_version` is a read-only host stamp, not a setting. After successful non-dry validation
(apply, setup or boot render), the host writes the release `X.Y.Z` from `VERSION`, without a
prerelease or build suffix. An equal stamp leaves the file untouched; a dry run never stamps.
An absent stamp means 2.0.0. Configuration versioning starts at 2.0.0, with no 1.x migrations.
A failed stamp write warns and validation continues. `pithead backup` validates first, so it
stamps before archiving. On the appliance, `pithead-boot` holds `config.json.stamp-deferred` in `/data/pithead` from the start of each boot until the slot commits, and no stamp is written meanwhile, so an update that falls back leaves the stamp the previous version wrote. A boot that never commits leaves the marker, and the stamp waits for the next committing boot.

A newer stamp is kept. Apply, render and boot show a warning; the media, pre-seed, firstboot and
restore validators discard warnings on success. Pre-seed rewrites an older stamp. Both restore
doors refuse a newer backup before promotion: update to that version or later, then restore.
The dashboard hides the stamp; only a newer stamp shows a warning that saving is blocked while
unknown settings remain.
Dashboard form, JSON editor, control API and USB edits ignore this key; previews, diffs and
recent changes omit it. The appliance wizard drops it and the host stamps the result.

| Key | Baseline | Meaning |
|---|---|---|
| `config_version` | `2.0.0` | Release that last validated and stamped the file; hidden and not editable in Configuration. |

The table below has ~90 keys across 14 sections — every leaf key of
[`config.reference.json`](../config.reference.json) — most of it you'll never touch. A handful of keys
are **core**: wallet addresses, `monero.mode`, `p2pool.pool`, the dashboard login and host, and
`workers.list` — the group `./pithead setup` asks about, apart from `workers.list` itself, which the
wizard never prompts for (see
[Getting Started › Run setup](getting-started.md#3-run-setup)) and, if `dashboard.control.enabled`
is on, the group the dashboard's [Configuration view](dashboard.md#configuration-view) pins at the
top of its form. Both read the exact same list, [`config.core-keys.json`](../config.core-keys.json)
— there's only ever one shortlist to keep in sync with this table, not two.

Below the core group, the Configuration view and `config.reference.json` follow the same
operator-purpose order: **Mining, Payouts, Monero node, Tari node, Workers, Dashboard & access,
Notifications, Energy, Alerts, Advanced**. Each group says in one line what its settings affect.
Every setting apart from the read-only version stamp belongs to one of those named groups; the frontend test fails if a new key
would otherwise fall into an unlabeled catch-all.

Ordinary settings apply after the preview. Disruptive settings also require typed `APPLY`.
Settings that redirect traffic, funds, control, authentication, or other sensitive behavior
require the signed-in dashboard operator to confirm the change in the preview; a disruptive change
also needs `APPLY` typed, and a payout change needs the final eight characters of each new address,
which the host re-checks against the staged file. These are typo protection and deliberate
friction, not a second identity — a signed-in session that can set a field can also fill the
confirm box. The Telegram approval that once sat here was removed in #2076. The preview shows full
old and new non-secret values, while credentials and capability URLs stay masked and never echo
back after commit. The Tari explorer URL, and a worker API auth value other than `none`, `name` or
`token`, are named as changed without the value. No setting is refused from the dashboard (#2367); `config_version` is the
read-only exception, hidden from the panel. The high-consequence ones
warn in the form and name their cost again in the host preview before you confirm: the dashboard
password; and the Telegram bot token, chat id and Healthchecks ping URL, where a wrong value stops
delivery or sends alerts and pings to an unintended destination. The wallet-changed and
clearnet-exposed tamper alarms, the detection controls for the sensitive changes this section
permits, are always on at every alert level and have no switch.

The fields #2367 names are all reachable from the panel. Each gate is in the table below: most
sit behind the confirmation above, while `telegram.level` commits directly.

| Field | Exposed how | Gate |
|---|---|---|
| `telegram.bot_token` | Configuration view, Notifications (masked, blank keeps it); warns a wrong token silences every alert and another bot's token reroutes them | Confirm preview + typed `APPLY` + approval envelope |
| `telegram.chat_id` | Configuration view, Notifications; warns a wrong id stops delivery or sends alerts to another chat | Confirm preview + typed `APPLY` + approval envelope |
| `telegram.level` | Settings page, Alerts; the preview names the alert kinds that start or stop | Direct commit |
| `dashboard.host` | Configuration view, Dashboard & access; warns this is the approval-gated day-two rename (#2236) before confirming | Confirm preview + typed approval envelope |
| `dashboard.auth.password` | Configuration view, Dashboard & access (masked, blank keeps it); warns a mistyped password locks this session out and, on the appliance, also changes the console `root` login. The [preview's Settings page](dashboard.md#dashboard-password-in-the-lean-preview) asks for the current password and the new one twice | Confirm preview + typed `APPLY` + approval envelope (a live login credential change) |
| `healthchecks.ping_url` | Configuration view, Notifications › Healthchecks (masked, blank keeps it); warns a wrong URL stops the pings or pings someone else's check | Confirm preview + typed `APPLY` + approval envelope |

`workers.list` has its own checks. The dashboard can add, repoint, edit, reorder and remove rigs.
Every change needs a typed `APPLY`, and the preview names each added, repointed and removed rig.
A name may not appear twice, and a new or repointed control host may not be this machine or one of
its bridges. A rig that moves to a new address must have its token entered again: a stored token is
never carried to an address you did not give. Removing a rig only stops the dashboard managing it;
the miner keeps running.

When a key is absent from `config.json`, the view uses the value in `config.reference.json` and
labels it `(default)`. That value is also what the renderer applies; a failed apply is called out so
the desired value is not presented as proof of what the still-running services use.

| Key | Default | Description |
|---|---|---|
| **Mining** |  | _Choose how the pool, proxy, local miner, and XvB route mining work._ |
| `p2pool.pool` | `mini` | Which P2Pool sidechain to mine: `main`, `mini`, or `nano`. `mini` (the default) has a lower share difficulty than `main`, so a typical home rig finds shares far more often: smoother, more frequent PPLNS payouts instead of long dry spells. Raise to `main` for high hashrate (large farms); drop to `nano` for a single low-power rig. Setup inherits `mini` without asking. After 24 hours of measured hashrate, the state API suggests nano below 10 kH/s, mini from 10 to below 100 kH/s, and main from 100 kH/s up. These bands are provisional constants in `dashboard/mining_dashboard/config/defaults.json` (`runtime.pool_tier_hps`); no suggestion is shown when the current tier fits, and no automatic switch occurs. |
| `p2pool.stratum_bind` | `0.0.0.0` | Host bind address for the stratum port your rigs connect to (`p2pool.stratum_port`, default `3333`). A single IPv4 address (maps to Docker's port-publish host IP), not a subnet/CIDR. Default `0.0.0.0` reaches the whole LAN with no setup; set a specific LAN IP (e.g. `192.168.1.10`) to limit it to one interface, or `127.0.0.1` to disable LAN access entirely. To restrict which source subnet may connect, use a firewall. See [Connecting Miners › Firewall](workers.md#firewall). |
| `p2pool.stratum_port` | `3333` | TCP port the stratum endpoint your rigs connect to is published on. Default `3333` is the standard path — leave it unless another service already holds the port on the host. Change it and **every rig must repoint** at the new port (RigForge: `pool.port`); `apply` flags the change as destructive because rigs on the old port can't connect until updated. Only the operator-facing published port moves; p2pool's container-internal stratum stays fixed at `3333` (nothing outside the stack touches it). See [Connecting Miners › Non-standard port](workers.md#non-standard-stratum-port). |
| `p2pool.stratum_password` | `""` _(off; new installs get `"auto"`)_ | Password every rig must send to mine through the proxy. Turns the otherwise-open `3333` port into authenticated stratum. `""` (the fallback for an absent key, which is what pre-#208 installs have) = no password, any rig may connect. `"auto"` = generate a random secret once and keep it stable (shown on the one-time setup hand-off and in the dashboard's **Connect a miner** block, and stored in `.env`); set it as each rig's stratum `pass` — the wizard and `config.minimal.json` write this for every new install. Any literal string of 1–128 characters drawn from `A-Z a-z 0-9 . _ : @ -` = use exactly that password; anything else (spaces, quotes, `$`) is rejected at `apply`, since the value travels through `.env` onto the proxy's command line. Only devices that know the secret can mine, which also shrinks the worker-name [SSRF](workers.md#authentication) surface. The password is sent in cleartext over stratum, so this is access control ("who may mine"), not encryption. Pair it with `stratum_bind`/a firewall. See [Connecting Miners › Authentication](workers.md#authentication). |
| `p2pool.stratum_tls` | `false` | Serve TLS on the stratum port (#261). Same port, per-connection detection: cleartext rigs keep mining while rigs opt in one at a time (`pools[].tls: true` + pinning the certificate's SHA-256 fingerprint, printed after `apply` and by `status`). The self-signed cert lives under the data root and keeps its fingerprint across upgrades; regenerating it (delete + `apply`) is the rotation. Confidentiality only — pair with `stratum_password` for access control. See [Connecting Miners › Stratum over TLS](workers.md#stratum-over-tls). |
| `p2pool.clearnet` | `false` | Governs outbound P2Pool peer dials. `balance` and `privacy` route them through Tor and disable DNS seed lookups; `performance` keeps persistent clearnet peering for yield. The `privacy` profile additionally passes `--no-clearnet-p2p` so outbound peers are onion-only. An explicit value overrides the profile: `true` restores clearnet peers and DNS seeds, while `false` restores Tor routing. Inbound onion peering is separate and uses a source-restricted Tor bridge on the existing P2Pool peer port; it never forwards host/LAN traffic, RPC, or stratum. See [Privacy › P2Pool outbound peers](privacy.md#p2pool-outbound-peers-165). |
| `proxy.donate_level` | `0` | xmrig-proxy's built-in dev-fee donation to the xmrig developers, as a percentage of submitted hashrate. Defaults to `0`, no donation (xmrig-proxy's own compiled-in default, which the stack now renders explicitly so it's visible rather than invisible). Set an integer `1`–`99` to donate that share to the xmrig devs if you want to support them. This is not the XvB donation; that's the separate `xvb.*` mechanism the optimizer steers, never this dev fee. It is also separate from the [optional project donation](donation.md), which is off by default and hidden until a release publishes a destination. |
| `local_miner.enabled` | DIY `false`; appliance `true` | New installs pin this platform choice; a 2.0.0 appliance config that omits it is migrated to an explicit `false`, so its behaviour does not change. Also mine on the stack host itself with its spare CPU: a RigForge worker co-located on this box, pointed at the stack's own stratum over loopback. `setup` asks about it; `setup`/`up`/`apply` print the pool URL and authentication state, or state that no password is set, including an unchanged apply. Get a configured password from the dashboard's **Connect a miner** block. On the appliance, apply starts or stops the built-in miner in the same invocation without rebooting. On DIY, install and manage RigForge separately. See [Connecting Miners › Mine on the stack host itself](workers.md#mine-on-the-stack-host-itself). |
| `xvb.enabled` | `false` | **(beta in 2.0.0)** Enable XMRvsBeast bonus-round hashrate switching. Both setup wizards write `false` for a new install without asking; enable it later from the Configuration view. Upgrades pin `true` for existing configs. |
| `xvb.url` | `eu.xmrvsbeast.com:4247` | XMRvsBeast pool endpoint. |
| `xvb.donor_id` | `auto` | XvB donor id. `auto` = the first 8 characters of your Monero address. |
| `xvb.donation_level` | `auto` | Donation tier to target: `auto` (the highest tier your hashrate can sustain) or a specific tier: `donor` (1 kH/s) / `vip` (10 kH/s) / `whale` (100 kH/s) / `mega` (1 MH/s), where the figure is the donation hashrate you must hold on both your 1h and 24h averages. A specific tier is honored even if your hashrate can't hold it; the dashboard shows a warning badge in that case. (The `vip` tier is a donation level, not the dashboard's separate Raffle Eligible status; see [Architecture › Algorithmic switching](architecture.md#algorithmic-switching).) |
| `xvb.tor` | `true` | Routes XvB donation traffic through Tor when enabled. `performance` selects direct egress; `balance` and `privacy` select Tor. An explicit value overrides the profile. XvB stats, raffle, and winners requests always use Tor, whatever the profile; inbound onion access remains separate. See [Privacy › XvB donation mining](privacy.md#xvb-donation-mining-166). |
| `donation.enabled` | `false` | Project donation opt-in. Ships disabled and has no mining effect until the donation feature is available. Changes require typed `APPLY`. |
| `donation.percent` | `0` | Decimal from 0.1 to 10 (for example 0.1, 0.25 or 2.5). `0` is accepted only while `donation.enabled` is `false`; enabling donation needs a share of at least 0.1. Values below 0.1, above 10 or non-numeric are refused. Changing it requires typed `APPLY`. |
| `donation.tor` | `true` | Route project donation mining over Tor when available. `performance` selects direct routing; `balance` and `privacy` select Tor. An explicit value overrides the profile. Choosing `false` exposes this host's IP to the project endpoint; changing it requires typed `APPLY`. |
| `xvb.standby.source` | `""` (off) | Backup-stack warm standby for a two-host failover pair (same wallet, workers listing both hosts in `pools[]`). Set this on the **backup** to the **primary** dashboard's read-only `/api/xvb-standby` URL (its onion, e.g. `https://<primary-onion>/api/xvb-standby`, or a LAN address like `http://192.168.1.10:8000/api/xvb-standby`). The backup periodically pulls the primary's XvB controller state and holds it as standby, so when your fleet fails over the donation split resumes warm instead of cold-ramping for hours. One-way and inert by default; the backup never donates while it has no workers. The URL may carry the primary's dashboard basic-auth (`https://user:pass@…`), so it is treated as a secret (owner-only `.env`, masked in the config editor). An `.onion` source is fetched over Tor and a LAN source dials direct — neither adds a new clearnet egress. |
| `dashboard.tari_required` | `false` | Whether Tari is required for mining. Monero is always required: sustained loss of every usable configured Monero node stops `xmrig-proxy` so workers fail over to their backup pools, and the miner waits for the primary Monero node’s initial sync. A backup is usable only when that individual node passes authenticated RPC, the ZMQ publisher handshake and sync checks. `true`: the first mining release also waits for Tari’s initial sync. Enabling or re-pointing Tari on an already-mining machine preserves its earned release and shows Tari syncing in its card; merge-mining starts when Tari has synced. A transient unavailable sample of the unchanged Monero endpoint does not re-hold mining; sustained loss of all usable Monero nodes uses worker failover. A Monero endpoint change or setup restore re-arms the full hold. Fifteen minutes of unreachable local or remote Tari RPC rejects workers until both required nodes are confirmed healthy. This costs Monero revenue during a Tari-only outage, although p2pool could keep mining Monero. `false`: keep accepting workers through Tari outages, start mining once Monero is synced, and show Tari’s sync progress in the normal dashboard. Live startup, migration and syncing states alert but never reject workers. Tari-down alerts fire regardless of this flag. Tari’s panel reports its health either way. |
| `dashboard.fail_closed` | `false` _(off)_ | Whether an **unrecoverable** dashboard health failure holds the miner, not just alerts (#490). The dashboard is an observability layer, not the mining datapath (`xmrig-proxy` → `p2pool` → `monerod` runs independently of it), so the default (`false`) is alert-only: a loud Telegram/Healthchecks alert plus a dashboard badge, and mining keeps running. `true` reuses the same hold the sync gate uses (stops `p2pool` and `xmrig-proxy`) the moment one of two narrow conditions hits, and starts them again once it clears — no restart needed: the dashboard's SQLite database failed to self-heal after its own auto-recovery attempt (disk full, permissions — see `db_reset` in [Dashboard › Node status & failover](dashboard.md#node-status--failover)), or the `dashboard` container itself is crash-looping. A transient write blip, a slow query, or a single failed external fetch never trips it — only these two genuinely non-transient failures do. Set it `true` only if a stale dashboard is a bigger risk to you than a held miner; a false positive here idles the fleet. |
| **Payouts** |  | _Set payout destinations and the read-only wallet data used to confirm payments._ |
| `monero.wallet_address` | _required_ | Your Monero payout address. Use a dedicated mining wallet because P2Pool payout addresses are public ([P2Pool's guidance](https://github.com/SChernykh/p2pool/releases/tag/v4.19)). Must be a primary/standard address (starts with `4`, 95 chars). Subaddresses (`8…`) and integrated addresses are not supported: p2pool pays via coinbase, which can't send to them, and XvB credits by this address. A wrong type mines but is never paid. The address's built-in checksum is verified too — a single mistyped character fails it, and p2pool crashes on such an address instead of mining. `setup`/`apply` reject both, and `doctor` flags them. |
| `monero.view_key` | _empty_ | **(beta in 2.0.0)** The private **view** key for `monero.wallet_address`, to confirm payouts on-chain. When set, the stack runs a view-only `monero-wallet-rpc` against your local node, or against `monero.remote` when `mode` is `remote`, and the dashboard shows confirmed payouts beside the earnings estimate (see [Dashboard › Payout confirmation](dashboard.md#payout-confirmation)). **Security:** a view key can scan but never spend — yet it reveals every incoming amount and its timing to anyone who can read `config.json`/`.env`, so it is handled like `node_password` (never logged or echoed, kept in the owner-only `.env`, masked in the Configuration editor, and replaceable there only behind typed `APPLY`, and delivered to the container as an owner-only host file, `data/monero-view-key.secret`, bind-mounted read-only, so its value never shows in `docker inspect` or a Quadlet unit's environment). With `mode: remote` the remote node's operator sees the wallet's scan requests and can hide or misreport payouts; Privacy scans only through Tor, which cannot reach a private address, so it refuses this with a remote node ([Dashboard › Payout confirmation through a remote Monero node](dashboard.md#payout-confirmation-through-a-remote-monero-node)). Empty (the default) leaves the feature off — nothing new runs. Apply checks that the private view key belongs to the configured address. Changing the address/key pair opens a separate wallet and keeps the previous one; reverting reopens its saved scan progress. Where to find it in the Monero GUI wallet or `monero-wallet-cli`: [Dashboard › Getting your view keys](dashboard.md#getting-your-view-keys). |
| `monero.payout_scan_height` | `auto` | Block height the view-only wallet starts scanning from on first creation (#381). `auto` = the local node’s current height minus 100 blocks (about 200 minutes), clamped to zero. An unavailable node stops creation instead of falling back to genesis. Set `0` to scan the full history (hours). The wallet limits parallel work to one worker under its fixed 2 GiB memory ceiling; startup or catch-up can still fail if wallet data needs more memory. Set a later height to skip older payouts and shorten the first scan. Only affects the first wallet creation; ignored once the wallet file exists. The Monero GUI shows it as **Wallet restore height** (see [Dashboard › Getting your view keys](dashboard.md#getting-your-view-keys)). |
| `tari.wallet_address` | _required unless `tari.mode` is `off`_ | Your Tari (Minotari) payout address, in either the base58 or the emoji form (single or dual, embedded payment id supported). Both forms carry a built-in checksum, and it is verified — a single mistyped character fails it, which otherwise means merge-mine rewards silently lost. A checksum-valid address for a Tari testnet is rejected too: the stack mines mainnet. `setup`/`apply` reject both cases. |
| `tari.view_key` | _empty_ | **(beta in 2.0.0)** The private **view** key for the Tari payout address, to confirm merge-mine payouts on-chain (#462, the Tari sibling of `monero.view_key`). When set, the stack runs a view-only `minotari_console_wallet` against your local Tari node and the dashboard shows confirmed Tari payouts beside the time-to-block estimate (see [Dashboard › Payout confirmation](dashboard.md#payout-confirmation)). Requires a dual-key address (Tari Universe’s default); a single-key address carries no public view key to validate confirmation. Apply checks the private view key and derives the public spend key from the address. Mining to a single-key address remains supported without confirmation. **Security:** a view key can scan but never spend — yet it reveals every incoming amount and its timing to anyone who can read `config.json`/`.env`, so it is handled like `node_password` (never logged or echoed, kept in the owner-only `.env`, masked in the Configuration editor, replaceable there only behind typed `APPLY`, and delivered to the container as an owner-only host file bind-mounted read-only, so its value never shows in `docker inspect`). Each address/key pair keeps its own wallet database; reverting reopens the previous database. Local Tari node only. Empty (the default) leaves the feature off. Where to find it in Tari Universe or `minotari_console_wallet`: [Dashboard › Getting your view keys](dashboard.md#getting-your-view-keys). |
| `tari.spend_public_key` | _empty_ | The **public** spend key for the Tari payout address, shown in Tari Universe's `config_wallet.json` and by `minotari_console_wallet ... export-view-key-and-spend-key` (see [Dashboard › Getting your view keys](dashboard.md#getting-your-view-keys)). Optional: apply derives it from the dual-key `tari.wallet_address`. An explicit value must match the address. Public, not a secret. |
| `tari.payout_scan_birthday` | `auto` | Where the view-only Tari wallet starts scanning on first creation (#462). Unlike Monero's block-height restore point, a Tari birthday is **days since 2022-01-01** (Tari's wallet birthday; Tari Universe's `wallet_birthday` works as-is), no later than today; a larger value is refused. `auto` = today when the wallet is first made, so it tracks payouts forward without rescanning from genesis. Set an earlier day to backfill older payouts (slower first scan). Only affects the first wallet creation; ignored once the wallet exists. Tari Universe keeps it as `wallet_birthday` in `config_wallet.json` (see [Dashboard › Getting your view keys](dashboard.md#getting-your-view-keys)). |
| **Monero node** |  | _Choose the Monero node and how Pithead reaches or exposes it._ |
| `monero.mode` | `local` | `local` runs the bundled Monero node; `remote` connects to an external node (see `monero.remote`). |
| `monero.backup_nodes` | `[]` | Ordered fallback Monero endpoints used by P2Pool and sync monitoring when the primary endpoint is unavailable, stuck, or still syncing. Each entry has `host`, `rpc_port`, `zmq_port`, and optional `rpc_login` (`username[:password]`). Ports are explicit; omitted or empty login means no RPC authentication. A nonempty login requires a nonempty username before its first colon. Backups work with either local or remote mode and do not change setup questions. Duplicate `host`/RPC-port/ZMQ-port triplets are rejected. Each endpoint follows the primary node's address rule below. |
| `monero.node_username` / `node_password` | _auto (local)_ | Credentials for the local node's RPC. Leave them blank: on `setup` and on every `apply`, the stack fills in anything missing (username `admin`, a random alphanumeric password) and writes the values back into `config.json`, so they stay stable and you can see what was set. Used inside the stack (monerod, p2pool, and the dashboard, which reads the node's `get_info` for sync status) — and, once `monero.rpc_lan_access` is on, these are also what an external wallet must present to the node's RPC; see [Connecting a Wallet](wallets.md). Set these yourself only for a remote node that requires RPC auth; a remote node without RPC auth leaves both fields empty. |
| `monero.prune` | `true` | Prune the Monero blockchain to save disk space. The dashboard's Monero panel shows the resulting Pruned/Full mode and the node's on-disk DB size, so you can spot a config-vs-data mismatch when reusing a chain. A pruned node still confirms payouts — coinbase outputs are never pruned. |
| `monero.clearnet_initial_sync` | `false` | Controls initial sync for the bundled node. `performance` selects clearnet sync and keeps the local node on clearnet after sync; `balance` and `privacy` select `false`, leaving node P2P on Tor. An explicit value overrides the profile. With `monero.mode: remote`, this flag is forced false and has no effect because no local daemon runs. Full threat model: [Privacy › Profile-controlled initial sync](privacy.md#profile-controlled-initial-sync). |
| `monero.rpc_lan_access` | `false` | `true` publishes the node's RPC on the LAN for wallets on other machines; default is localhost-only. LAN means the source address: see [LAN-only sources](#lan-only-sources). See [Connecting a Wallet](wallets.md) for the credentials, the address to use, and the security tradeoffs. |
| `monero.zmq_lan_access` | `false` | `true` publishes the node's ZMQ block-notification feed (`18083`) on the LAN. With `rpc_lan_access`, this is the serving side of `monero.mode: remote` — a remote P2Pool needs both RPC and ZMQ. ZMQ has no authentication: trusted networks only, and only LAN sources can connect (see [LAN-only sources](#lan-only-sources)). In `local` mode the port is published either way — on `127.0.0.1` while this is `false` — so free `18083` on the host if something else holds it, or the container won't start. Ignored in `remote` mode (no bundled node runs). |
| `monero.remote.host` / `rpc_port` / `zmq_port` | — / `18081` / `18083` | Primary remote node connection details (used when `mode` is `remote`). `host` must be a private IP address; see [Connecting to a remote Monero node](#connecting-to-a-remote-monero-node). These fields and `node_username` / `node_password` are changeable from the dashboard's Configuration view behind a typed `APPLY`. Before committing an endpoint or login change, the host authenticates to the staged endpoint with the staged login ([#1888](https://github.com/p2pool-starter-stack/pithead/issues/1888)). On a local node, changing either login field preserves its masked partner and applies the pair together to monerod, P2Pool and the dashboard. Credentials stay masked in previews, and a changed endpoint needs an explicit replacement login. |
| **Tari node** |  | _Choose the Tari node and how Pithead reaches or exposes it._ |
| `tari.mode` | `off` | **(beta in 2.0.0)** `local` runs the bundled Tari base node; `remote` merge-mines against an external one (see `tari.remote` and [Remote Tari node](#remote-tari-node)); `off` declines Tari altogether: no Tari container, no `--merge-mine` arguments to P2Pool, and no Tari payout address needed. Both setup wizards write the key explicitly ([#1916](https://github.com/p2pool-starter-stack/pithead/issues/1916)): `./pithead setup` derives it from the Tari wallet answer (blank is `off`, an address is `local`), and the browser wizard asks it outright and offers `off` on Enter, because Tari merge-mining is an opt-in beta. The exception is a browser-wizard reinstall that keeps its data: when the data disk already holds a Tari chain (the booted appliance wizard measures `./data/tari` against half the Tari budget; the installer treats the data-wipe option on a disk with an existing install as keeping its chains), Enter keeps `local`. Every new-install path writes `dashboard.tari_required: false`. Changeable from the dashboard's Configuration view behind a typed `APPLY` ([#1929](https://github.com/p2pool-starter-stack/pithead/issues/1929)) — switching to `off` stops the node and the merge-mining but **keeps the chain data on disk**, so switching back resumes instead of re-syncing. On an already-mining machine, enabling or re-pointing Tari keeps Monero mining while Tari syncs; merge-mining starts automatically when it is ready. First install still waits for both required chains. Switching a machine that has no `tari.wallet_address` to `local`/`remote` needs that address too, which is an approval-step change. A 2.0.0 config that omits this key is migrated to an explicit `local`, so upgrading never silently stops merge-mining; a config stamped 2.1.0 or later that omits it means `off`. With mode `off`, previews describe endpoint and clearnet-sync changes as inactive; the mode-off confirmation retains existing chain data. Enabling local Tari with a stored clearnet-sync choice shows its exposure warning. |
| `tari.clearnet_initial_sync` | `false` | Controls initial sync for the bundled node. `performance` selects clearnet sync and keeps the local node on clearnet after sync; `balance` and `privacy` select `false`, leaving node P2P on Tor. An explicit value overrides the profile. With `tari.mode: remote` or `off`, this flag is forced false and has no effect because no local daemon runs. Full threat model: [Privacy › Profile-controlled initial sync](privacy.md#profile-controlled-initial-sync). |
| `tari.explorer_url` | `https://textexplore.tari.com/?json` | The public Tari tip the verdict compares against, fetched through Tor once an hour. It is the one reference that is not the node's own opinion, so it is what catches a node on a dead fork. The URL must return the text explorer's JSON (`tipInfo.metadata.best_block_height`). Blank turns the reference off. A failed fetch keeps the last good tip for up to two explorer intervals (dropped when the last good one is older than two intervals), so it still contributes during brief outages but never produces a false red. See [Privacy](privacy.md). |
| `tari.remote.host` / `grpc_port` | — / `18142` | Remote Tari base node connection details (used when `tari.mode` is `remote`). Changeable from the dashboard's Configuration view behind a typed `APPLY`, and only if the host can reach the new endpoint ([#1888](https://github.com/p2pool-starter-stack/pithead/issues/1888)). See [Remote Tari node](#remote-tari-node). |
| `tari.grpc_lan_access` | `false` | `true` publishes the local Tari base node's gRPC (`18142`) on the LAN — the serving side of `tari.mode: remote`, so other stacks can merge-mine against this node. It's for merge-mining by another stack, not for wallets: connecting a wallet to the bundled Tari node isn't a supported use case (the node's gRPC allowlist drops the wallet/transaction and UTXO/kernel search calls). The gRPC is plaintext and unauthenticated: trusted networks only, and only LAN sources can connect (see [LAN-only sources](#lan-only-sources) and [Remote Tari node](#remote-tari-node)). Ignored in `remote` mode (no bundled node runs). In `local` mode the port is published either way — on `127.0.0.1` while this is `false` — so free `18142` on the host if something else holds it, or the container won't start. |
| **Workers** |  | _Control how rigs authenticate and connect to Pithead._ |
| `workers.api_auth` | `none` | How the dashboard reads each worker's xmrig API. Beyond what the proxy reports, the dashboard probes every connected miner's own xmrig HTTP API (`/1/summary`) for uptime and per-miner hashrate, one configured way, no auto-detection. `none` (default) expects an open, read-only API (xmrig `http.restricted` with no `access-token`), which is what a stock RigForge worker exposes. `name` sends the worker's stratum name as the Bearer token (for miners whose `access-token` equals their name). `token` sends a single shared `workers.api_token` for every worker. A worker whose probe fails isn't dropped: it keeps its proxy-reported hashrate and is badged on the dashboard, with one log line explaining why (so a misconfigured API is distinct from an offline miner). An _adopted_ rig — one whose `workers.list` entry carries a control token — is badged `api ⚠`, the case this key is about; a rig with no token is badged `not adopted` instead — the setup wizard's rig, whose fix is adopting it; a hand-configured miner in that state still wants this key (#1857). Upgrading from a build whose miners set an `access-token`? Set this to `name` (or reprovision the miners to drop the token), otherwise the default no-auth probe `401`s and every worker is badged — `api ⚠` if adopted, `not adopted` if not. |
| `workers.api_token` | `""` | The single shared Bearer token used when `workers.api_auth` is `token`. The `privacy` profile generates it once and keeps it stable in the owner-only `.env`, like the generated stratum password. Ignored otherwise. |
| `workers.api_port` | `8080` | TCP port the worker xmrig API listens on. Omission or explicit `null` uses port `8080`, including endpoint-bound API authentication; the preview labels `null` as `8080 (default)`. Change only if your miners expose the API on a non-standard port. An explicit non-null value must be an integer from 1 to 65535: the dashboard refuses anything else at preview and `pithead apply` refuses it before rendering `XMRIG_API_PORT`. |
| `workers.list` | `[]` | Per-worker overrides: `{name, host?, port?, api_token?, token?, watts?, control_port?, rig_id?}`. Only `name` (the stratum worker name) is required. A per-worker field beats the fleet default, which beats the built-in default; unlisted rigs keep fleet defaults. `api_token` is an explicitly read-only worker-API Bearer for this rig, overriding fleet `api_auth`; it requires an operator-set `host` and is bound to that host and API port in `WORKER_API_TOKENS`. `token` is instead the write-capable RigForge control token: it remains host-only and is never sent by the dashboard probe. RigForge can derive a separate read-only Bearer from it when `host` is set and the token meets the 32-character minimum. `control_port` (default `8082`) is the writable control API port; set it with `host` + `token` for [Worker Inspect](dashboard.md#worker-inspect). `watts` is a manual estimate used by the [energy calculator](dashboard.md#energy--profit) only when the enriched feed has no measured watts. `rig_id` is the rig's 32-character lowercase hex identity id as its RigForge feed reports it (`rigforge.rig_id`); adoption records it. When both the feed and the entry carry ids an id match wins over name and IP; a name or IP match whose ids differ never adopts that record — the row surfaces as an _identity change_ instead of being taken over silently. The id is a lookup hint only: it authenticates nothing (the token remains the sole credential), a wrong id grants nothing, and a rig whose claimed id is unknown answers exactly like a rig whose feed carries no id. Descriptors match by `name`, then by connecting IP against an operator-set `host`, with `rig_id` winning whenever both sides carry one; duplicate names → first-declared wins. The dashboard never sends a configured credential to a miner-controlled host ([SSRF guard](workers.md#per-worker-overrides)). The dashboard can append a rig behind typed `APPLY`, but cannot repoint, reorder or remove entries. See [Connecting Miners › Per-worker overrides](workers.md#per-worker-overrides). `dashboard.workers` was a deprecated alias removed in 2.0.0 (#1832): the first command reading an old config migrates it into `workers.list`, deletes the alias, and keeps `config.json.bak-1x`. A restored 1.x backup is migrated while staged and leaves no `.bak-1x`, because the backup archive is the pre-migration copy. Different values in both locations are refused; equal values remove the alias. An empty array never refuses. |
| **Dashboard & access** |  | _Control dashboard access, login, address, and remote configuration._ |
| `dashboard.secure` | `true` | `true` serves the dashboard over HTTPS (Caddy `tls internal`); `false` uses plain HTTP. |
| `dashboard.host` | DIY `auto`; appliance `pithead` | Hostname you use to reach the dashboard. `auto` = this machine's hostname. |
| `dashboard.expose_public_ip` | `false` | Appliance only. The appliance serves the dashboard on the addresses it holds, and on a network that passes IPv6 through, one of those is a globally-routable address — which would put the control panel on the open internet, gated only by your router. By default those addresses are left out of the site list _and_ out of Caddy's listener, so the dashboard answers on LAN, ULA and loopback addresses only. The LAN sites and their listeners also exclude the configured mining-network gateway, even when interface discovery cannot identify the bridge; the onion sites retain their separate gateway listener. Reach it from outside over the onion service instead. Set `true` only if you deliberately want it published on a routable address and have your own protection in front of it. |
| `dashboard.port` | `auto` | Host port Caddy binds the dashboard on. `auto` = the scheme default (443 with `dashboard.secure: true`, 80 without). Set a number (e.g. `8443`) to move it — for a host already running another reverse proxy on 80/443, so that proxy can front the stack. In HTTPS mode a custom port also drops Caddy's automatic HTTP→HTTPS redirect (which would otherwise hold port 80), so the fronting proxy owns any redirect. See [Co-hosting on a shared server](#co-hosting-on-a-shared-server). |
| `dashboard.auth.username` | `admin` | Login name for the dashboard when a password is set (see below). Letters, digits, and `. _ @ -`, 1–64 chars. Ignored while `dashboard.auth.password` is empty. |
| `dashboard.auth.password` | `""` _(off)_ | Optional password to open the dashboard. Turns on a sign-in page in front of every dashboard page, with a "Remember me" box and a "Sign out" button. Scripts and API clients can still send the same username and password as HTTP [basic auth](https://caddyserver.com/docs/caddyfile/directives/basic_auth). `""` (default) = no login, anyone who can reach the dashboard sees it. Setup chooses username `admin` and generates a 32-character alphanumeric password, shown once at the final handoff. It asks no login question; disable login only by setting an empty password in Advanced configuration. The password is absent from status, doctor and support bundles; the empty reference value remains unchanged for upgraded and restored configs. Any 8–128-character string (no double-quotes) turns the prompt on. The login hash also takes at most 72 bytes: when `apply` has to hash a longer password, it stops with a message naming the byte count. An unchanged password whose hash is already stored is not hashed again. A non-ASCII character costs two to four bytes, so 37 two-byte letters are already over the limit. The plaintext lives only in your owner-only `config.json`; pithead bcrypt-hashes it with the pinned Caddy image and stores only the hash in `.env`, so the password itself is never persisted in rendered state. The hashing container disables runtime logging to keep its credential hash out of the system journal. The password travels in cleartext over HTTP, so keep `dashboard.secure: true` (the default); pithead warns if you set a password with `secure: false`. See [Exposing the dashboard safely](#exposing-the-dashboard-safely). |
| `dashboard.onion.enabled` | `false` _(off)_ | Privacy-relevant, default off. `true` publishes the dashboard as a Tor v3 onion service so you can reach it remotely over Tor — no port-forward, no VPN, no public IP. It fronts the authenticated Caddy login on the internal bridge, never the LAN. pithead **fails closed**: if no `dashboard.auth.password` is set it generates a strong one (saved to `config.json`, login `admin`); a password you set yourself must be at least 16 characters. See [Remote access over Tor](#remote-access-over-tor-onion-service). |
| `dashboard.onion.client_auth` | `true` _(on)_ | Only applies when `dashboard.onion.enabled` is `true`. Keeps Tor v3 **client authorization** on: the onion does not respond at all without your client key, so the address can't be scanned or brute-forced — the password becomes a second factor behind it. pithead generates the keypair; get the client line from the dashboard header's **Show client key** button, or with `./pithead onion-client-key` on a machine you can log in to. Set to `false` for a deliberately password-only onion — but not alongside `dashboard.control.enabled: true`: `apply` refuses that pairing, since a root-capable config-mutation channel must not sit behind only a brute-forceable password on an anonymously-reachable address. With `dashboard.control.enabled` absent, a password-only onion keeps the config editor off instead. |
| `dashboard.mode` | `dashboard` | Which interfaces the dashboard serves. `dashboard` (the default) serves the web UI only. `api` and `both` also serve the log API (`/api/logs/<service>` and `/follow`, see [Dashboard › Log API](dashboard.md#log-api)); in `dashboard` mode those routes answer 404. Anything else fails `apply`. |
| `dashboard.control.enabled` | on whenever a login exists; `false` without one | Security-relevant. `true` turns on the dashboard's **Configuration view**: edit `config.json` from the browser, preview the changes, and apply them. The dashboard container never runs `pithead` itself — it writes a typed change request into a spool directory and a root systemd unit on the host (`pithead-control`) validates and applies it (see [Dashboard › Configuration view](dashboard.md#configuration-view)). With the key **absent** the editor rides on the login, identically on DIY and the appliance: on whenever `dashboard.auth.password` is set — a machine you can log into is a machine you can configure from the browser — and an explicit value always wins. `apply` still fails closed twice on an explicit `true`: without a `dashboard.auth.password` it is a validation error, because this channel can change the payout wallet; on a published onion (`dashboard.onion.enabled`) with `dashboard.onion.client_auth: false` it is refused too, since a password alone is brute-forceable over Tor. When the key is absent, that onion pairing keeps the editor off, without an error. The **Export logs** card does not depend on this key: with it off, the same host unit stays installed and answers only the log export (and, with `tor.auto_heal` on, the healer's requests), rejecting every other request ([Dashboard › Backup view](dashboard.md#backup-view)). |
| `dashboard.timezone` | `auto` | Timezone for the dashboard's timestamps and charts. `auto` = the host machine's timezone (auto-detected, falling back to `Etc/UTC`); set an IANA name (e.g. `America/Chicago`) to override. |
| **Notifications** |  | _Choose where operational messages and alerts are sent._ |
| `healthchecks.ping_url` | _(blank)_ | The full ping URL from Healthchecks.io (e.g. `https://hc-ping.com/<uuid>`) — the optional [dead-man's switch](monitoring.md) that alerts you when your host stops responding. **Setting it turns the monitor on; blank keeps it off.** Always pinged over Tor (every 60s) in every profile, so it must be Tor-reachable (see [Monitoring › Privacy note](monitoring.md#privacy-note)). Treated as a secret — stored in the owner-only `.env`. |
| `telegram.level` | `off` | Which optional Telegram alerts you get: `off`, `critical`, `important` or `all` (the alert table is in [Telegram Bot](telegram.md#choosing-which-alerts-you-get)). Absent means `off`. The payout-wallet change, clearnet-exposure and payout-wallet-down alarms are delivered at every level, including `off`, once `bot_token` and `chat_id` are both set; there is no `telegram.enabled`. Full walkthrough: [Telegram Bot](telegram.md). |
| `telegram.bot_token` | `""` | Your BotFather bot token. A secret — stored owner-only in `.env`, git-ignored, and never logged. Get one from [@BotFather](https://t.me/BotFather). |
| `telegram.chat_id` | `""` | Where alerts are sent and the only chat the command interface answers. A Telegram group id (negative, e.g. `-1001234567890`) or a personal chat id. See [how to find it](telegram.md#3-find-your-chat-id). |
| `telegram.daily_summary_time` | `08:00` | Local time (24-hour `HH:MM`) to push the once-a-day status digest, when the alert level includes `daily_summary`. Uses the dashboard's timezone (`dashboard.timezone`). A malformed value disables the digest. |
| `telegram.commands.enabled` | `false` | Turn on the interactive command interface — the bot answers read-only status queries (`/status`, `/hashrate`, `/workers`, `/luck`, `/earnings`, and more) from the configured `chat_id` (every other chat is ignored). Off by default; alerts work without it. Long-polls over Tor, so it needs no inbound port. Full command list: [Telegram › Commands](telegram.md#commands). |
| `notifications.webhooks` | `[]` | Generic JSON webhook alert sinks (#380): every alert the stack produces is POSTed to each listed URL as `{"event", "text", "ts"}` — for Gotify, Home Assistant, or any endpoint that accepts a POST. Empty list keeps it off. Every member must be a URL string; null and other non-string members are rejected before preview or apply, with the array index named and the URL withheld. The URLs are secrets (query strings often carry tokens): owner-only `.env`, never logged or printed. The dashboard editor shows each set URL masked; a save that keeps a masked entry must keep the list's length and each masked entry's position, so to add, remove or reorder webhooks, re-enter every URL. Sinks carry every event; `telegram.level` gates Telegram only. See [Telegram › Webhook and ntfy sinks](telegram.md#webhook-and-ntfy-sinks). |
| `notifications.ntfy.url` | `""` | An [ntfy](https://ntfy.sh) topic URL (`https://server/topic`, self-hosted servers included); each alert's text is POSTed as the message body. Blank keeps it off. Treated as a secret like the webhook URLs. Step-by-step setup: [Telegram › Setting up ntfy](telegram.md#setting-up-ntfy-step-by-step). |
| `notifications.ntfy.token` | `""` | Optional ntfy access token for a protected topic, sent as an `Authorization: Bearer` header. A secret — owner-only `.env`, never logged. |
| **Energy** |  | _Set electricity and price inputs for cost estimates._ |
| `dashboard.energy.cost_per_kwh` | `0` _(off)_ | Your electricity price per kWh, for the dashboard's [energy & profit](dashboard.md#energy--profit) tab. `0` or unset shows fleet power draw and efficiency but hides the cost and profit math. Any positive number adds power cost per day/month/year; combine with `xmr_price` for net profit. In the `currency` label below. |
| `dashboard.energy.xmr_price` | `0` _(off)_ | The fiat price of 1 XMR, in your `currency`, for the revenue and net-profit figures (`P2Pool XMR earnings × this − power cost`) and the ≈-fiat columns on the earnings card. `0` or unset hides revenue and net profit (energy cost still shows if `cost_per_kwh` is set); the reverse also holds — revenue and net stay hidden until `cost_per_kwh` is set as well. By default no price is fetched — fetching an exchange rate is network egress this stack doesn't do unbidden — so you supply the price yourself, or opt into the Tor-routed `price_feed` below. This is the base gate for net profit: it's P2Pool XMR only unless a Tari price is also known (#520), plus the current-tier XvB expected reward (an estimate, #712) while XvB's published figure is fresh. |
| `dashboard.energy.tari_price` | `0` _(off)_ | The fiat price of 1 XTM, in your `currency` (#520). Once both this and `xmr_price` are set, net profit folds in the estimated Tari merge-mining revenue (same what-if Tari/day estimate the Tari tab shows) — the card's heading and Net column tooltip say "P2Pool + Tari" so the figure is never silently P2Pool-only. `0` or unset (or Tari not currently merge-mining) keeps net profit P2Pool XMR only. Supplied by you, or fetched live via `price_feed` below. |
| `dashboard.energy.price_feed` | `false` | Fetch the XMR and XTM spot prices live from CoinGecko instead of the static numbers above (#520). Always over Tor (`socks5h`) in every profile; CoinGecko sees a Tor exit, never your IP. Fetches both prices in your `currency` every 15 minutes; until the first fetch lands (and on any failure) the static `xmr_price` / `tari_price` stand, and the card's `Prices:` line always states which source is in use and how fresh it is. |
| `dashboard.energy.currency` | `USD` | Display label for `cost_per_kwh`, `xmr_price` and `tari_price` (e.g. `USD`, `EUR`) — and, with `price_feed` on, the currency the live prices are fetched in (any currency CoinGecko quotes; an unsupported label makes the fetch fail silently and the static prices stand). No conversion happens between the static fields, so set them all in the same currency. |
| **Alerts** |  | _Set the thresholds that turn mining changes into alerts._ |
| `dashboard.hashrate_drop_threshold` | `50` | Percent of the recent baseline the total fleet hashrate must fall below to count as a drop, for the `hashrate_loss` alert and its chart marker. `50` = fire when hashrate falls to half its baseline. Raise it to catch smaller dips, lower it to only flag near-total outages. |
| `dashboard.hashrate_drop_minutes` | `10` | How many minutes the hashrate must stay below the threshold before the drop is reported — the debounce that keeps a brief blip from pinging you. |
| **Advanced** |  | _Tune storage, memory, networking, Tor, and update behavior._ |
| `monero.prep_blocks_threads` | `auto` | Block-verification threads during sync. `auto` = host cores − 2, clamped to 4–8. |
| `monero.out_peers` | `24` | monerod's outbound peer target (8–1024). Over Tor each outbound peer is roughly one long-lived circuit, so this is the main steady-state lever on Tor's CPU (#595). The default is sized against the Tor container's `MaxClientCircuitsPending 64` (#4078): 24 monerod dials plus Tari and P2Pool onion dials (budgeted at about 20) leave about 20 pending circuits of headroom at boot, where the former 48 plus those dials needed about 68 against Tor's default of 32. The headroom is gone at 44; an existing `config.json` that sets `48` keeps it and no longer has any, so lower it to 24. The clearnet initial sync (#183) uses 32. The #4263 review checked the 64 cap against upstream advice and kept it; the pending-circuit budget in [Operations](operations.md) records the reasoning. |
| `monero.data_dir` | `auto` | Where the Monero blockchain lives on the host. `auto` = `./data/monero`. Point this at an existing `.bitmonero` directory to reuse a synced node. See [Reusing an existing node](#reusing-an-existing-node). |
| `monero.mem_limit` | `auto` | Upper limit on the monerod container's memory, so a leak/runaway OOM-restarts monerod alone instead of the host's OOM-killer picking a victim. `auto` is a generous ceiling (6 GB) that won't trip during normal operation or initial sync. monerod's OOM-triggering memory is small (~0.1 GiB at rest, ~1–3 GiB during sync) while its multi-GB blockchain DB is reclaimable, memory-mapped page cache that the kernel evicts under pressure rather than OOM-killing. Lower it only to free RAM. Raise it for a full (unpruned) node doing a heavy initial sync on a fast disk, or if a low-RAM host ever OOMs monerod during IBD (it restarts and resumes; the on-disk chain is transactional, no data loss). Accepts any Docker memory value, e.g. `"8g"`. (Tari has its own `tari.mem_limit`; the dashboard, P2Pool, Tor, and the proxies carry fixed ceilings in `docker-compose.yml`. P2Pool's is 4 GB, so it can hold its RandomX dataset when the HugePages reservation is short.) |
| `tari.data_dir` | `auto` | Where the Tari node data lives on the host. `auto` = `./data/tari`. Unused with `tari.mode: remote` or `off` — no local node runs, and `setup`/`doctor` drop Tari's 200 GiB from this host's disk budget. Switching to `off` does not delete it, so switching back resumes from the chain already there. See [Hardware › Running a node elsewhere](hardware.md#running-a-node-elsewhere). |
| `tari.mem_limit` | `auto` | Upper limit on the Tari container's memory, so a runaway Tari restarts cleanly on its own instead of dragging down the whole host. `auto` picks a safe size for your machine. Leave it unless you want to give Tari less RAM (to free it for other apps) or more (if it ever restarts too often). Accepts any Docker memory value, e.g. `"8g"`. Local mode only: with `tari.mode: remote` or `off` there is no container to cap and the key is ignored. |
| `p2pool.data_dir` | `auto` | Where P2Pool data lives on the host. `auto` = `./data/p2pool`. |
| `tor.data_dir` | `auto` | Where Tor's state (including onion keys) lives. `auto` = `./data/tor`. |
| `tor.auto_heal` | `true` _(Balance)_ | `performance` disables auto-heal; `balance` and `privacy` enable the governed setting. An explicit value overrides the profile. Enabling it delegates a limited circuit-refresh capability to the dashboard: isolated Tor SOCKS probes to two independent targets must fail for 5 minutes before it requests the first circuit refresh, and 15 minutes before any later request. The host cannot verify those HTTPS results itself, so it independently limits NEWNYM to twice per 24 hours, 30 minutes apart. A refresh the host finds stuck at the first circuit hop (bootstrap at 95% with no circuit established and an up guard, after five minutes) becomes a guard rotation (`DROPGUARDS`) on the same budget, and no restart follows it; the state reset still follows when the circuit-build history is saturated. Persistent failure climbs a four-rung ladder: two NEWNYM refreshes 30 minutes apart (a rejected one skips the second), host-gated `tor-recover apply`, then a Tor container restart and local Monero re-dial; the last two are at least 60 minutes apart and capped at four per rolling 24 hours. While the last control-port readings show new circuits completing, the healer holds those two rungs. Independent of this key, the dashboard also re-dials a peerless local monerod after any Tor start, bounded to three restarts per 24 hours; see [Operations › Troubleshooting](operations.md#troubleshooting). State recovery backs up the state and resets guards only with a reset reason (the saturated signature or, with egress still down, a sustained outage, a wedged control port or a stalled bootstrap), onion-key verification, the mutation lock and a persistent six-hour cooldown. The monitor's four-attempt outage budget resets after two successful probes, or when the Tor container starts without the heal having restarted it (an operator, `./pithead` or Docker restart opens a fresh outage window; a start while a requested state reset is pending counts as the heal's own); otherwise it warns. Its circuit refreshes and state recovery go through the host control runner. With general dashboard control disabled, including **No login** appliances, the host accepts only Tor healing requests while auto-heal is on. This does not enable dashboard configuration or other control actions. See [Operations › Troubleshooting](operations.md#troubleshooting). |
| `dashboard.data_dir` | `auto` | Where the dashboard's database lives. `auto` = `./data/dashboard`, unless the four other `*.data_dir` all point under one parent directory — then the dashboard joins them at `<that parent>/dashboard`. `upgrade`/`apply` moves the live database automatically only from the old in-install default. A confirmed change to an explicit path copies and verifies the database, including the payout-wallet alarm baseline, and leaves the old copy in place; a non-empty target refuses the change rather than guessing (see [Data directories](#data-directories)). |
| `dashboard.check_for_updates` | `true` _(on)_ | The dashboard periodically asks GitHub whether a newer Pithead or RigForge release exists and shows a notify-only badge. These release checks always use Tor (`socks5h`) in every profile. The result is cached hourly and fails silently offline. Set to `false` to opt out of both. See [Privacy › Runtime egress](privacy.md#runtime-egress). |
| `network.subnet` | `172.28.0.0/24` | The private Docker bridge the stack's containers run on. Change it only if install fails with `Pool overlaps with other one on this address space`, i.e. your host already uses `172.28.0.0/24` for another Docker network or interface. Must be a free `X.Y.Z.0/24` block (e.g. `"172.30.0.0/24"`), with no leading zeros in an octet, inside `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` or `100.64.0.0/10` (private and CGNAT space); the services keep their fixed host octets (`.25`–`.31`) within it, so the structured addressing the dashboard and the worker SSRF guard rely on is preserved. Setup, apply, upgrade and the appliance's boot render refuse a new subnet outside those ranges, because the dashboard refuses to dial a public address without a proxy. A subnet outside them that the install already runs (recorded in `.env`), or that a restored backup holds, is kept with a warning. To change the subnet of a running stack, see [Changing the stack subnet](#changing-the-stack-subnet). |
| `network.tor_egress_firewall` | `true` _(on)_ | Privacy-relevant, default on. Enforces the selected profile's routing at `up`/`apply`: direct clearnet exceptions are scoped to the local nodes and services the profile or explicit overrides select. Every other mining container remains blocked. On a DIY host `pithead-egress.service` restores the rules at boot, before Docker starts the containers. Needs root; removed at `down`. If the rules cannot be installed, `up` and `apply` stop before starting any container. **The appliance rejects `false`** when you edit or apply it. An appliance whose stored config already holds `false` still boots: the render enforces the firewall, logs a warning naming the key, and `doctor` (console and dashboard diagnostics) warns until you remove the key. Only a DIY install keeps the switch: set `false` there to manage egress yourself, and `doctor` then reports that only Tor-routed commands are claimed and the container fence is off. See [Privacy › Profile-controlled initial sync](privacy.md#profile-controlled-initial-sync) and [Privacy › Enforced fail-closed](privacy.md#enforced-fail-closed-not-just-configured-270). |

---

### XvB raffle auto-registration (`XVB_SUBMIT_URL`)

When XvB is enabled, the stack auto-registers your wallet in the XMRvsBeast raffle once you have a P2Pool PPLNS share, no manual signup ([FAQ](faq.md#do-i-have-to-sign-up-for-the-xvb-raffle)). The registration call is always routed over Tor like the XvB stats fetch, in every profile (it is not subject to the `xvb.tor` donation opt-out) ([Privacy › Runtime egress](privacy.md#runtime-egress)). It re-registers on a daily cadence and is idempotent (re-running an already-entered wallet is a no-op).

The endpoint ships as the working default, so it is not a `config.json` key. Two `XVB_SUBMIT_URL` environment overrides exist for operators who need them:

- Set it to a URL to point registration at a different endpoint (e.g. a test server).
- Set it to a disable sentinel (`off` / `none` / `false` / `disabled` / `0`) to turn auto-registration off while keeping the rest of XvB running. (`xvb.enabled: false` stops _all_ XvB activity instead.)

The dashboard surfaces the result as a header badge:

- `XvB raffle ✓`: registered (or already entered).
- `⚠ XvB wallet rejected`: the endpoint rejected your wallet as invalid; the raffle needs a standard primary Monero address (`4…`). Check `monero.wallet_address`.
- `⚠ XvB registration failing`: the endpoint is unreachable or erroring despite a PPLNS share (transient; retried automatically).

### LAN-only sources

`monero.rpc_lan_access`, `monero.zmq_lan_access` and `tari.grpc_lan_access` publish `18081`,
`18083` and `18142` on every IPv4 interface of the host. A firewall rule that `pithead` installs
before the container starts limits who can open a connection: loopback, `10.0.0.0/8`,
`172.16.0.0/12`, `192.168.0.0/16` and `100.64.0.0/10`. A connection from any other address is
dropped, including a public address that reaches the host through a public interface or a
forwarded port. This holds whether or not `network.tor_egress_firewall` is on. The rule trusts the
source address: it keeps the internet out, but it does not stop a device on your own network
segment that sends packets with a private address it does not own.

To reach one of these ports from outside your LAN, for example a phone wallet on mobile data or a
stack on a VPS, use [WireGuard](https://www.wireguard.com/) (a private address) or
[Tailscale](https://tailscale.com/) (a `100.64.0.0/10` address). Exposing them to public
addresses is not supported.

The rule needs root: `sudo` with `iptables` on the Docker install, `nft` on the appliance.
`pithead` installs it on every `up`, `apply` and `upgrade` and removes it on `down`. When it cannot
install the rule, it keeps the ports on `127.0.0.1` for that start instead of publishing them
without it. If a LAN node is already running, it stops that node before changing its bind and
restarts it on loopback, including when `up` names only other services. On a first Docker `up`,
before Docker has created its network, the first Compose pass keeps the node ports on `127.0.0.1`
and leaves their start marker absent. It then checks whether
Docker added the path from `FORWARD` to `DOCKER-USER`. If so, it records the marker and runs Compose
again with the LAN binds. If that path remains absent, the ports stay on loopback and it warns.
If the first Compose pass fails, `pithead` retries the stopped nodes on loopback and reports the
original failure. If a required Tor egress rule cannot be verified, it leaves those nodes stopped.
`./pithead doctor` then says the ports are held and why.
When a LAN-access switch turns off, `pithead` stops a still-running node with the old published
bind before it removes that port's rule. If the following Compose start fails, the old node stays
stopped instead of listening without the rule. Run `./pithead up` after fixing the failure.

A reboot clears the rule. On the Docker install, `pithead` therefore installs two units.
`pithead-lan-guard.service` runs before `pithead-egress.service` and `docker.service` and puts the
rule back. When Tor egress is enabled, its unit then places the egress DROP above the LAN jumps.
`pithead-lan-hold.service` starts the node containers that publish a LAN port (`monerod` for
`18081` and `18083`, `tari` for `18142`), and only once the guard has succeeded. Docker itself
does not start those containers: they run with restart policy `no`. `pithead up` starts the hold
once Compose is up, and `docker.service` wants it, so a Docker restart, or a stop followed by a
start as a package upgrade does, runs it again and brings the nodes back with no reboot. If the
guard fails, or the rule is missing, they stay stopped rather than listen with no rule, and the
hold also checks that the rule is live before it starts anything. `docker.service` requires neither unit, so other containers on the
host start as usual. A restart policy does not stop a start by hand, so the node containers check
for themselves: while the rule is live, `pithead` records the host's boot id in `data/lan-guard/`,
and a node with a LAN bind exits (code 78) before it listens unless that record matches the
running boot. That covers `docker start`, `docker compose up` or `start` outside `pithead`, and a
reboot. `./pithead restart` also refuses while a published port has no live rule, and the
dashboard's Tor auto-heal never starts a stopped `monerod`. When either unit cannot be installed, `pithead` keeps
the ports on `127.0.0.1`, as it does when the rule itself fails, and `./pithead doctor` warns while
the rule is live but the guard is not enabled. `pithead` removes both units when every
`*_lan_access` switch is off, and `uninstall` removes them. The appliance needs neither: its boot
runs `pithead up`, which installs the rule first.

`pithead-lan.timer` checks the live rule every two minutes while any LAN port is configured or
still published by a node container. A stopped container is judged by the bind it was created with:
a loopback or empty bind does not keep the check — what every loopback-only node answers after a
reboot — while an all-interface bind does, and a running container whose publish cannot be read
stays watched (#4598). A failed `apply` that leaves an old LAN bind running keeps the
timer. `apply` guards the ports in the new configuration and any still published by old containers
before committing a new `.env`; the old port stays guarded until Compose replaces the container. If an
external firewall reload removes the rule or its jump, the check deletes the node
start marker and stops the nodes that publish LAN ports. Nodes Docker reports as published only
on loopback keep running. If a stop cannot be verified, it tries to
restore the rule for all three fixed node ports, but keeps the marker invalid and reports failure until
the node stop is verified. An existing connection can survive a restored rule. When Docker can
stop the nodes, the ports close by the next check; a start outside
`pithead` then fails the marker gate. Fix the firewall and run `./pithead up` to restore the rule
and restart the nodes. On the appliance the same decision is made at boot: the check is installed
only when a LAN port is configured or published, so a loopback-only appliance never installs and
then removes it, and its boot only mentions the two-minute check when the check was installed
(#4598).

Turning a `*_lan_access` switch on changes how a crashed node comes back on the Docker install:
Docker itself no longer restarts `monerod` or `tari`. Instead the same `pithead-lan.timer` check
starts a node that exited with a non-zero code other than 143 (SIGTERM, a deliberate stop), within
two minutes, but only while the rule is live and this boot's marker is current. A node whose
rule is missing stays down until `./pithead up`, and one that crashes again is started again on the
next check, indefinitely and with a log line each time, so a node with a persistent configuration
error is retried every two minutes. A `docker stop` that outlives the stop grace period exits 137
and is restarted the same way. `./pithead doctor`
reports a node that is down with the reason, either held since boot because the guard failed (see
`journalctl -u pithead-lan-guard`) or exited with its exit code. It also reports a running node
whose restart policy would let Docker start it before the rule. The dashboard sends the same
verdict as a `container_unhealthy` alert after two minutes (see [Telegram](telegram.md)). In
every case, fix the cause and run `./pithead up`. A doctor FAIL that a port is published on every
interface while the rule is missing is also fixed by `./pithead up`.

P2Pool automatically uses `--light-mode` when total host RAM is below the mode-aware low-RAM alert floor. The shared `runtime.low_ram_gb` constant in `dashboard/mining_dashboard/config/defaults.json` sets 3 GiB for the base stack, plus 5 GiB for local Monero, 6 GiB for local Tari and 3 GiB for the built-in miner. A host at the floor uses full mode; unreadable RAM leaves full mode selected. There is no user setting. Light mode omits the RandomX dataset, saving about 2 GB, while continuing internal hash verification through the smaller cache ([pinned flag reference](https://github.com/SChernykh/p2pool/blob/v4.18.1/docs/COMMAND_LINE.MD), [pinned implementation](https://github.com/SChernykh/p2pool/blob/v4.18.1/src/pow_hash.cpp)). Its verification latency and accepted-share impact are unmeasured; this does not disable RandomX verification or change the sidechain. Apply recomputes the flag and may recreate P2Pool; its persisted sidechain data stays in place. `--no-randomx` is not enabled.

### Changing the stack subnet

Compose cannot change the subnet of a network that already exists, and `apply` writes the new `.env`
before it recreates the containers. On a running stack, stop it first:

1. `./pithead down`. Mining stops and stays stopped until step 3 finishes.
2. Set `network.subnet` in `config.json` to a range listed under [`network.subnet`](#configuration-reference).
3. `./pithead apply`, which creates the network on the new subnet and starts the stack.

If `apply` already failed on a running stack, run `./pithead down` and then `./pithead apply` again.

## Removed settings

`apply` handles a setting that a release removed when it reads `config.json`:

| Removed key | Why | An existing config |
|---|---|---|
| `notifications.tor` | Webhook and ntfy alerts always ride Tor, except to a private IP literal, which is posted directly. | `true` is dropped and one log line says so. Any other value stops `apply` and `apply --dry-run` (including a dashboard preview) with a message naming the key. Every other command (the render on each appliance boot, `setup`, `backup`) drops any value with a warning instead, so an appliance update never fails on it; a restored or first-boot config is accepted and the key is dropped when that config is set up. A dry run drops nothing. Delete the key and, for a LAN webhook or ntfy target given by hostname, change it to its IP address. |

## Data directories

Every stateful service stores its data in a host directory that you can place anywhere. By
default each one lives under `./data/<service>` inside the repo:

| Service | Config key | Default path | Mounted in container at |
|---|---|---|---|
| Monero | `monero.data_dir` | `./data/monero` | `/home/ubuntu/.bitmonero` |
| Tari | `tari.data_dir` | `./data/tari` | `/var/tari/node` |
| P2Pool | `p2pool.data_dir` | `./data/p2pool` | `/home/ubuntu` |
| Tor | `tor.data_dir` | `./data/tor` | `/var/lib/tor` |
| Dashboard | `dashboard.data_dir` | `./data/dashboard` * | `/data` |

\* The dashboard default follows the other four: when `monero`/`tari`/`p2pool`/`tor` all point
under one parent directory, the dashboard database defaults to `<that parent>/dashboard` instead
of `./data/dashboard`, so it lives beside the chain data rather than inside the install directory
(see [Operations › The deploy-box layout](operations.md#the-deploy-box-layout)).

Set any `data_dir` to a clean absolute path to move that service's storage. Since
[#2360](https://github.com/p2pool-starter-stack/pithead/issues/2360), `apply` refuses a path that
contains `//`, a `/./` component or a trailing `/.` for all five `data_dir`s, so a config that
already uses such a path fails `apply` until the path is written cleanly. For example, to put the
Monero blockchain on a dedicated SSD:

```json
{
    "monero": {
        "mode": "local",
        "wallet_address": "...",
        "data_dir": "/mnt/ssd/monero"
    }
}
```

Then run `./pithead apply`. Moving a data directory is treated as a disruptive change, so
`apply` confirms before recreating the affected container. `apply` creates any missing directory
and sets ownership automatically to the uid each container runs as — `1000:1000` for
Monero/Tari/P2Pool and the dashboard, `100:101` for Tor. That is a fixed uid, not your login: on a
host where your account isn't uid 1000, expect to `sudo` when reading those directories by hand.

> NOTE: `apply` does not copy your existing data into a new location; it only points the
> container at the new path. If you're relocating data you already have, move the files yourself
> first (with the stack stopped), then update `data_dir` and run `apply`. `dashboard.data_dir` is
> the one exception: it holds the payout-wallet tamper-tripwire baseline
> ([#375](https://github.com/p2pool-starter-stack/pithead/issues/375)), so a confirmed move
> carries the live dashboard database and its SQLite companion files to the new path itself, then
> verifies the published files — a non-empty target, or a failed or unverified copy, refuses the
> move instead of guessing which copy is live
> ([#2360](https://github.com/p2pool-starter-stack/pithead/issues/2360)). If apply aborts before
> publishing the new path, it removes its unpublished copy and restarts the existing dashboard.
> After publication, it keeps the copy and retry marker; fix the reported error and re-run `apply`.

---

## Exposing the dashboard safely

The dashboard targets a trusted private network: the home or office LAN the appliance sits on. By
default it has no login; anyone who can reach the host can open it. That is the default for a
single-user box behind your router.

Add a login (and keep HTTPS on) whenever the dashboard is reachable by anyone you don't fully trust.
For example:

- the machine is shared (a co-hosted home server other people use), or
- you've port-forwarded / reverse-proxied the dashboard so it's reachable from outside the LAN, or
- you want a second layer in front of it.

Turn it on by setting a password in `config.json` and running `./pithead apply`:

```json
{
    "dashboard": {
        "secure": true,
        "auth": { "username": "admin", "password": "a-long-passphrase" }
    }
}
```

How it works and what to keep in mind:

- The password is bcrypt-hashed, never stored in cleartext. pithead hashes it with the same pinned
  Caddy image the stack already runs (`caddy hash-password`, with the password on stdin rather than
  the process command line) and writes only the hash to `.env`. The
  plaintext exists only in your owner-only `config.json`; treat that file like any other secret (it's
  already git-ignored). The hash is stable across `apply` runs and only re-computed when you change
  the password, so the Caddyfile doesn't churn. bcrypt takes at most 72 bytes, so a longer password
  is refused before hashing is tried and the message names the byte count. The refusal only fires
  when pithead is about to hash: a password whose fingerprint still matches the hash already in
  `.env` is left alone, so an existing install is never re-judged against the limit.
- Keep `dashboard.secure: true`. Basic-auth sends the credentials with every request; over plain HTTP
  (`secure: false`) they'd travel in cleartext. pithead warns if you set a password without HTTPS, but
  won't stop you.
- A login is access control for the dashboard, not the miner. It gates the web UI only. The stratum
  port miners connect to is a separate surface; gate that with
  [`p2pool.stratum_password`](#configuration-reference) and `p2pool.stratum_bind`.
- Exposing to the public internet is still discouraged. A password plus HTTPS is the right baseline,
  but for reaching the dashboard from outside the LAN, publish it as a Tor onion service (below)
  rather than forwarding a port.

On DIY installs, accepting Caddy's current leaf certificate in the browser can warn again after
an internal renewal (leaves last 12 hours by default). Trust this installation's root CA once
instead: from the stack directory on a host reached through a trusted console or SSH session, run
`docker compose exec -T caddy cat /data/caddy/pki/authorities/local/root.crt > pithead-dashboard-ca.crt`
and record its fingerprint with `openssl x509 -in pithead-dashboard-ca.crt -noout -sha256 -fingerprint`. Transfer only
that public `.crt` over an authenticated channel and compare its fingerprint on your browsing
device before importing it as a trusted authority. On Windows, use the current user's **Trusted
Root Certification Authorities** store; on macOS, import through **Keychain Access** and allow
SSL trust; on Linux, use the browser's local-authority manager. Firefox has its own **Settings →
Privacy & Security → Certificates → View Certificates → Authorities → Import** dialog: enable
trust for identifying websites. Restart the browser if needed, reopen the dashboard at its
configured hostname or address, and verify its valid certificate chain. Never export `root.key`
or the whole CA directory. Normal leaf renewals retain the root in `caddy_data`; uninstalling
deletes that volume and requires a new export and trust decision. The appliance uses its own
certificate; this procedure is for DIY installs.

**Signing in.** With a password set, the dashboard opens a sign-in page: a username, the password
and a "Remember me" box. The session cookie is `HttpOnly` and `SameSite=Strict`, and `Secure` when
the page is served over HTTPS.

- **Remember me off:** the session ends when the browser closes, or after 8 hours without use.
- **Remember me on:** the session lasts 30 days and renews while you use the dashboard.
- **Sign out** ends the session at once. Changing `dashboard.auth.password` or
  `dashboard.auth.username` and running `apply` ends every session, this one included.
- **On a full data disk** the dashboard keeps answering: a signed-in session stays signed in
  (its housekeeping writes are logged, not fatal), while signing in fails with a message that
  the data disk is full. Signing out on a full disk removes the browser cookie but the
  server-side delete can fail, so a copied session stays usable until its normal expiry once
  the disk is writable again.
- **Wrong passwords:** five failures from one address in a minute lock sign-in from that address
  for the rest of the minute. Each attempt appears in the access log shown in the Security panel.
  Basic-auth requests count toward the same limit, so a script with a wrong password is locked
  out for the rest of the minute too. On the onion address every visitor reaches the
  dashboard from the Tor container, so they share one failure count.
- **Scripts and API clients** keep sending the username and password as HTTP basic auth, for
  example `curl -u admin:PASSWORD`. A basic-auth request for a page that asks for HTML
  (`Accept: text/html`, outside `/api/`) is sent to the sign-in page instead, which is what a
  browser does. A local script uses the same address and login: the dashboard app on
  `127.0.0.1:8000` refuses requests that do not come through Caddy. The secret Caddy adds is
  readable through the read-only Docker API on host loopback port 12375, so a process on the host
  that queries that API can still reach the app directly; see `SECURITY.md`.
- **After an upgrade from 2.0.3** the password is unchanged. A browser that still holds the old
  basic-auth login is sent to the sign-in page on its next page load. Once it has a session
  cookie, the cookie decides and the old basic-auth login is ignored, so "Sign out" works.
- The sign-in page checks the password through a Caddy listener that binds `127.0.0.1:8001` only,
  so the dashboard never holds the password hash. Following a link to the dashboard from another
  site shows the sign-in page once, because `SameSite=Strict` withholds the cookie from that first
  request.

To remove the login again, clear the password (`"password": ""`) and `apply`. pithead drops the
login and the dashboard is open on the LAN as before.

### Compose project identity

The default Compose project is `pithead`, including the `pithead_*` named volumes.
To select a different project, export `COMPOSE_PROJECT_NAME` before running Docker
Compose or any `pithead` command:

```bash
export COMPOSE_PROJECT_NAME=pithead-gate
./pithead up
```

The CLI uses that project for container-label queries and wallet-volume cleanup.
Support bundles redact the project name.
A single literal `COMPOSE_PROJECT_NAME` assignment in the generated `.env` also
works, and `apply` preserves it. The CLI refuses duplicate assignments, interpolation,
and non-literal dotenv syntax for this key. An exported value takes precedence; an explicitly empty value selects
`pithead`. Names use lowercase letters, digits, underscores and hyphens, starting
with a letter or digit. Keep the same export for recovery after `config-reset`,
which removes `.env`. Selecting another project does not migrate the default
project's containers or data.

Container names, the `mining_net` and `proxy_net` network names, and host ports
remain fixed. Changing the project name alone does not allow two stacks to run
side by side on one Docker host.

### Co-hosting on a shared server

By default Caddy binds the host's ports 80 and 443. On a machine that already runs another reverse
proxy (Nginx Proxy Manager, Traefik, a separate Caddy) those ports are taken, and the stack fails to
start. Move Caddy off them with `dashboard.port`:

```json
"dashboard": {
    "secure": true,
    "port": 8443,
    "auth": { "username": "admin", "password": "a-long-passphrase" }
}
```

Caddy now serves the dashboard on `:8443` and leaves 80/443 for your existing proxy, which you point
at `https://<host>:8443` as its upstream. With `dashboard.secure: false` the same knob sets the plain
HTTP port instead (e.g. `"port": 8080`) — use that when your proxy terminates TLS and wants an HTTP
upstream.

A couple of things to know:

- **No built-in redirect on a custom port.** In HTTPS mode the default setup also answers on port 80
  and redirects to HTTPS. On a custom port that redirect is switched off (it would otherwise keep
  holding port 80, defeating the point). Your fronting proxy owns the http→https bounce.
- **This does not remove Caddy or its login.** `dashboard.port` only moves the port. The dashboard
  itself binds `127.0.0.1:8000` and refuses requests that do not carry Caddy's secret header, and
  Caddy checks the `dashboard.auth` login before a request reaches it, so point your proxy at Caddy,
  never at port 8000, and set a password before your proxy exposes it.

### Remote access over Tor (onion service)

Set `dashboard.onion.enabled: true` to publish the dashboard as a Tor v3 hidden service. You then
reach it from anywhere over Tor — no port-forward, no VPN, no public IP, no inbound firewall hole.
The stack already runs Tor for the mining traffic; this rides the same daemon.

```json
"dashboard": {
    "secure": true,
    "onion": { "enabled": true, "client_auth": true },
    "auth": { "username": "admin", "password": "a long passphrase you choose" }
}
```

Because a published `.onion` puts a control panel at a stable address, pithead **fails closed**:

- If you enable the onion without a `dashboard.auth.password`, pithead **generates a strong one**,
  saves it to `config.json`, and uses `admin` as the login — so the onion is never published without
  a password. If you set the password yourself it must be at least 16 characters, and pithead rejects
  obviously weak choices (a single repeated character, well-known patterns). A published address is
  reachable by anyone who learns it, and per-request rate-limiting is meaningless over Tor — every
  request arrives from the local Tor daemon, so there is no source IP to throttle. Use a passphrase.
- **Client authorization is on by default** (`client_auth: true`). A client-auth'd onion does not
  respond at all without your client key, so the address cannot be scanned or brute-forced — the
  password becomes a second factor behind it. This is the strong primary gate.
- The onion is served over **both HTTP and HTTPS**, fronted by the same login as the LAN path, and
  bound to the internal Docker bridge (not the LAN), so it is reachable only through Tor. Tor Browser
  upgrades `http://` to `https://` by default, so it lands on the HTTPS side automatically — no
  browser tweaks needed. The HTTPS cert is **self-signed** (Caddy's internal CA, for the `.onion`
  name), exactly like the LAN dashboard's cert: a `.onion` can't obtain a browser-trusted certificate
  without a manual CA process, and Tor already encrypts the transport, so the browser shows a one-time
  "accept the risk" prompt — the same click you make for the LAN dashboard.

After `apply`, the address is on the dashboard itself: it sits under the machine name in the header,
in full, with a **Copy** button, whenever the onion is on. Both the Compose service and the
appliance's dashboard unit pass the onion settings to the dashboard container; neither passes the
client keys.
`./pithead status` and `./pithead doctor` print the address on a machine you can log in to. Treat
the `.onion` as a secret: anyone who has it can _attempt_ the login (and, without client-auth, reach
it), so the header shows it only to a browser that is already through the dashboard's own login.

**Connecting with client authorization.** With `client_auth: true` the onion won't answer at all
until your Tor client presents the private key. Get the key either way:

- **From the dashboard**, wherever the config editor is on (`dashboard.control.enabled`) — which is
  every machine with a dashboard login, appliance or not. The header's
  client-authorization note carries a **Show client key** button; it asks the host, which answers
  once and then wipes its own copy, so save the key when it appears. The key is never in the
  dashboard container's environment: the container asks, the host decides, and every reveal is
  written to the config-change audit log.
- **From a shell on the host**, with `./pithead onion-client-key` — it prints the address and the
  key in both forms (it's kept out of `status`, which is a shareable report). An appliance has no
  shell, so this is the Compose answer.

Then pick your client:

- **Tor Browser (easiest).** Open `http://<address>.onion` (Tor Browser upgrades it to `https://`
  automatically). Accept the one-time self-signed-cert prompt ("Advanced" → "Accept the Risk and
  Continue" — the same as the LAN dashboard). Tor Browser then prompts for the onion's private key —
  paste the bare key (the value after `x25519:`) and continue. Nothing else to set up.
- **System Tor or Orbot (persistent).** Add a line to your `torrc`:
  `ClientOnionAuthDir /var/lib/tor/onion_auth` (any dir you own, mode `0700`). Inside it, create
  `dashboard.auth_private` containing the one-line form
  `<address>:descriptor:x25519:<private-key>`, then reload Tor. Now any Tor-aware client on that
  machine can reach the onion.

After that, browse to `http://<address>.onion` (it becomes `https://` — accept the self-signed cert
once) and log in with your dashboard username/password. Without the client key the onion is invisible
— that's the point. Set `client_auth: false` for a deliberately password-only onion (weaker: the
address becomes online-guessable, so lean on the password).

**Rotation.** A leaked `.onion` address or client key is otherwise permanent. Run
`./pithead rotate-dashboard-onion` to mint a fresh address and client key; the old ones stop working
immediately, and the command prints the new client line. This one is still host-CLI-only: on an
appliance, rotating means setting the machine up again.

Prefer a mesh VPN like Tailscale instead? Point it at the LAN yourself — the stack does not ship a
profile for it, and the onion service is the supported remote path.

---

## Reusing an existing node

If you already run a synced Monero node, you can skip most or all of the initial blockchain sync.
There are two ways to do it.

> No existing node, but the over-Tor first sync is too slow? You don't have to reuse a chain. You
> can sync the bundled nodes over clearnet for the one-time initial download, then switch back to
> Tor. It's a default-off, privacy-relevant opt-in that works with the default-on egress firewall: see
> [`monero.clearnet_initial_sync` / `tari.clearnet_initial_sync`](#configuration-reference) and the
> full [threat model in Privacy](privacy.md#profile-controlled-initial-sync).

### Option A — Point the bundled node at your existing blockchain

The Monero data directory mounts to `/home/ubuntu/.bitmonero` inside the container, the same layout a
standard `monerod` uses (its native `$HOME/.bitmonero`). To have the bundled node adopt a blockchain you've already downloaded,
point `monero.data_dir` at your existing `.bitmonero` directory:

```json
{
    "monero": {
        "mode": "local",
        "wallet_address": "...",
        "data_dir": "/home/me/.bitmonero"
    }
}
```

Then run `./pithead apply`. The bundled `monerod` reuses the blockchain in place: no re-sync
from genesis, just a quick catch-up of any blocks produced since your node last ran.

A few things to keep in mind:

- Stop your other node first. Two `monerod` processes must never use the same data directory at the
  same time, or they'll corrupt the database.
- Match the prune setting. A pruned blockchain needs `monero.prune: true` (the default); an unpruned
  (full) blockchain needs `monero.prune: false`. They're not interchangeable.
- Ownership: the host directory must be readable/writable by the user that runs the stack. `apply`
  sets ownership on directories it creates, but won't change an existing tree out from under you.

### Option B — Connect to a remote node

If your existing Monero node runs on another machine, switch to remote mode and the stack won't run
its own `monerod` at all. The node must be one you run yourself with **ZMQ publishing enabled** and
its RPC reachable by P2Pool — a general-purpose public "open node" won't work, because P2Pool needs
the ZMQ feed that those don't expose. See
[Connecting to a remote Monero node](#connecting-to-a-remote-monero-node) below.

> Tari uses the same mechanism: point `tari.data_dir` at an existing Minotari node directory
> (mounted at `/var/tari/node`) to reuse its synced chain.

---

## Connecting to a remote Monero node

To connect to an external Monero node instead of running one locally, set `monero.mode` to
`remote` and fill in `monero.remote`:

```json
{
    "monero": {
        "mode": "remote",
        "wallet_address": "...",
        "remote": {
            "host": "192.168.1.10",
            "rpc_port": 18081,
            "zmq_port": 18083
        }
    }
}
```

- The bundled `monerod` container is not started in remote mode, and Tor stops publishing the
  Monero inbound onion with it — a node running elsewhere accepts its own peers. Switch back to
  `local` and the next `apply` publishes it again, at the same address (the key stays in
  `tor.data_dir`).
- The remote node must be set up for P2Pool mining, with ZMQ publishing enabled (`zmq-pub`, port
  `18083` by default) and its RPC reachable by P2Pool. In practice that means a node you run and
  control; general-purpose public "open node" endpoints do not work, since they don't expose ZMQ.
  Run Monero v0.18.5.5 or newer on it, as P2Pool v4.19 recommends; the bundled node already does.
- It must also be on a private network. The Tor-only egress firewall
  (`network.tor_egress_firewall`, on by default) drops anything the bridged containers send outside
  `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and `100.64.0.0/10` — so a LAN address works, a
  WireGuard or Tailscale address works, and a node at a public IP is dropped. That is the point: the
  remote-node RPC stays on the private network. Explicit P2Pool, XvB, and initial-sync clearnet
  choices have separate scoped firewall exceptions (see [Privacy](privacy.md)).
- `monero.remote.host` must be that node's private IP address: `10.0.0.0/8`, `172.16.0.0/12`,
  `192.168.0.0/16` or `100.64.0.0/10`. An IPv6 private address (`fc00::/7`) also needs
  `network.tor_egress_firewall: false`: with the firewall on, the setup page and dashboard changes
  refuse it. The dashboard reads the node without a proxy, so it never looks a name up or contacts a
  public address. `setup`, `apply` and dashboard changes refuse a host name or a public address. The
  browser setup page is the one exception: it accepts a name on your network and stores the address that
  name has at that moment.
- A stack that already has a name or a public address there keeps mining after an update if the egress
  firewall lets P2Pool reach the node, because P2Pool uses the address itself. A backup that holds such
  an address still restores. `render`, `upgrade`, `restore` and `./pithead doctor` warn, and the
  dashboard's Node Health row says **Not read**, until you set the private IP address. Do that first:
  until then every other configuration change is refused. If such a node fails, `xmrig-proxy` stops only
  once P2Pool's last ZMQ message is older than `P2POOL_ZMQ_STALE_SEC` (10 minutes) and the 90-second
  wait has passed; with a private address it stops after those 90 seconds. Telegram sends its **Node down**
  alert, naming the cause and the fix, when `xmrig-proxy` stops.
- Give each `monero.backup_nodes` endpoint a private IP address too. A name or a public address is
  accepted with a warning: P2Pool uses that backup, but the dashboard cannot read it and does not count
  it as working. With `network.tor_egress_firewall: true`, its resolved addresses must be in the
  existing private/LAN ranges above; a public address requires turning the firewall off. Backups are
  optional and are tried in array order. An unresolvable name is rejected before apply; an allowed
  endpoint whose services are unavailable warns while a healthy primary continues to serve.
  P2Pool moves to the next backup when its current node is down, stuck, or syncing, and remains on a
  working backup when the primary recovers; it does not switch back automatically. This does not add
  a setup question or change the initial-sync hold.
- Each backup's optional `rpc_login` is its own `username[:password]` value; it does not inherit the
  primary's `node_username` and `node_password`. Generated appliance Quadlet units contain node
  credentials: the renderer keeps its output directory owner-only (`0700`) and units private
  (`0600`), including files it replaces.
- If the remote node requires RPC authentication, set `monero.node_username` / `node_password`
  to match it; otherwise leave them out.
- `apply` writes the selected local or remote endpoint to `.env` as `MONERO_RPC_URL`; scripts that
  need the active node's RPC should read that value instead of reconstructing it from `config.json`.
- Before a dashboard endpoint change is committed, the trusted host repeats the Monero checks:
  the address must be allowed by `network.tor_egress_firewall`, `get_info` must be a bounded, usable
  reply with that Digest login, and ZMQ must complete a ZMTP publisher handshake. An address the
  firewall disallows, a refused port and the wrong protocol are each reported as themselves.
- After the initial-sync hold releases, a configuration with backups keeps the listener admitted
  while any one node passes RPC authentication, the ZMQ publisher handshake, and the sync checks.
  The existing debounce applies to the aggregate result;
  the separate initial-sync hold is unchanged.
- If the remote node is another Pithead stack, the serving side is two switches on that stack:
  `monero.rpc_lan_access: true` (RPC, digest-auth'd with its `node_username`/`node_password`)
  and `monero.zmq_lan_access: true` (the ZMQ feed).

Switching between `local` and `remote` is a disruptive change, so `apply` will confirm before
applying it.

---

## Remote Tari node

To merge-mine against a Tari base node running elsewhere instead of the bundled one, set
`tari.mode` to `remote` and fill in `tari.remote`:

```json
{
    "tari": {
        "mode": "remote",
        "wallet_address": "...",
        "remote": {
            "host": "tari-node.lan",
            "grpc_port": 18142
        }
    }
}
```

- The bundled `tari` container does not start in remote mode, and neither does `tari-wallet`
  (payout confirmation is unsupported in remote mode — see below).
- `tari.remote.host` is required; `grpc_port` defaults to `18142`, the base node's standard gRPC
  port.
- The remote node must run Tari 6.0.1-pre.0 or newer. The bundled P2Pool (4.19) cannot
  merge-mine against a node older than 6.0.0, older nodes fork off mainnet at block 350,000, and a
  6.0.0 node rejects canonical block 350,008 and stays on a dead fork.
- The remote node must rebind its gRPC listener off the stock `grpc_address` (`127.0.0.1`), so it
  accepts connections from off-box, and enable the mining allowlist preset upstream ships for
  exactly this
  (`c_base_node_b_mining_allow_methods.toml`) so `get_new_block_template_with_coinbases` and
  `submit_block` are reachable.
- If the remote node is another Pithead stack, that is one switch on the serving side:
  `tari.grpc_lan_access: true` publishes its bundled node's gRPC on the LAN. (For the Monero
  half of the same arrangement, the serving stack sets `monero.rpc_lan_access` and
  `monero.zmq_lan_access`.)
- Leave `grpc_authentication` and `grpc_tls_enabled` off on the remote node. p2pool's Tari
  merge-mine client dials plaintext, unauthenticated gRPC and has no way to speak either — turning
  them on there just breaks the connection.
- Remote mode turns off: the bundled `tari` container, the Tari container memory cap
  (`tari.mem_limit` — nothing local left to cap), and payout confirmation (`tari.view_key` is
  rejected with `tari.mode: remote`; only Monero supports remote-node payout confirmation). Tor
  stops publishing the Tari inbound onion too — the same as a remote Monero node — so no onion
  address is left pointing at a container that isn't running.
- The base node's mining-template RPC is request-scoped: every `get_new_block_template_with_coinbases`
  call carries its own caller's coinbase address, and the node holds no per-caller state between
  calls. One Tari node can serve several pithead stacks this way, each with its own
  `tari.wallet_address` — pointing a fleet's or household's stacks at one shared node is the
  intended pattern, not a workaround.

Switching between `local` and `remote` is a disruptive change, so `apply` will confirm before
applying it.

### Trust boundary

The gRPC link to a remote Tari node is plaintext and unauthenticated end to end. p2pool cannot
verify that the block template it gets back actually pays `tari.wallet_address` — the node
operator, or anyone else on the network path, can substitute a different payout and there is
nothing in pithead that would catch it; the dashboard has no way to distinguish a redirected
reward from one that never arrived. Only Tari yield is exposed this way: Monero mining runs on a
separate path and is unaffected even if the Tari leg is compromised or down.

Use a node you run yourself, or one run by someone you trust, on your LAN or reachable over
WireGuard. A `.onion` remote isn't supported yet: the Tor default bridges this gRPC leg onto a
direct connection before it would reach Tor (see [Privacy › Runtime egress](privacy.md#runtime-egress)),
so an onion host doesn't resolve — tracked as a follow-up. Upstream Tari guidance is not to expose
base-node gRPC to the public internet, and the stack holds p2pool to it: with the default
`network.tor_egress_firewall: true`, p2pool's merge-mine dial to a node outside `10.0.0.0/8`,
`172.16.0.0/12`, `192.168.0.0/16` or `100.64.0.0/10` is dropped before it leaves the box. The rules
live in Docker's `DOCKER-USER` chain, so they cover the bridged containers only — the host-networked
dashboard, which polls the same node for sync state, is not behind them. Treat the private-range
requirement as the contract and don't rely on the firewall to catch a public host for you.

---

## See also

- [Operations & Maintenance](operations.md) — the full `pithead` command reference and
  troubleshooting.
- [Architecture](architecture.md) — how the services use these settings, and the XvB switching
  engine behind `xvb.*`.
