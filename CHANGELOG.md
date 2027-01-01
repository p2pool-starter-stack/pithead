# Changelog

All notable changes to **Pithead** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Pithead ships as **one product, one version** — the version lives in the top-level
[`VERSION`](VERSION) file and every released image is tagged with it. Releases are cut
per the process in [`docs/dev/releasing.md`](docs/dev/releasing.md).

## [Unreleased]

### Added

- The lean Earnings page says why payout tracking is unavailable for each chain, from a new
  `tracking_unavailable_reason` field in the earnings summary (#4786).
- The dashboard state's `donation` block carries the expected monthly XMR cost of the project
  donation, from recorded payouts or the network model, with the basis named (#3705).
- A bounded, redacted log API: `GET /api/logs/<service>` returns up to 500 lines with a `since` cursor and `/follow` streams new lines, behind the dashboard login and served only when the new `dashboard.mode` is `api` or `both`. The support bundle and the API share one redaction pattern file (#3978).
- Service diagnostics shows the Tor snapshot under **Tor** after a health check, and the lean preview's Settings page has a **Tor diagnostics** group. **Check Tor now** shows a read-only Tor snapshot: circuits counted by state and purpose, consensus valid-after, valid-until and age, entry guards counted by status, bootstrap progress and its last change, and the Tor version. A stalled, refused or cut-off control port shows as `unreachable`, and the consensus then falls back to the data-directory file. `./pithead support-bundle` carries the same snapshot as `tor-diagnostics.json`, and Tor auto-heal alerts add a one-line summary (#4262).
- Appliance reboot and clean power-off in the lean UI preview's Advanced > Maintenance section,
  with typed confirmation and host-side cooldowns (#2384).
- Opt-in payout confirmation through a remote Monero node: `monero.view_key` with `monero.mode: remote` starts the view-only wallet against the configured node. The Privacy profile scans only through Tor, which cannot reach the private address that `monero.remote.host` needs, so `apply` refuses the combination there. Earnings names the reason when tracking is incomplete. Tari stays local-node only (#2866).
- An on-box egress watchdog: every egress check compares the host audit table's `would_drop` counter with the previous check and records `clean`, `allowlisted`, `operator-choice`, `leaking` or `not-observed` in `egress-status.json`, with the rise and the time it was first seen. The host audit table counts the flows the egress map lists for the host and the clearnet paths the operator chose apart, so only traffic outside both reads `leaking`. `doctor` and `./pithead egress-status` show it, and a rise sends one `clearnet_exposed` alert, cleared once the counter stops rising for a check interval (#4385).
- The host control channel has `power-reboot` and `power-shutdown` actions for an appliance. The host
  checks the typed `REBOOT` or `SHUTDOWN` word, refuses during an OS update or its uncommitted-slot
  window, stops the stack, then runs `systemctl reboot` or `poweroff` (#4084, host half of #4052).

### Changed

- Changing the recorded `workers.list[].rig_id` of a rig under the same name is now accepted only
  as a replaced boot stick: one entry, at the same position, and only `rig_id`, `host`, `port`,
  `control_port`, `token` and `api_token` differ, with the new stick's own credentials (#5043).
- Bump the Tari node and wallet to v6.3.0-mainnet, digest-pinned, and move the vendored gRPC schema
  to the v6.3.0 tag (`c0055e8`). The wallet now shuts down on SIGTERM, and its stop timeout rises
  from 10 to 60 seconds (#2919, tari#8063); a wallet that does not exit makes a stop, restart,
  upgrade or apply wait that long. Upstream removed the template-registration and
  validator-eviction-proof RPCs, which no dashboard caller uses. The v6.3.0 payout wallet migrates
  its database on first start, one way: it can mark previously imported outputs invalid, and an
  older wallet cannot read the result. When a Docker upgrade fails and goes back to the previous
  release by itself, it now leaves the wallet stopped, also after a repeated failure, and names both ways on: finish the upgrade, or
  clear the wallet volume and rescan from `tari.payout_scan_birthday`. Mining and payouts go on
  meanwhile. Any other way back to an earlier Pithead version (an appliance slot fallback, or
  starting the kept previous directory by hand) needs that rescan too.
  The release that carries this pin must declare a data migration (`PITHEAD_DATA_MIGRATION=true`) in
  its appliance bundle.
- The appliance's Docker Compose moves to v5.8.1, still with containerd v2.4.4, and its Cosign to v3.1.7.
- The Monero, P2Pool and xmrig-proxy images are rebuilt on the current Ubuntu 24.04 base with the fixed `dpkg` and `perl` packages, and the dashboard and appliance images on their current bases (#5068).
- P2Pool moves from v4.18.1 to v4.19. It fixes a possible deadlock while merge mining Tari and another one after a
  failed block template update. Its log now warns when a miner that connects to it directly is not ready for Monero's
  next network upgrade; rigs behind the shipped xmrig-proxy are not checked.
- xmrig-proxy moves from 6.26.0 to 6.27.0.

### Fixed

- The setup wizard keeps a setting typed under the Performance or Privacy profile even when it
  equals the Balance default, including after a refused node check (#5028).
- The appliance's Podman events go to a file (`events_logger = "file"`) instead of the journal, so
  routine health-check events no longer fill it (#4884); the egress check no longer calls `sudo`
  when it already runs as root (#4886); and the miner-recovery guard re-reads the proxy through
  `podman exec` about every two minutes, not every 30 seconds, while the miner is connected (#4885).
- Stopping the Tari payout wallet no longer has to end in SIGKILL: its container drops every
  capability and lacked `KILL`, so its init could not pass the stop signal to the wallet. Compose
  and the Quadlet unit now keep it (#2919).
- On an appliance with the log-only host egress audit table not loaded, `pithead doctor` now says to
  restart the machine, and `./pithead up` loads the table from the egress map in the image when the
  install directory has none (#4955).
- Tor's `torrc` now sets `AvoidDiskWrites 1`, which tells Tor to write its state file less often. A saturated circuit history that Tor repairs while it runs reaches the file within an hour instead of at once, so `tor-recover` and `doctor` can read the older state until then (#4445).
- The Monero payout view key no longer reaches `wallet-rpc` as an environment value: it is delivered as an owner-only file mounted read-only, like the Tari view key, so `docker inspect`, `podman inspect` and `systemctl show` no longer print it (#4198).
- On a DIY Docker host, the boot unit's host egress audit line lost its quotes under systemd, so the audit table was missing after a reboot until the next `./pithead up` (#4385).
- The support bundle and the dashboard's service logs now also hide what follows `NAME=` when the name ends in an upper-case credential word, as in `MINOTARI_WALLET_VIEW_PRIVATE_KEY=…` or `MONERO_RPC_PASSWORD=…` (#4888).
- The appliance no longer stays down when the rebuild of a damaged container image store is interrupted: the store is moved aside before it is deleted, and a store that is missing layer directories is rebuilt too (#5026).
- Tor auto-heal now works on **No login** appliances through a host-restricted healing channel. General dashboard control remains disabled, and state recovery retains its evidence, onion-identity, lock and six-hour cooldown checks (#3166).
- XvB sync regression tests now check real stored stats, reward estimates and raffle wins. Failed fetches and unparseable round aggregates must retain the last good readings and freshness timestamps; a local failure-count update remains allowed (#3056).
- The change history of a worker now shows "Replaced by a newer change" when a rig with RigForge 1.20.0 reports that a newer change or upgrade replaced this one before it started. Before, the entry could stay "Queued on the rig" (#4873).

### Security

- The apply preview and the console change list no longer print the old or new value of the proxy control
  token, the Tari explorer URL, or a key that has no description of its own and is named for a token,
  password, secret, auth, key, credential or cookie; they report that it changed. The worker API auth mode
  is printed only when both values are known modes. The dashboard's review dialog and the USB-stick
  configuration screen no longer show the Tari explorer URL or the worker API auth value, and the USB-stick
  screen no longer shows a per-rig `api_token` (#4848).

## [2.0.5] - 2027-01-04

Pithead 2.0.5 is a patch release after 2.0.4. It keeps webhook and ntfy alerts on Tor, adds a view of the
host's own outbound traffic, restarts a stalled monerod and rotates stuck Tor guards, retries alerts that
could not be delivered, fixes the Workers hashrate columns and a clean-shutdown fault on the appliance,
and updates Monero, Tor and several image and toolchain packages.

It removes one configuration key, `notifications.tor`, adds one optional key that the dashboard writes itself, `workers.list[].rig_id`, opens no new port to the network and changes no defaults. The built-in miner now has an API that listens only on the machine itself (127.0.0.1:8081). RigForge stays at 1.19.0.
Read **Before you upgrade** first: eight cases need a change before or right after the update.

### Before you upgrade

1. **Alerts to a LAN host by name** (webhook or ntfy, such as `http://alerts-server/...`, used with `notifications.tor: false`): change the address to the host's private IP. A name is always sent over Tor and will not reach a LAN host.
2. **If `config.json` has `notifications.tor`**: delete the key. `true` is dropped for you; any other value stops `apply`, and upgrades drop it with a warning, so alerts that went direct will go over Tor.
3. **Appliance reached over IPv6 only**: give it an IPv4 address. The wired interface no longer takes IPv6 from router advertisements or DHCPv6.
4. **Appliance with `network.tor_egress_firewall: false`**: the firewall is now enforced anyway. Anything that relied on direct outbound traffic stops. Remove the key before upgrading and before taking a backup: after the upgrade, dashboard saves are refused until it is removed, removing it must be saved together with another change, and a backup that holds it cannot be restored (#4928).
5. **Non-ASCII dashboard password used with onion access**: it needs at least 16 characters (bytes counted before). On the appliance, change a shorter one before you update, or the update rolls back to 2.0.4. After updating, keep an ASCII password while you may still need to go back to 2.0.4, which may not boot with a non-ASCII one.
6. **Remote Monero node set by host name or public IP address**: set `monero.remote.host` to the node's private IP address. An existing stack keeps mining if the egress firewall lets P2Pool reach the node, and a backup that holds the old address still restores, with a warning. Until the address is changed, the dashboard does not read that node, other configuration changes are refused, and miners fail over about 10 minutes later than before when the node goes down. No "Monero node down" alert is sent for it, and Telegram `/status` and `/sync` show it as synced (#5030).
7. **A tool of your own that calls `get_transaction_pool` on the node's published RPC port** stops working: Monero 0.18.5.5 refuses that call there. Pithead's own services do not use it.
8. **Appliance on a network that blocks NTP (UDP 123)**: allow NTP to the server your router announces or to Debian's pool. Only first boot and Set up again still correct the clock over HTTP, and Tor needs a correct clock (#4962).

### Added

- The **Stack Topology & Egress** panel shows the host's own traffic: a scope pill, host nodes for time sync, OS and release fetches and image pulls, and a count of the new outbound packets the host audit saw, expected traffic included. The audit loads on the appliance and on source checkouts, not on release-bundle installs. The audit only counts and logs; it blocks nothing. `doctor` shows the same counters, and `GET /api/system/egress-audit` exposes them (#4293, #4426, #4943).
- The dashboard shows **Data loop stalled** when it has completed no poll for 15 minutes, and **Dashboard storage busy** when it is serving an older reading because the database is locked (#4720).
- A rig that reports an identity id is matched by that id, then by name, then by address, so it keeps its record when renamed. A rig reports one only if `rig_id` (32 lowercase hex characters) is set in its RigForge `config.json`; it is empty by default, and appliance rigs do not set one yet. Adopting such a rig records the id as the optional `workers.list[].rig_id`. Two machines reporting one id are flagged and controls are blocked for that record until one is re-keyed; moved hardware is logged as information (#4535, #4646).
- Each release attaches `os-packages-<tag>.txt`, the list of OS packages in every published image (#4407).

### Changed

- Webhook and ntfy alerts always go over Tor, except to a private IP address, which is now posted directly. The switch that sent every alert directly is gone, so a LAN target given by host name no longer works (#4723).
- The appliance no longer accepts `network.tor_egress_firewall=false`: a change that sets it is refused, and a saved value is overridden with a warning (#4723).
- The appliance's wired network uses DHCP for IPv4 only and ignores IPv6 router advertisements (#4722).
- Outbound dashboard traffic uses a separate Tor circuit for each purpose (notifications, update checks, health probes, XvB and prices), and a public address with no usable proxy is refused instead of being dialled directly (#4260, #4304, #4347, #4360, #4361, #4363).
- Password length is counted in characters, the same way in every locale. A non-ASCII password now needs 16 characters, not 16 bytes, where the 16-character minimum applies (#4484).
- Tor is updated to 0.4.9.18 (#4683).
- Monero is updated from 0.18.5.1 to 0.18.5.5. The node's published RPC port now refuses `get_transaction_pool`, so a tool of your own that calls it there stops working. Pithead's own services do not call it (#4910).
- `monero.remote.host` must be a private IP address when you set it. `setup`, `apply` and dashboard changes refuse a host name or a public IP address; the browser setup page accepts a name on your network and stores the address it has at that moment. `upgrade`, boot and restore keep an address already stored, with a warning; `apply` and dashboard changes are refused until it is changed. The dashboard reads the node only at a private address (#4260, #4925).

### Removed

- The `notifications.tor` configuration key. `true` is dropped with one log line. Any other value stops `apply` with a message naming the key; boot, `setup`, `backup` and restore drop it with a warning, so an appliance update does not fail on it (#4726).

### Fixed

Mining and node health

- A stack that already has a remote Monero node set by host name or public IP address keeps mining after the update if the egress firewall lets P2Pool reach the node, and a backup that holds such an address still restores. `upgrade`, `restore` and `doctor` warn, and the dashboard's Node Health row says **Not read** and what to change. If that node goes down, miners fail over about 10 minutes later than with a private address (#4925, #4924).
- A monerod that keeps live peers but stops storing blocks is restarted, within one restart budget shared with the other monerod healers (#4200).
- Tor no longer logs an obsolete-option warning at every start: the `WarnUnsafeSocks` setting is removed. Its IP-only SOCKS warnings still print; Operations explains why they are expected (#4782).
- With `tor.auto_heal`, which is on by default only on the appliance, a Tor stuck at 95% with circuits refused is asked to pick new guards instead of being restarted, at most twice in 24 hours; a saturated circuit history still gets the state reset, and disruptive steps wait while circuits are completing and are at least 60 minutes apart. New guards and the state reset also need `dashboard.control.enabled`, which is on by default only on an appliance with a login (#4339, #4627, #4712).
- The dashboard readmits `xmrig-proxy` within the normal recovery window after a stack recreate, instead of holding it for up to 10 minutes on a reading that had not come back yet (#4256).
- The dashboard stops the mining proxy again if it is running while a required node is still down (#4480).
- The mining guard keeps an active hold when it can no longer read the container it is holding on (#4471).
- XvB remainder donations are no longer cut short against the wrong cap, which could push the donation above its cap (#4473).
- The appliance's miner recovery no longer loses its signal on an unreadable reading, and a backup no longer restarts the built-in miner twice (#4705).
- While the CLI holds the host lock, the dashboard waits at most 30 seconds for it and carries on, instead of freezing state updates and alerts (#4478).

Alerts

- An alert that no channel accepted is retried, including "payout confirmed" (#4421, #4475).
- A container already unhealthy when the dashboard starts raises an alert and later a recovery message (#4474).
- One failed Tari explorer fetch no longer produces a false "following the chain again" (#4476).

Dashboard

- The appliance's built-in miner shows its own readings in Workers, marked **this machine**, instead of appearing as a rig that is not adopted (#4714).
- The Workers table has one 1m and one 10m hashrate column, using the rig's own reading when it mines here, so a hashing rig no longer reads 0.00 H/s (#4721).
- DOWN rows sort together in the Uptime column, and rigs that send no name are tracked separately (#4472, #4718).
- **Adopt this rig** and the upgrade controls look like buttons (#4716).
- An expired session reloads to the sign-in page at once instead of sitting on "Reloading…" (#4408).
- The **Expected vs Actual** card says the payout side is wallet-wide, shows "at least N%" when history is shorter than the window, and explains a withheld percent (#4267).
- The newest point is no longer missing from some charts (#4877).
- The egress panel no longer calls host-networked Caddy firewalled, no longer shows the old "dev donation" label, and does not trust a status file dated in the future (#4257, #4834, #4844).
- After a System update the control no longer offers the version just installed. This takes effect from the update after this one (#4761).
- Lower dashboard CPU and disk writes: the health check no longer starts Python, state and metrics requests do less work, the worker detail page is indexed, and unchanged rows are not rewritten (#4469, #4470, #4477, #4514, #4605).

Appliance

- The appliance no longer runs `htpdate`, which asked two public websites for the time over plain HTTP, outside Tor, about every 30 minutes. First boot and Set up again still ask `www.debian.org` when NTP has not set the clock. On a network that blocks NTP, other boots no longer correct the clock (#4962).
- Containers stop in order at shutdown, and empty directories left under an unmounted overlay are cleared at boot, so a later stop or reset no longer fails with "directory not empty" (#4696).
- The support bundle keeps every boot when it is over its size cap, collects each container's log, and reports a unit that is not installed as missing (#4715).
- The boot waits up to a minute for an IPv4 address before writing the Caddyfile and certificate, so a late address is no longer left out (#4715).
- A loopback-only appliance no longer installs the LAN check timer only to remove it (#4675).
- An OS update refused because of the clock or an expired certificate says so, instead of reporting a failed signature and deleting the staged bundle (#4616).

Command line and setup

- On a release install, `upgrade` makes the new version the current one only after the dashboard, P2Pool and Tor are healthy; a P2Pool that the dashboard holds back while the node is not ready also passes. If they do not become healthy, or the start fails, it says which service was the cause and tries to start the previous version again. That needs a versioned `pithead-vX.Y.Z` install whose `current` link still points to an earlier version beside it. If that start fails too, the message gives the command for it. On any other release install, and after a one-click upgrade done in place, the previous version is not started again: containers that were already replaced run the new version, the others still run the previous one. Fix the cause and run `./pithead upgrade` again. With a P2Pool that is running but slow to start, it can take up to 13.5 minutes until `upgrade` gives up. If the new version had already started a newer Tari major version, the previous version is not started again, and the message says what to do (#4406).
- When a command-line `restore` fails, or is stopped with Ctrl-C or `kill`, while it replaces files, the previous `config.json`, `.env` and `Caddyfile` are put back. Data folders already copied are not undone. After `kill -9` or a power loss nothing is put back; the previous files stay beside the new ones as `*.restore-old.*` copies (#4493).
- A dashboard password longer than 72 bytes is refused with the limit named, instead of failing later with a misleading message (#4858).
- On Docker installs with LAN access on, `monerod` and `tari` come back after a Docker restart without a reboot (#4719).
- `doctor` and setup count data already stored before warning about disk space (#4744).
- `apply` with `p2pool.stratum_tls` creates the certificate when the account running it cannot write to `data/proxy-tls` (a root-owned folder, or an account other than uid 1000) (#4351, #4943).
- Interrupted writes of configuration and secret files no longer leave a partial file; `doctor` names the coreutils implementation, for hosts such as Ubuntu 26.04 (#4571).
- A factory reset whose reboot fails is disarmed instead of firing at the next boot (#4483).
- The setup prompt validates a typed host name (#4486).
- A registry connection reset is reported as a network error, not as a release key mismatch (#4642).
- `version` and the timer commands no longer run `git` (#4485).

### Security

- Checking release signatures no longer contacts `tuf-repo-cdn.sigstore.dev` outside Tor at every start. Two cases still do: a one-click upgrade from 2.0.4 or earlier, once, and `install.sh` on a host that already has its own `cosign` (#4983).
- Hardening of how replies from rigs and the XvB service are checked, how the dashboard's requests to the host are handled, how host steps write files, how the node login is passed to tools, how the Tor-only egress rules are kept while the stack stops, is reset or is uninstalled, and how one-click upgrade downloads are fetched.
- The appliance's container control proxy is granted only start and stop, matching Docker installs (#4790).
- Stricter input checks when the appliance writes service units, and release images no longer honour the OS update test override (#4258, #4297).
- The dashboard, monero, p2pool and xmrig-proxy images install current glibc builds and the shadow-utils fix for CVE-2026-150246 (`login` and `passwd` 1:4.13+dfsg1-4ubuntu3.4 in the monero, p2pool and xmrig-proxy images; `login.defs` and `passwd` 1:4.17.5-0+deb13u1 in the dashboard image). The dashboard image also takes the fixed libzstd (#4604, #4706, #4807, #4849).
- The Tor image takes the fixed busybox, and the Caddy image digest is updated (#4683, #4849).
- The appliance's Docker Compose and Cosign are rebuilt on Go 1.27.5 with `golang.org/x/net` v0.64.0 and a `klauspost/compress` past CVE-2026-116591 (v1.20.3 in Compose, v1.20.2 in Cosign). Compose takes containerd v2.4.4, which addresses CVE-2026-156993, CVE-2026-156994 and CVE-2026-53490; Pithead uses none of the affected functions. Cosign moves to 3.1.6 with `go-jose` v4.1.9, which fixes GHSA-2x42-5f92-cm4x, GHSA-vv3j-mww7-7h5p, GHSA-m887-h3mp-ww97 (CVE-2026-154345) and GHSA-8984-84r5-8mvx (#4330, #4753, #4849, #4871, #4952).
- The dashboard moves to urllib3 2.8.1, which fixes CVE-2026-141414 (a server the dashboard reads could make it buffer a chunked response past its size cap), CVE-2026-141412, CVE-2026-141413 and CVE-2026-141415 (#4940).
- The release verifier image moves to Cosign 2.6.6, which fixes GHSA-fx35-mq7g-6g98, GHSA-vv3j-mww7-7h5p and GHSA-m887-h3mp-ww97; the next `up` or `upgrade` fetches it (#4849).

### Known issues in 2.0.5

The [known issues listed for 2.0.4](https://github.com/p2pool-starter-stack/pithead/blob/main/CHANGELOG.md#known-issues-in-204), including those it carries over from 2.0.3, 2.0.2, 2.0.1 and 2.0.0, still apply, except #4192, which is fixed above, and #4121 where both `tor.auto_heal` and `dashboard.control.enabled` are on: Tor is then asked to pick new guards, at most twice in 24 hours. Both are on by default on an appliance with a login; any other install still has #4121. The 2.0.0 note on reopening System update (#3430) still applies to the update to 2.0.5: reload the page before using System update again. These are new or still open:

- With Tari payout confirmation on (`tari.view_key`), someone who knows your Tari address can make the view-only wallet show an incoming amount that is fake ([GHSA-g2r4-jvjg-h942](https://github.com/tari-project/tari/security/advisories/GHSA-g2r4-jvjg-h942)) or that the sender can take back ([GHSA-5r6r-2862-6rxx](https://github.com/tari-project/tari/security/advisories/GHSA-5r6r-2862-6rxx)). The Tari update planned for 2.0.6 (#4856) is for the first. The second lists no patched version, so do not expect that update to fix it.
- `upgrade` stops if P2Pool or Tor is not healthy within 13.5 minutes, for example while the Monero node is unreachable or catching up and the dashboard is not holding P2Pool back, or while Tor is stuck below 100% (#4121). Nothing is lost: once the node is synced and Tor has finished starting, run `./pithead upgrade` again in the folder of the new version (#5029).
- An appliance that runs the stack and starts while the internet is down restarts once by itself. If the internet is still down then, the machine stays on but the stack stays off, also after the internet returns: the image signature check at start needs the network. This can happen when a power cut takes the router down too. Reboot the appliance once the internet is back. An appliance rig does not run this check (#5032).
- A power cut while the appliance starts its containers can damage the stored container images. The repair at the next start can fail, and the stack then stays off with a misleading signature error in the journal. Funds, settings and chain data are not affected; the view-only payout wallets are set up again from your view keys. A fix is planned for 2.0.6 (#5026).
- The Monero payout view key still reaches `wallet-rpc` as an environment value, so whoever can run `docker inspect` on the host can read it, on the appliance with `podman inspect` (#4198).
- Updating rigs from the dashboard, announced for 2.0.5 in the 2.0.4 notes, is not in this release. An appliance rig is still updated by booting a newer USB stick or re-flashing it (#1837, #4140).
- After a stack recreate the proxy could stay stopped for minutes. A fix is included, but it is not yet confirmed on a live run (#4138).
- Tor's cached directory can go stale on a long-running appliance, leaving nodes without peers until a restart (#4261).
- A rig can announce itself as `pithead.local`, and name conflicts are not reported (#4648).
- Header "Total Hashrate" and "shares in window" can read wrong for a while after a proxy outage or restart (#4590, #4592).
- An unhealthy appliance update can fall back late and block rollback (#3674).
- Tari over Tor can be offline for long periods (#2508).
- Scanner finding (CVE-2026-140044) in the busybox of the Docker socket proxy image, awaiting a fixed image (#4676).

## [2.0.4] - 2026-11-24

Pithead 2.0.4 is a patch release after 2.0.3. It bakes RigForge 1.19.0 into the appliance image
(read the RigForge-only note below before updating such a rig), moves XvB donation mining to the EU
server, adds a sign-in page, a windowed support-bundle and log export, per-service and Restart all
buttons in Service diagnostics, and a Tor auto-heal that no longer stalls, stops serving stratum work
when the node cannot make valid work so rigs fail over to their backup pool, labels where each rig
mines, and clears the image-scan findings in the Go toolchain and containerd.

It adds and removes no Pithead configuration keys. It changes these defaults: `monero.out_peers` from
48 to 24 (#4078), `xvb.url` to the EU server with a saved NA host moved on the next apply (#4308), Tor's
`SocksPort` binds the bridge address instead of the wildcard address (#4047), and Caddy moves to 2.11.9.

### Added

- `./pithead support-bundle` on a Docker host takes `--since` and `--until` (or `--hours`) and writes the
  same windowed `.zip` and manifest as the appliance: every container's full log for the window instead of
  the last 200 lines, the DIY egress and LAN-guard units from the journal, and an engine or journal that
  cannot be read recorded in the manifest (#4130).
- The appliance support bundle (the **Support bundle** card and `pithead recovery-bundle`) now carries state snapshots beside the journal: `doctor.json`, monerod, Tari and P2Pool status, Tor control-port and guard state (never a key), network, time, container (exit codes and image digests), RAUC, boot-slot and coredump records, Caddy access logs for the window with credentials removed, the files saved under `/data/pithead/support/`, a `/data/pithead` marker listing, and an uncapped dashboard history export with `ping_failures` and the control audit events. Every step has a time limit and the whole collection a total limit; a step that times out or fails is recorded in `manifest.json` and the bundle is still produced (#4128).
- The Service diagnostics card has a **Restart all** button (typed `RESTART`, refused during an OS
  update, an uncommitted slot, a held host lock or a restart in the last two minutes, and riding out the dashboard's own restart) and a
  **Reset Tor state** button on the Tor card that runs the existing gated Tor recovery with its own
  30-minute budget and returns the gate's refusal reason (#4064, #4063).
- The dashboard and the configuration view now open on a sign-in page instead of the browser's
  password prompt. It has a "Remember me" box (30 days, renewed while in use; otherwise the session
  ends when the browser closes or after 8 hours idle) and a "Sign out" button. Changing the password
  ends every session, wrong passwords are rate-limited, and scripts keep using HTTP basic auth with
  the same credentials (#4089). On a full data disk an existing session still passes the gate, a
  restarted dashboard still starts and reports `db_healthy:false`, and signing in says the data disk is
  full instead of failing with a server error (#4199).
- The dashboard's **Export logs** card (Backup tab) has a time-frame picker (last 1 h, 6 h, 24 h, 72 h or 7 days, or a custom start and end), shows how far back the logs reach and flags a range that goes further, and collects and downloads the `support-bundle-<UTC timestamp>.zip` with one click, showing the window the manifest recorded. It is always available, on the appliance and on DIY, whether or not `dashboard.control.enabled` is on: with the switch off the host runner serves only the export, and config editing, restart and the other control actions stay off. With a dashboard password set, every export route needs the login (#4129).
- The appliance update channel is read as untrusted data: https-only fetches to the release hosts
  over Tor with remote DNS, response size caps, release-tag validation before any URL or path, and
  stale or replayed channel reporting in Check for updates (#4011). The appliance rootfs also carries
  the on-demand Tor client the rig update will use in 2.0.5 (#4139).
- The Service diagnostics card has a **Restart** button for each of tor, monerod, wallet-rpc, tari,
  tari-wallet, p2pool and xmrig-proxy. It goes through the host control channel, is refused while the
  LAN guard is not ready or the host lock is busy, allows one restart per service every 120 seconds
  and is audited (#4062).
- The header shows **Mining paused here** and its reason (stratum closed, node out of sync, node syncing or
  P2Pool isolated) with the number of rigs on a backup pool, and the dashboard shows a **Monero node
  offline** banner when monerod is red or, with `tor.auto_heal` on, when Tor egress has been down past
  the 15-minute window. The banner needs no Tor to display (#4073, #4079).
- The Workers table says where each rig mines: "on backup pool", "not connected to this Pithead" or
  "mining location unknown". Rigs mining elsewhere no longer count in Workers Alive or Total Hashrate,
  a `DOWN` row explains itself, the rig's own hashrate has a separate "Rig telemetry 1m" column, and a
  proxy client with no rig name is listed as an unnamed proxy worker (#4071, #4072).
- Failed Healthchecks pings are recorded in a ring table and shown on the health page, without the
  ping URL (#4037).

### Changed

- When P2Pool or monerod cannot make valid work (a peerless monerod that still reports synchronized, a
  monerod stalled behind P2Pool's peers, P2Pool without peers or ZMQ, or a monerod, p2pool or tor
  container down or unhealthy), the dashboard now stops `xmrig-proxy` after a debounce so rigs fail
  over to their backup pool, and readmits them only when every trigger has been clear for 60 seconds.
  Before, only an unreachable node stopped the proxy. The log names every trigger that held the proxy
  and why readmission stayed blocked (#4046, #4165). After a stack recreate the proxy can stay stopped
  for minutes even though every service is healthy; the root-cause fix is planned for 2.0.5 (#4138,
  #4160).
- The Healthchecks.io ping runs in its own task every 60 seconds with a 30-second hard deadline and a
  fresh-circuit retry, so a stalled collector or a long apply no longer reads as a down server, and the
  Tor healer's first repair comes after 5 minutes of failure instead of 15 (#4135).
- Tor's `SocksPort` binds the bridge address instead of the wildcard address and `WarnUnsafeSocks 0`
  silences the IP-only SOCKS warnings that monerod and Tari gossip dials produced several times a
  minute (#4047).
- Caddy is updated from 2.11.7 to 2.11.9.
- XvB donation mining now defaults to `eu.xmrvsbeast.com:4247`, because XMRvsBeast is retiring its NA servers. A saved `xvb.url` on `na.xmrvsbeast.com` (any port) is moved to the EU host with the same port on the next apply, the prior file is kept as `config.json.bak-xvb-na`, a custom host is left alone, and Tor routing is unchanged (#4308).
- The appliance support bundle (the dashboard's **Support bundle** card and `pithead recovery-bundle`) is now one `.zip` for a chosen start and end time (`--since` and `--until` on the CLI, `since` and `until` on the control request; `hours` still works). It holds the whole system journal, the kernel log, the boot list and a journal per Pithead and quadlet unit read from the installed unit files, redacted, with a `manifest.json` that records the windows, the oldest retained entry, the journald usage and every truncated, empty, missing or failed file. Oversize files keep their oldest and newest lines instead of the bundle being refused, and the journald cap is raised from 200 MiB to 400 MiB to cover 168 hours at the log volume reported for a loaded test box (#4127).
- The appliance image bakes RigForge 1.19.0. Its prebuilt XMRig is the same 6.26.0 pin with the zero donation default and minimum, so a fresh image and an upgraded rig start mining without an XMRig rebuild; the vendored RigForge contract fixtures move to v1.19.0 with the pin (#4230, #4300).

### Fixed

- After an apply or restart that restarts monerod, the dashboard no longer stops `xmrig-proxy` about
  90 seconds after monerod is synchronized again. The "P2Pool reports monerod is not synchronized"
  guard now counts only a line from the last 30 seconds, instead of any line from the last 2 minutes
  (#4138).
- A rig whose miner stays at zero hashrate or without a pool connection for 120 seconds (for example after the coordinator's stratum port restarts) now has its XMRig restarted by `pithead-miner-recovery`, at most once every 300 seconds (#4387).
- On the appliance, a built-in miner that lost its stratum connection because `xmrig-proxy` was
  recreated (an apply, a compose restart or a recovery-boot migration) is restarted at once instead
  of after five minutes of idle readings. The root cause of the stall is still not established
  (#3375).
- On the appliance, opening **Set up again** on a committed slot no longer leaves the boot-slot try
  flag raised, so powering off or rebooting without choosing no longer boots the previous release
  (#3960).
- P2Pool with no incoming or outgoing peers for 15 minutes is restarted with a 20, 40 and 80 minute
  backoff, at most three times a day, with an audit row and a warning when the cap is reached. A
  monerod with no outgoing peers for 5 minutes after any Tor start is restarted once per Tor start,
  with or without `tor.auto_heal` (#4077, #4076).
- On the appliance, when the boot health gate cannot clear the chain-service migration hold it prints
  a FAULT line naming the recovery and releases the chain services anyway, instead of leaving node,
  P2Pool and proxy down with nothing in the boot journal (#3983).
- A release now tags and bundles exactly the commit that was gated: publish refuses if HEAD moved or the
  tree is dirty, a tag already on origin or an already-promoted registry tag stops the cut, and the
  tag is created on the gated commit (release tooling only).
- On the appliance, a wedged Tor — one whose boot never finishes because the circuit-build history
  on the data partition is saturated — no longer costs the committed slot its fallback. The boot
  health gate commits when the dashboard answers and every failing check is that network fault,
  names the fault in the boot log and in the update's recorded outcome, and leaves the return to the
  previous version unspent for a copy that is genuinely broken. That includes the case where
  `compose up` itself refuses because Tor is unhealthy: the boot now goes on to the gate window
  instead of rebooting at once (#4049).
- `./pithead restart tor`, a bare `restart` and the dashboard's restart now wait for Tor to report
  bootstrapped and then restart a running monerod themselves, so it re-dials through the new Tor
  instead of staying at 0 peers when compose did not cycle it (#4063); a bare restart and Restart all then also restart the tari container, when the stack has one, so it starts after Tor (#4064).
- The Tor egress auto-heal no longer stalls when the host refuses NEWNYM. A rejected refresh now
  spends its rung and the ladder moves on to a host-gated state reset and then a Tor restart,
  capped at four per rolling day, instead of repeating NEWNYM forever. `tor-recover` accepts a
  sustained outage, a wedged control port or a stalled bootstrap as reset reasons when egress is
  still down, the heal reads Tor's control-port circuit state, and giving up is written to the
  host audit log. Past the cap the heal keeps probing every 15 minutes and re-alerts at most once
  an hour, naming the outage length, until one recovery notice on egress returning (#4075).
- A dashboard tab left open across a restart, rollback or update now reloads itself: it notices a
  changed version or the first successful refresh after the disconnected banner, shows "Pithead was
  updated or restarted. Reloading…" and reloads once the dashboard answers, at most once every 2
  minutes (#4057). OS-update and Configuration requests from a stale tab show "Pithead restarted or
  the page is out of date. Reloading…" instead of `HTTP 401`, `HTTP 403` or the browser's own network
  error, show the server's text for other failures, and a plain-text error no longer surfaces as a
  JSON `SyntaxError` (#4058). An unsaved Configuration draft survives the reload in the tab's
  `sessionStorage`, without any secret you typed (#4060).
- Rig upgrade, Adopt rig, Backup, the onion client-key request and the service diagnostics show the
  same stale-page message and reload instead of `HTTP 401`, `HTTP 403` or a browser network error, and
  show the server's text for other failures (#4059).
- Payout confirmation skips a scan when the view-only wallet does not hold the configured payout address,
  so an address change no longer files the old wallet's payouts under the new address or alerts on them.
- XvB request failures no longer write the payout address or the submit URL into the dashboard log.
- The setup wizard keeps a worker's `api_token` instead of dropping it.
- The setup wizard's failed screen no longer breaks when the host's error text ends in a cut-off character.
- A failed write when applying a configuration change from the dashboard returns a server error and is
  logged, instead of reporting "Body must be JSON".
- Tor's `MaxClientCircuitsPending` is raised to 64 and `monero.out_peers` now defaults to 24 (was 48),
  so monerod, Tari and P2Pool onion dials no longer sit at Tor's pending-circuit ceiling right after
  boot. A `config.json` without `monero.out_peers` re-renders at 24 on the next apply; an explicit value
  is kept (#4078).
- On the appliance, the dashboard's own schema migrations no longer run before the booted A/B slot
  commits. `pithead-boot` defers them while the slot is uncommitted, so an update that falls back
  leaves the previous release on the schema it understands, still recording payouts (#3998).
- On the appliance, the address watch no longer restarts a dashboard Caddy that already serves the
  current files. When an apply, `up` or a control commit re-renders the dashboard certificate or the
  Caddyfile, it restarts Caddy itself, and the next five-minute watch tick now records those files
  and names them in its log instead of restarting a current Caddy and blaming an address change that
  did not happen. The watch restarts Caddy only when its own render moved the files it serves — or
  for the restart a failed attempt of its own left owed — and only while it holds the stack mutation
  lock, so its restart no longer overlaps an apply, an `up` or a control operation; a busy lock
  defers the render and the restart to the next tick, and when an apply lands in the same tick gap
  as an address change the apply's restart stands (#3987).
- The Service diagnostics card's log and health-check controls are styled as buttons instead of plain
  text (#4109).
- A configuration whose data directories are nested (for example `p2pool.data_dir` containing
  `monero.data_dir`) is refused, naming both keys, instead of letting a reset of one wipe the other.
- A data directory written with a trailing slash (`/srv/`, `/home/user/`) is held to the same system,
  home and mount-root refusal as the same path without one.
- `./pithead config-reset` now also removes the Tari wallet database volume, whose password lives only in
  the removed `.env`, so Tari payout confirmation no longer breaks after a reset.
- The `curl | bash` installer reattaches the terminal before `./pithead setup`, and stops with a clear
  message when none is available.
- A hand-edited `dashboard.secure` of `"TRUE"`, `1` or `"yes"` now renders the TLS Caddyfile, matching
  `doctor`, instead of silently serving plain HTTP.

### Security

- The appliance rootfs builds Docker Compose and Cosign with Go 1.26.11, clearing CVE-2026-97054
  in both binaries' standard library (#4265), and builds Compose v5.7.2, whose containerd v2.4.2
  clears CVE-2026-95839 (#4291, #4279).

### Notes

- **RigForge-only appliances: 2.0.4 changes the rig — RigForge 1.19.0.** RigForge 1.19.0 seeds
  `tor_socks5` `127.0.0.1:9050` on an appliance rig and fails closed when nothing listens there, and
  the appliance rig runs no Tor proxy at that address. A rig therefore refuses `upgrade --check`, the
  XMRig clone and a remote upgrade, and `doctor` warns on its `tor-socks5` row. The rig rewrites its miner
  config on every boot without `tor_socks5`, so an override set on the rig does not persist. RigForge also refuses a `DONATION` above 0 while `tor_socks5` is set, because the donation pool
  would dial direct, and this applies to a saved value too: a 2.0.3 rig with `DONATION` above 0 stops
  mining after the update, because its miner setup fails on the next boot. Before updating such a rig,
  set `DONATION` to 0 in the dashboard's Workers view. A rig
  with `DONATION` 0 keeps mining on the prebuilt miner. `threads` is now honored and capped, so a rig
  that mined every core before this settles at the capped count after the next apply, with a lower
  hashrate (rigforge#588 and rigforge#632). A validated
  `xmrig` config overlay plus configurable RandomX modes give owners control over miner settings. The baked XMRig is unchanged
  (6.26.0, zero donation default and minimum), so the built-in miner and upgraded rigs keep mining
  without a rebuild. Updating a rig still needs the USB stick, and re-flashing a rig that runs from
  its stick wipes its setup and token, so it must be adopted again. Updating rigs from the Pithead
  dashboard is planned for 2.0.5 (#1837).

### Known issues in 2.0.4

The [known issues listed for 2.0.3](https://github.com/p2pool-starter-stack/pithead/blob/main/CHANGELOG.md#known-issues-in-203),
including those it carries over from 2.0.2, 2.0.1 and 2.0.0, still apply, except #3960, #3987
and #3998, which are fixed above, and the RigForge `threads` issue (rigforge#588), which RigForge
1.19.0 fixes (see the RigForge-only note above). #3375 is closed: the restarts above mitigate it,
but its cause is not established, so the stall can recur. These five are new, and each is planned
for 2.0.5:

- After a stack recreate (an apply, an update, a reboot or Restart all), the dashboard can stop
  `xmrig-proxy` and leave it stopped for minutes after every service is healthy, so rigs mine on
  their backup pool or not at all. A test saw it stay stopped for at least 4.6 minutes. The cause is
  not found. The dashboard log names the reason it stopped the proxy and the time it was readmitted,
  and the support bundle carries that log. No workaround has been established (#4138, #4160).
- After a Tor restart, Tor can sit at "Bootstrapped 95%" for about an hour. Monerod, Tari and P2Pool
  have no Tor until it ends, and a second restart does not help because it keeps the same guards.
  The healer, an update or a reboot can trigger it. Alerts travel over Tor, so the outage can be
  silent. The cause is inferred, not confirmed (#4121).
- Tor's cached directory can go stale on an appliance that has run for days. After a restart Tor can
  stay at "Requesting descriptors" for many minutes, or clearnet probes can pass while onion peers
  fail and leave Tari or monerod without peers, and Tor auto-heal sees nothing wrong or its last
  step does not cure it. Appliance owners have no shell for the manual cure (#4261).
- A monerod that keeps live outgoing peers but stores no new block is not restarted on its own. Use
  Service diagnostics' **Restart** button for monerod (#4192).
- The support-bundle download is proven on appliance hardware for a baseline stack and with Tor
  wedged, but not yet with monerod stopped. The bundle is meant to record the monerod snapshot as
  unavailable and still complete, and that is untested on the appliance (#4131).

## [2.0.3] - 2026-11-10

Pithead 2.0.3 is a patch release after 2.0.2. It bakes RigForge 1.18.1 into the appliance image,
keeps the appliance's built-in miner running (it restarts one that has lost its connection to the
proxy for five minutes, and starts it again after a command-line restore and `up`), keeps an
appliance update from stamping the configuration of a slot that rolls back, keeps payout history
separate for each payout wallet, hardens the setup wizard, stops setup and apply from printing the
stratum password, makes support bundles owner-only, and clears the image-scan findings in apt,
zlib, musl, golang.org/x/net and go-jose raised since 2.0.2. The miner restart is a mitigation:
its root cause is not established (#3375 stays open).

It adds, removes and renames no Pithead configuration keys and changes no default of one. It
changes component versions only in the appliance image, which bakes RigForge 1.18.1 and reseeds
its prebuilt XMRig on first boot, and in the dashboard, whose grpcio moves to 1.85.1. Monero,
P2Pool, Tari, Tor and xmrig-proxy are unchanged. On first start the dashboard migrates its
database to keep payout history per wallet: receipts saved without a wallet identity stay under
`unknown` and are not counted, the first scan of the configured wallet starts again from block
zero, and confirmation alerts can repeat (#3901). No action is needed, except that an appliance
`pithead-token.txt` pre-seed now needs at least 16 characters after an optional `pit-` (#3898).
Entries below apply to both channels unless they say otherwise; the built-in miner, the RigForge
bake and the config stamp deferral are appliance only.

### Security

- The images and the appliance rootfs pull the distro's security builds of apt (CVE-2026-109518)
  and zlib (CVE-2026-76844, CVE-2026-85091) past their digest-pinned bases (#3923).
- The Tor image pulls the patched musl and musl-utils past its digest-pinned base
  (CVE-2026-107891, #3929).
- The appliance rootfs raises golang.org/x/net to 0.62.0 in the Cosign and Docker Compose it
  builds, clearing CVE-2026-78661 in both binaries (#3931).
- The appliance rootfs raises go-jose to 4.1.6 in the Cosign it builds, clearing CVE-2026-116587
  (HIGH). The 2.0.2 appliance carried go-jose 4.1.4 (#3762, #3761).
- `pithead support-bundle` writes the archive owner-only from creation and moves it into place, so
  other local users can no longer read it while it is being written. A failed archive step now
  fails the command and leaves no partial file (#3841, #3757).
- On the appliance, the setup wizard shows stored setup and installer error details only to the
  current wizard session. Unauthenticated status requests get generic text, and every status
  response is sent no-store (#3907).
- Setup announcements, `pithead status`, secret-rotation warnings and change descriptions no
  longer print the stratum password, so the appliance journal does not retain it. They report
  that authentication is on and point to the dashboard's Connect a miner panel (#3906).

### Changed

- The appliance image bakes RigForge 1.18.1. Its prebuilt XMRig carries RigForge's donation
  default and minimum of 0, a `pools` edit from Worker Inspect on an appliance rig is refused
  (set the pool in Pithead configuration), and an appliance upgraded from 2.0.2
  reseeds the prebuilt XMRig on first boot instead of keeping the one 2.0.2 shipped (#3817).
- Base images and dependencies refreshed: the Ubuntu base digest of the Monero, P2Pool and
  xmrig-proxy images (#3962), the appliance rootfs's pinned Go builder image (golang
  1.26.10-trixie) and Debian trixie-slim base digests (#3917), and grpcio 1.85.1 in the dashboard
  (#3918).
- On the appliance, a `pithead-token.txt` pre-seed must hold at least 16 letters, digits or
  dashes after an optional `pit-` prefix (it was 4). A shorter token is ignored without a message
  and the setup page uses a new token shown only on the console, so a headless install needs a
  longer pre-seeded token (#3898).

### Fixed

- On the appliance, a built-in miner that stays at 0 H/s is restarted automatically. A check every
  30 seconds restarts XMRig when the xmrig-proxy worker list has shown no connection for the
  built-in miner for five minutes while it is enabled and running. Other connected rigs do not
  hide a disconnected built-in miner. Unreadable readings, a stopped miner, the rig role or a
  busy stack operation reset that window, a disabled miner is not started, and the check holds
  the stack lock only briefly and never while it reads the proxy, so `pithead tor-recover` is
  not refused because of it. This restarts the miner but does not remove the cause of the stall
  (#3386, #3375).
- On the appliance, `pithead up` starts the enabled built-in miner after the stack starts, so after
  `config-reset`, a restore and `pithead up` the saved workers reconnect. Boot leaves miner setup
  until the new slot commits, and setup run by the boot defers to it; interactive setup starts the
  miner once, after its stack-start prompt (#3624, #3623).
- On the appliance, `pithead up` re-renders the built-in miner's configuration from the current
  stratum port and password whenever the miner is enabled, so after a command-line `restore` the
  miner no longer starts with credentials that differ from the restored `.env` and has its shares
  rejected by the proxy (#3863, #3862).
- DIY: a checkout made under a restrictive umask such as `umask 077` now builds images whose
  runtime scripts and templates their non-root service users can read, so Tor no longer fails
  before setup completes (#3552, #3431).
- On the appliance, a rolled-back OS update no longer leaves `config.json` stamped by the newer
  version, which blocked saving in the older one. The stamp now waits until the new slot commits.
  A machine that already rolled back from 2.0.2 keeps its newer stamp and needs a later update or a
  one-time re-stamp (#3914, #3910).
- On the appliance, the dashboard no longer asks for a second reboot while an installed update is
  still being verified. After the reboot, the new copy of the system moves the stored update
  status to verifying before its health checks finish, the header shows the verification window,
  and a reboot asked for in that window is refused with the reason shown on the dashboard and the
  rejection recorded in the control log. A reboot then would have returned the machine to the
  previous version before the update was ever decided. An update interrupted before its
  verification reached a verdict is now reported as interrupted, not as failed health checks
  (#3909).
- On the appliance, an OS update that carries a chain data migration records its protection before
  the new system is activated. The candidate holds chain services until its slot commits. A
  failed or superseded install restores the previous data floor only after the running slot is
  confirmed committed and the spare slot is durably disabled, and a fallback boot keeps the
  candidate protected until its own slot commits (#3894).
- On the appliance, a set-up-again boot keeps the setup URL and one-time token on the serial and
  VGA consoles when the login prompt starts. The announcement is also published as a root-only
  login-prompt issue fragment, removed when the wizard exits (#3805, #3803).
- On the appliance, wrong setup-token attempts are counted per client. The fifth failure from one
  client starts a 60-second cooldown (HTTP 429 with Retry-After) for that client only, instead of
  stopping the wizard and discarding every operator's session, and the token no longer changes
  after failures (#3898).
- On the appliance, data recovery stops when it cannot allocate its read-only probe directory,
  instead of treating the failure as an unmountable data partition and going on to repair or
  reformat it without ever probing it. A requested factory reset still wipes the data partition,
  but now refuses, fails the unit and keeps the reset request when a mount directory cannot be
  allocated (#3896, #3885).
- A restore over an existing install removes the destination dashboard database's leftover WAL,
  SHM and journal files before copying the archived database, so a crashed writer's log can no
  longer replay old rows over the restored data (#3897).
- `pithead backup` refuses when the five data directories in the configuration differ from the
  applied `.env` (after an unapplied data-path edit), instead of succeeding with the dashboard
  database missing from the archive. The check runs before the prompts and again under the
  mutation lock (#3904, #3877).
- `pithead apply` records a retry marker before it publishes changed configuration. If service
  configuration or container recreation then fails, fixing the reported error and re-running
  `./pithead apply` regenerates the service configuration and retries container recreation even
  when the environment already matches. The marker and any pending sync-gate reset scope stay
  until apply succeeds, and the dashboard commit and the CLI use the same recovery (#3899, #3883).
- A dashboard configuration commit holds the mutation lock from preview validation through apply,
  so a concurrent command-line apply waits for it instead of interleaving with the copy of the
  staged configuration and the apply. A lock timeout rejects the commit and is audited
  (#3892, #3884).
- `pithead apply` no longer replaces the live Tari wallet secret before you confirm. The new
  secret is staged and published only after you confirm, so declining the wallet prompt cannot
  leave the old environment paired with new secret material (#3893, #3875).
- Payout history and scan cursors are kept per payout wallet. Switching the payout address no
  longer credits earlier receipts to the new wallet or skips its receipts below the previous
  wallet's highest block, and each wallet's history survives switches and restarts. On upgrade,
  receipts saved without a wallet identity move to an `unknown` identity and leave current totals,
  and the first scan of each wallet can send confirmation alerts again (#3901, #3874).
- The dashboard no longer records a false `rig-drift` audit entry and Inspect drift line for each
  rig after a RigForge upgrade changes how its configuration revision is derived. A revision
  move across a RigForge version change is treated as a re-base (#3925, #3915).
- Worker Inspect keeps the upgrade result line and unsaved edits after a one-click RigForge
  upgrade, and re-reads the rig every 3 seconds for up to 90 seconds until it reports the new
  version instead of showing the pre-upgrade state (#3947).
- The coordinator no longer offers **Upgrade rig…** for a rig whose RigForge reports being an
  appliance, and a worker upgrade request for one is refused before any lookup or connection. An
  appliance rig updates with its own signed OS image. The report needs a RigForge newer than the
  1.18.1 baked into this release, so until a rig runs one, the offer still appears for it
  (#3968, #3961).
- With the Tor egress firewall on, a remote Monero or Tari node entered by a dual-stack LAN name is
  now accepted on its private IPv4 answer, in the first-boot wizard and in a day-two configuration
  commit, instead of being refused with the egress-firewall message (#2351, #2419).

### Known issues in 2.0.3

The [known issues listed for 2.0.2](https://github.com/p2pool-starter-stack/pithead/blob/main/CHANGELOG.md#known-issues-in-202),
including those it carries over from 2.0.1 and 2.0.0, still apply, except #3623, #3431, #2351
and #3761, which are fixed above, and #3375, which is mitigated above. The RigForge pool-edit issue
from 2.0.0 (rigforge#583) is fixed on the appliance by the RigForge 1.18.1 entry above. The
`threads` issue (rigforge#588) is not: 2.0.3 still runs a RigForge that ignores `threads`. These
four remain open and are planned for 2.0.4:

- On the appliance, a built-in miner that stalls after a dashboard backup or a recovery boot is
  now restarted automatically once the proxy has seen no connection from it for five minutes.
  Until then the dashboard shows 0 H/s for it. The cause of the stall is not established, so it
  can recur; `sudo systemctl restart xmrig` recovers it at once (#3375).
- On the appliance, if you open "Set up again" in the boot menu and then reboot or power off
  without choosing Keep it or accepting the form, the next boot can run the previous release
  instead of the current one, and it can keep doing so on later boots until the next update
  installs. Settings and data are not changed. Always finish the page with Keep it before
  restarting. This applies only to a machine that has already taken an update (#3960).
- On the appliance, saving a setting that changes the dashboard certificate or the Caddyfile (for
  example the dashboard password, the secure toggle, port or hostname) can restart the dashboard's
  web server a second time up to five minutes later, and the log (`journalctl -u
  pithead-address-watch`) blames a change of the machine's addresses even if none changed. The
  dashboard is briefly unavailable each time; reload it. Mining is not affected (#3987).
- On the appliance, if an update to 2.0.3 fails its health checks and falls back to 2.0.2, the
  2.0.2 dashboard runs on the database 2.0.3 has already migrated. It does not record or alert
  payouts confirmed while it runs, and its payout totals can read higher than they are.
  Installing 2.0.3 again rescans and corrects both, and no receipts are lost (#3998).

The 2.0.0 note on reopening System update after an update (#3430) still applies: reload the page
before using System update again.

## [2.0.2] - 2026-10-31

Pithead 2.0.2 is a patch release after 2.0.1. It makes a command-line restore refresh the
dashboard configuration, catches an occupied stratum port before Configuration applies it, and
makes the commands that act on data directories refuse a path with a line break in it. It changes
no configuration keys and no component version, and runs no data migration. Entries below apply
to both channels unless they say otherwise.

### Fixed

- A command-line restore over an existing install refreshes the dashboard configuration before
  startup, so Configuration and the earnings calculator use the restored values (#3432).
- Configuration preview and apply refuse an occupied stratum port before committing the change,
  keeping the running proxy and mining intact. The check runs only when the port changes and does
  not reserve the port (#3417).
- `reset-dashboard` refuses a data directory whose path in `.env` contains a carriage return or
  line feed, so it never deletes a truncated path. The other data-directory checks refuse such a
  path too (#3502).
- First-start guidance names the chains your setup actually has to sync before mining starts
  (#3598).
- DIY: building the Monero, P2Pool and xmrig-proxy images from a source checkout tries
  `apt-get update` up to three times, pausing 5 and then 10 seconds, so a mirror that is briefly
  mid-sync no longer fails those builds at the index update. The package install is not retried
  (#1802).
- The appliance release gate accepts a measured Secure Boot non-boot for every version as
  unsupported by design. An unmeasured guest still fails; Secure Boot must remain off (#3678).

### Security

- The dashboard development lock raises filelock to 4.2.4 and virtualenv to 21.14.13 to clear their
  dependency advisories. Both are development tooling only and are absent from the dashboard image
  (#3662, #3014).

### Known issues in 2.0.2

The [known issues listed for 2.0.1](https://github.com/p2pool-starter-stack/pithead/blob/main/CHANGELOG.md#known-issues-in-201),
including those it carries over from 2.0.0, still apply, except #3432 and #3417, which are fixed
above. Four issues are planned for 2.0.3, including #3375 from the 2.0.1 list:

- On the appliance, the built-in miner can stay at 0 H/s after a dashboard backup or a recovery
  boot. The dashboard shows 0 H/s for it. Run `sudo systemctl restart xmrig` or reboot (#3375).
- On the appliance, after `config-reset`, a restore and `pithead up`, the stack starts but the
  enabled built-in miner may not start, so its saved workers do not reconnect. No workaround has
  been established (#3623).
- DIY: a checkout made under a restrictive umask such as `umask 077` builds images whose files
  their non-root service users cannot read, and Tor then fails before setup completes. Make the
  checkout under the usual `umask 022` (#3431).
- With the default Tor egress firewall, the setup wizard and Configuration refuse a remote node
  hostname whose DNS answer includes an IPv6 address, as on a dual-stack LAN, even when it also
  resolves to a private IPv4 address. Enter the node's private IPv4 address instead (#2351).

One more is open. The appliance's cosign binary is the same build as in 2.0.1. It carries go-jose
4.1.4, which scanners report as CVE-2026-116587 (HIGH, fixed in go-jose 4.1.6). Whether Pithead's
use of cosign is exposed has not been established (#3761).

## [2.0.1] - 2026-10-25

Pithead 2.0.1 is the first patch release after 2.0.0. It keeps the dashboard certificate you already
trust across an appliance update, makes `pithead status` and `pithead doctor` report a container
that keeps restarting, makes an updated appliance run the images of its new version, fixes
appliance setup, restore and Set up again paths that could leave the setup page up, skip a rig's
settings or keep a coordinator from returning to service, and clears the image-scan findings raised
since 2.0.0. It changes no configuration keys and no component version, and runs no data migration.
Entries below apply to both channels unless they say otherwise.

### Changed

- The egress panel and the network topology list the dashboard's Tari explorer fetch. It shows as a
  Tor route when the explorer URL is set and Tari is not off, and as inactive otherwise (#2606).
- Building the Monero image bounds each download of the Monero archive at 300 seconds and, if the
  first source fails to transfer, tries a second official source. The pinned SHA-256 is still
  checked before the archive is accepted (#3477).
- Base images and dependencies refreshed: the Ubuntu base digest of the Monero, P2Pool and
  xmrig-proxy images (#3313), and aiohttp 3.14.5 with yarl 1.25.1 in the dashboard (#3470). Caddy
  2.11.7 is pinned to the rebuild upstream published on 2026-10-21: the same Caddy release on a
  newer Alpine 3.23 base.

### Fixed

- **An appliance update keeps the dashboard certificate you already trust (#3414).** An address
  that was briefly missing at boot could make the appliance replace its self-signed certificate
  with a new one for the same addresses, so the browser asked for trust again and the open tab
  could not reconnect. The appliance now keeps the existing certificate and key while they cover
  every current name. A new address or hostname that the certificate does not cover, or a damaged
  or mismatched pair, still gets a new certificate.
- **An appliance update runs the containers on the images of its new version (#3593).** After an
  update, the dashboard container could keep running an image other than the one the new version
  ships, so the update committed and answered healthy while the dashboard's fixes were not applied.
  Starting the stack on the appliance now compares every container's image with the one its Compose
  file declares and recreates a container that differs. If the comparison or the recreation fails,
  the start fails. DIY installs are unchanged.
- **`pithead status` and `pithead doctor` report a container that keeps restarting as unhealthy
  (#3391).** Podman, which the appliance uses, has no `restarting` state, so a crash-looping
  service could read as running between exits. Both commands now compare two reads taken three
  seconds apart and fail on a restarting state, a rising restart count or a changed start time, on
  Docker and on Podman. Intentional sync and migration holds are not flagged. The appliance's boot
  health gate does not run this check and keeps its 2.0.0 behavior (#3622).
- A Configuration change rejected before anything was written (a stale preview, a missing confirmation) is now reported as not applied or saved, not as "saved but is not running" (#3376).
- The dashboard's Connect a miner card and the Workers Alive hint follow the stratum bind: a
  loopback-only listener is shown as local connections only, and a specific bind address is shown
  instead of the LAN address (#3384).
- DIY: the guides explain how to verify and trust Caddy's local root CA once, instead of accepting
  the dashboard certificate, whose warning returns after each renewal of Caddy's 12-hour
  certificates (#3435).
- **A command-line restore that lands while the appliance setup page is starting now brings the
  dashboard back (#3390).** First boot could read the restored `config.json` as configuration it
  had kept, hold on to the setup page's web ports and stay on the setup page. The setup page now
  closes when a restore lands during startup.
- **Installing a RigForge rig to an internal disk from the installer applies the rig's settings
  (#3076).** With the default keep policy, the install could take the plain reinstall path and
  finish without applying the submitted rig settings or publishing the rig card the coordinator
  uses to add it.
- **Finishing "Set up again" on an appliance coordinator returns it to service (#3075).**
  Submitting the setup form after choosing Set up again in the boot menu ran the headless setup
  path, which refused the existing deployment, so the coordinator did not come back. Submitting
  the form now applies the answers and starts the stack again, keeping the chains, the onion
  address and the machine identity. Keep it still restores the machine unchanged.

### Security

- The dashboard image carries certifi 2026.10.19, which no longer bundles the emSign ECC Root CA -
  G3 root named in GHSA-6q48-6c7w-9gw2 (#3554).
- The appliance rootfs builds Cosign and Docker Compose with Go 1.26.10 and raises Cosign's
  klauspost/compress to 1.18.7. This clears CVE-2026-63209 in Cosign and CVE-2026-111943 in the Go
  standard library of both binaries (#3585).
- The dashboard's development lock raises virtualenv, which pre-commit pulls in, to 21.14.9 and
  clears its Dependabot alerts. virtualenv is development tooling only and is not in the dashboard
  image (#3014).
- The dashboard and CLI warning for a clearnet sync that has not yet moved back to Tor clears only
  when the transition marker is also a regular file owned by root with no group or other write
  permission. A process that could write to the dashboard's state could previously replay the
  host's marker text in place and clear the warning (#3440).

### Known issues in 2.0.1

These three ship in 2.0.1. #3375 is planned for 2.0.3; #3432 is fixed in 2.0.2. The known issues
listed for 2.0.0 still apply, except #3414, #3376, #3384, #3435 and #3390, which are fixed above.

- On the appliance, the built-in miner can stay at 0 H/s after a dashboard backup or a recovery
  boot. The dashboard shows 0 H/s for it. Run `sudo systemctl restart xmrig` or reboot (#3375).
- After a command-line restore over an existing install (`down`, `restore`, `up`), the dashboard
  keeps serving the pre-restore configuration, including in the earnings calculator. The first save
  from Configuration can then re-propose the old values and undo part of the restore. Run
  `./pithead apply` once, then `./pithead restart`. A restore from the setup wizard is not affected
  (#3432).
- The appliance does not boot with Secure Boot on: the firmware refuses its unsigned bootloader.
  Secure Boot is not supported and no signing work is planned. Turn Secure Boot off in the firmware
  before you boot the stick, as the install guide says. 2.0.0 has the same limitation (#2187).

## [2.0.0] - 2026-10-13

### Upgrading from 1.20.x

- Upgrading from 1.x.x is best-effort; a fresh setup may be required.

- Take `./pithead backup --with-chains` before upgrading.
- Leave free space for the Tari migration: both database copies occupy the data volume at its
  peak. The upgrade requires the current `data.mdb` size plus 5 GiB free.
- Tari reads "loading" for about 2.5 hours during its first-start migration. Do not stop, restart
  or `apply` the stack until the migration finishes.
- If `tari.mode` is `remote`, upgrade the serving node to v6.0.1-pre.0 before this stack.
- The node and wallet database migrations are one-way. There is no way back to 1.x Tari.

Pithead 2.0.0 is the first release of **Pithead OS**, the appliance: a bootable image that
installs itself on a machine you dedicate to it, is set up from a browser, and updates as one
signed image that goes back to the previous version on its own when an update does not boot.
The Docker-Compose install (the DIY path) ships in the same release, with the same stack, the
same dashboard and the same configuration. Entries below apply to both channels unless they say
otherwise. The appliance guide is [`docs/appliance.md`](docs/appliance.md).

### Tari / P2Pool

- Tari outage alerts now describe the required policy and actual worker rejection state.
  Optional Tari keeps mining Monero; recovery claims readmission only after workers were
  rejected and the proxy successfully restarted (#3119).

- **Tari v6.0.1-pre.0 and P2Pool 4.18.1, upgraded together
  ([#1129](https://github.com/p2pool-starter-stack/pithead/issues/1129)).** The Tari 6.0 hard
  fork activates at mainnet block **350,000**; a node on an older version forks off the
  network at that height. P2Pool 4.18.1 changes how it sends Tari merge-mined work and requires a
  Tari node on 6.0.0 or newer, so the two move as one pair. The node and console wallet images now
  come from `ghcr.io/tari-project`, pinned by digest to the `v6.0.1-pre.0-mainnet` indexes: a
  6.0.0 node on a database migrated from 5.3.1 rejects canonical block 350,008 as below target
  difficulty and stays on a dead fork, and 6.0.1-pre.0 carries the upstream fix
  ([#2604](https://github.com/p2pool-starter-stack/pithead/issues/2604),
  [tari#8046](https://github.com/tari-project/tari/pull/8046)). Pre-2.0.0 installs are off the
  canonical chain until they upgrade.
  - **The first start migrates the Tari database, and there is no way back.** The node runs a
    one-time migration in two phases: a JMT v1 → v2 rebuild
    (`[MIGRATIONS] Blockchain database is at v6`, then `v6: Starting JMT v1 → v2 rebuild`, ending at
    `JMT rebuild complete`), then a compaction that copies the live data into a new `data.mdb`
    (`Compacting LMDB env`, `[MIGRATIONS] Pre-compaction data.mdb size`). On a mainnet-sized
    database the rebuild took about one to one and a half hours and the compaction about 80
    minutes more, shrinking the database from 161 GB to about 55 GB. The node opens gRPC only after
    both phases, so the dashboard shows Tari as loading with no progress for the whole time; follow
    the phases with `docker logs tari`. The node config keeps 2 GiB of LMDB map headroom so that dropping the
    old tables at the end of the rebuild does not fail with `MDB_MAP_FULL`
    ([#2593](https://github.com/p2pool-starter-stack/pithead/issues/2593)). The compacted copy sits
    beside the old database, so both are on the data volume at once. Before it starts or
    recreates any container, `./pithead upgrade` requires free space there of the current
    `data.mdb`'s size plus 5 GiB, and otherwise refuses, naming the volume, the size needed and the
    size free ([#2636](https://github.com/p2pool-starter-stack/pithead/issues/2636)). On the
    appliance, `pithead os-update` and the dashboard's OS-update verify and install steps refuse a
    bundle that declares a data migration against the same bound, before anything is installed
    ([#2645](https://github.com/p2pool-starter-stack/pithead/issues/2645)). The bound is
    conservative: the copy is smaller than the original. Do not
    stop, restart or `apply` the stack until the node reports progress again: the container is
    killed one minute after a stop, and upstream says not to interrupt the migration. The payout
    wallet (`tari.view_key`) migrates its database on its first start too. Tari 5.3.1 cannot open
    either database afterwards, so returning to an older Pithead release does not return Tari to
    a working state. Take a backup first (`./pithead backup --with-chains`).
  - **A node that followed the dead 5.3.1 branch past 350,000 is rewound on its own
    ([#2618](https://github.com/p2pool-starter-stack/pithead/issues/2618)).** Such a node bans
    every canonical peer for `Invalid Proof of work` after the migration and never syncs. The Tari
    entrypoint waits while the node's gRPC is closed or answers `UNAVAILABLE` (it does for the
    whole database migration), then compares the node's block header at 350,000 with the canonical
    hash. On a mismatch it rewinds the chain to 349,900, deletes the peer database (the bans) and starts
    the node again. A node below 350,000 or on the canonical chain is left as it is. Each step is
    logged in `docker logs tari` with the prefix `[pithead fork-check]`.
  - **Remote Tari (`tari.mode: remote`): upgrade the serving node to 6.0.1-pre.0 first.** P2Pool
    4.18.1 cannot merge-mine against a node older than 6.0.0, and a 6.0.0 node stops at 350,008.
  - The payout-confirmation scan counts Tari 6.0.0's new `*_CONFIRMED_LOCKED` transaction statuses
    (a mined output that has not matured yet), so a payout is still recorded when it is mined.

### Beta in 2.0.0

Beta means the feature is optional and off unless you turn it on, and a defect seen only with it
enabled may ship as a known issue. These are beta in 2.0.0; the label lives in the docs, this
changelog and the wizard text only.

- **Tari merge-mining:** off by default in the setup wizards (beta); upgrades and configs that omit
  `tari.mode` keep the bundled node. A yes in a new-install wizard also writes
  `dashboard.tari_required: false`, and a reinstall that keeps its Tari chain keeps Enter on yes
  ([#3333](https://github.com/p2pool-starter-stack/pithead/issues/3333)).
- **XvB raffle:** off for new installs.
- **Payout confirmation:** the Monero and Tari view keys (`monero.view_key`, `tari.view_key`).
  With Tari payout confirmation on, someone who knows your Tari address can make the view-only
  wallet show a fake incoming amount. It cannot spend
  ([GHSA-g2r4-jvjg-h942](https://github.com/tari-project/tari/security/advisories/GHSA-g2r4-jvjg-h942)).
- **Remote rig control:** an appliance rig listens for control at every boot, pinned to the
  coordinator and gated by its token. Dashboard writes to a rig need adoption first.
  On rigs whose home directories are mode `0750` (the stock Ubuntu default), dashboard adoption
  and control do not work. Mining is unaffected
  ([rigforge#362](https://github.com/p2pool-starter-stack/rigforge/issues/362)).

### Known issues in 2.0.0

- On an appliance rig, a pool changed from Worker Inspect reverts at the next reboot: the rig's
  `rig.json` owns the pool. Change it in the rig's `rig.json` instead
  ([rigforge#583](https://github.com/p2pool-starter-stack/rigforge/issues/583)). The other
  Worker Inspect edits (`DONATION`, `autotune`, `watchdog`, `watchdog_interval_min`,
  `max_temp_c`) survive a reboot.
- On a no-login appliance, Tor auto-heal does nothing unless `dashboard.control.enabled` is set
  (#3166).
- On a DIY host whose GRUB configuration has malformed quoting, later `update-grub` runs can
  fail (#3305). Run setup with `--skip-optimize`, or remove
  `/etc/default/grub.d/zz-pithead-hugepages.cfg`.
- The order of the DIY firewall rules against Docker at reboot is untested (#2677).
- Automatic Tor recovery is a named soak risk: it restarts Tor on its own, and its long-run
  behaviour has had no soak time yet.

- On the appliance, the built-in miner can stay at 0 H/s after a dashboard backup or a recovery
  boot. The dashboard shows 0 H/s for it. Run `sudo systemctl restart xmrig` or reboot. Planned for
  2.0.3 ([#3375](https://github.com/p2pool-starter-stack/pithead/issues/3375)).
- After a dashboard update, the appliance can mint a new self-signed certificate for the same
  addresses, so the browser asks you to trust it again. Fixed in 2.0.1
  ([#3414](https://github.com/p2pool-starter-stack/pithead/issues/3414)).
- On the appliance, a restore started from the command line while the setup page is still
  starting can leave the setup page up instead of the dashboard. Mining is unaffected. Fixed in
  2.0.1 ([#3390](https://github.com/p2pool-starter-stack/pithead/issues/3390)).
- Setting the stratum port in Configuration to a port another service already uses is not caught
  by the preview. Apply then fails part-way with the proxy stopped; Configuration's recovery
  restores it. Fixed in 2.0.2
  ([#3417](https://github.com/p2pool-starter-stack/pithead/issues/3417)).
- After a rejected stale Configuration change, the message can say it was saved. Fixed in 2.0.1
  ([#3376](https://github.com/p2pool-starter-stack/pithead/issues/3376)).
- The Configuration preview can warn about a sidechain/PPLNS reset for a routing-only change
  ([#3382](https://github.com/p2pool-starter-stack/pithead/issues/3382), planned for 2.1.0), or about
  Tari sync settings that are off ([#3383](https://github.com/p2pool-starter-stack/pithead/issues/3383)).
- The dashboard can show a LAN stratum URL for a loopback-only listener. Fixed in 2.0.1
  ([#3384](https://github.com/p2pool-starter-stack/pithead/issues/3384)).
- An Advanced JSON edit that slips in a null webhook entry saves it without the preview listing
  it. Nothing is sent. Planned for 2.1.0
  ([#3388](https://github.com/p2pool-starter-stack/pithead/issues/3388)).
- A saved `workers.api_port: null` means the default port, 8080, but the preview shows it as
  "unset". It also stops the dashboard from attaching worker API read tokens for workers that use
  the fleet port, so their authenticated worker API reads fail. Omit `workers.api_port`, or set it
  to `8080`. Planned for 2.1.0
  ([#3377](https://github.com/p2pool-starter-stack/pithead/issues/3377)).
- Dark mode can make text in dialogs
  ([#3378](https://github.com/p2pool-starter-stack/pithead/issues/3378)), password placeholders
  ([#3379](https://github.com/p2pool-starter-stack/pithead/issues/3379)) and the empty Workers Alive
  card's guide link ([#3380](https://github.com/p2pool-starter-stack/pithead/issues/3380)) hard to
  read. The Advanced topology heading can be clipped
  ([#3381](https://github.com/p2pool-starter-stack/pithead/issues/3381)).
- DIY shows the appliance-only built-in-miner toggle
  ([#3357](https://github.com/p2pool-starter-stack/pithead/issues/3357)).
- Recovery after an interrupted image build during DIY source setup is undocumented
  ([#3348](https://github.com/p2pool-starter-stack/pithead/issues/3348)).
- After an update from System update, reopening System update in the same tab can still offer the
  version you just installed, with Download. Reload the page before using System update again.
  Planned for 2.1.0. During an update the page runs the code of the release you are updating from,
  so the fix applies to updates started from 2.1.0 onward: reload after an update from any earlier
  release too ([#3430](https://github.com/p2pool-starter-stack/pithead/issues/3430)).
- After a command-line restore over an existing install (`down`, `restore`, `up`), the dashboard
  keeps serving the pre-restore configuration, including in the earnings calculator. The first save
  from Configuration can then re-propose the old values and undo part of the restore. Run
  `./pithead apply` once, then `./pithead restart`. A restore from the setup wizard is not
  affected. Fixed in 2.0.2
  ([#3432](https://github.com/p2pool-starter-stack/pithead/issues/3432)).
- On DIY, the dashboard's HTTPS certificate comes from Caddy's internal CA, which issues 12-hour
  certificates and renews them before they expire. If you accepted the certificate itself in the
  browser, the warning comes back after each renewal. Trust Caddy's local root CA once instead:
  `docker cp caddy:/data/caddy/pki/authorities/local/root.crt caddy-local-root.crt` copies it out
  (use `sudo` if your user cannot run Docker); add it to your system or browser trust store. Fixed
  in 2.0.1 ([#3435](https://github.com/p2pool-starter-stack/pithead/issues/3435)).
- RigForge 1.18.0 does not apply the `threads` setting or its tuned thread count. XMRig 6.26.0
  ignores the value as RigForge writes it and runs its own automatic, cache-sized profile instead,
  which can use every core. A `threads` cap cannot keep cores free; leave `threads` empty. The
  appliance's built-in miner sets no cap and is unaffected. The fix is tracked in
  [rigforge#588](https://github.com/p2pool-starter-stack/rigforge/issues/588), which has no
  release yet; 2.0.1 still pins RigForge 1.18.0.

### Added

- Read-only `config_version` in `config.json`, hidden from Configuration. Only newer configs warn;
  restoring a backup from a newer release requires updating first ([#3109](https://github.com/p2pool-starter-stack/pithead/issues/3109)).

- **Stratum password is opt-in, and its connection details are shown wherever the pool URL is.**
  Both wizards ask `Enable stratum password?` and default to no. The setup hand-off card, the
  **Connect a miner** block (signed in, or on a dashboard with no login) and the CLI show the LAN
  pool URL and the password, or that none is set ([#3092](https://github.com/p2pool-starter-stack/pithead/issues/3092)).

- **The XMR Network card now says whether monerod is at the tip with peers.** It shows the outgoing and
  incoming peer counts and the age of the last height change, and goes red with the numbers after 10
  minutes with no outgoing peers or 30 minutes with no new height. `./pithead doctor` and `status`
  name the same condition, the monerod container reports `unhealthy` after 10 minutes with no outgoing
  peers, and each condition sends one alert through the `node_down` toggle. Nothing is restarted for
  you ([#2499](https://github.com/p2pool-starter-stack/pithead/issues/2499)).

- **A saturated Tor circuit history is reported, and `tor-recover` can reset it while Monero stays
  synchronized ([#3052](https://github.com/p2pool-starter-stack/pithead/issues/3052)).** Tor can
  finish bootstrapping with its circuit-build-time history full and still fail every clearnet
  request; a NEWNYM refresh does not clear it. With `tor.auto_heal` on, the dashboard reads Tor's
  circuit-history state on every heal round, logs a saturated history and sends one alert per
  outage naming `./pithead tor-recover`, retrying until a channel delivers it. `./pithead doctor`
  reports the same condition as a FAIL,
  which the Tor section of Service Diagnostics shows after a health check. `tor-recover check` and
  `apply` now also accept two failed heal rounds from the same outage at least 15 minutes apart,
  with both clearnet probes still failing through Tor, so a synchronized Monero node no longer
  blocks the reset. When the history stays saturated through the heal rounds, `tor.auto_heal` runs
  the same gated `tor-recover apply` itself ([#3118](https://github.com/p2pool-starter-stack/pithead/issues/3118)),
  keeping its cooldown, evidence and onion-identity checks. Its refreshes and recovery go through the
  host control runner, so the heal needs `dashboard.control.enabled`, which the appliance turns on
  only when a dashboard login is set. Without `tor.auto_heal` the reset stays an operator command.

- **The dashboard onion's client key without a shell.** With Tor client authorization on — the
  default, and mandatory whenever the config editor is on — a published `.onion` does not answer a
  browser that has no client key, and the key was printed by exactly one thing: `pithead
  onion-client-key`, on a host shell. An appliance has none, so turning the onion on there produced
  an address that was published, shown in the dashboard header, and impossible to open, under a
  note naming a command the reader could not run
  ([#1882](https://github.com/p2pool-starter-stack/pithead/issues/1882)). The header's
  client-authorization note now carries a **Show client key** button wherever the config editor is
  on. The host answers once — both Tor client forms — and wipes its own copy on the same timer the
  backup kit uses; every reveal is recorded in the config-change audit log. The key is still not in
  the dashboard container's environment
  ([#1880](https://github.com/p2pool-starter-stack/pithead/issues/1880) stands): the container
  asks, the host decides, and the answer crosses once through the read-only results spool.

- **Per-worker authentication reaches the dashboard's read probes**
  ([#2349](https://github.com/p2pool-starter-stack/pithead/issues/2349),
  [#1950](https://github.com/p2pool-starter-stack/pithead/issues/1950),
  [#2415](https://github.com/p2pool-starter-stack/pithead/pull/2415)). An explicit
  `workers.list[].api_token` supplies a read-only probe credential bound to that worker's host and
  API port. RigForge's write-capable `workers.list[].token` stays on the host; the dashboard receives
  only its separately derived read bearer. Missing or stale credentials fail closed, and the
  editor's config copy keeps both fields masked.

- **Pithead OS, the appliance.** Verify `pithead-os-v2.0.0.img.xz`, write its decompressed image
  to a USB stick, and boot the machine from it: it installs itself and serves a one-page setup
  wizard to your browser. The page asks
  what the machine is — a full coordinator, a coordinator that also mines with its own CPU, or a
  mining rig ([#797](https://github.com/p2pool-starter-stack/pithead/issues/797)) — which disk
  to use, and the same questions the DIY installer asks. A machine without a monitor can be set up
  from a file dropped on the stick ([#924](https://github.com/p2pool-starter-stack/pithead/issues/924)), and settings can be changed later the same way; a
  stick rewrite changes only the settings it names ([#910](https://github.com/p2pool-starter-stack/pithead/issues/910), [#965](https://github.com/p2pool-starter-stack/pithead/issues/965)).
- **Updates that fall back on their own.** The appliance keeps two copies of the system and writes
  an update to the idle one. It reboots into the new version, checks that the stack came up, and
  returns to the previous copy by itself when it did not. Updates are signed with a release key
  the machine verifies before installing; a release build refuses to run without an explicit key.
  An update is checked for, downloaded and installed from the dashboard's OS-update control
  ([#976](https://github.com/p2pool-starter-stack/pithead/issues/976)), or applied from a downloaded bundle with `pithead os-update`; the chain services start only
  after the new slot has committed, so a forward-only database migration never runs on a slot that
  might be rolled back.
- **Backups and restores.** `pithead backup` exports an encrypted archive ([#908](https://github.com/p2pool-starter-stack/pithead/issues/908)), and the setup
  wizard can restore one on a fresh machine ([#909](https://github.com/p2pool-starter-stack/pithead/issues/909)). A restored machine keeps its own identity:
  the machine-id and SSH host keys live on the data partition ([#894](https://github.com/p2pool-starter-stack/pithead/issues/894), [#895](https://github.com/p2pool-starter-stack/pithead/issues/895)), and the
  journal follows the machine rather than the boot ([#1659](https://github.com/p2pool-starter-stack/pithead/issues/1659)).
- **Two resets instead of an uninstall.** A config reset clears the settings and reopens the setup
  wizard, keeping the synced chain, the wallet and the Tor keys; a factory reset wipes the data
  partition. A data partition damaged by a power cut is repaired rather than erased ([#1062](https://github.com/p2pool-starter-stack/pithead/issues/1062)),
  and a container store left inconsistent by an interrupted write is rebuilt on the next boot
  ([#1029](https://github.com/p2pool-starter-stack/pithead/issues/1029)).
- **Host tuning baked into the image.** Hugepages are reserved at boot in proportion to the fitted
  RAM ([#977](https://github.com/p2pool-starter-stack/pithead/issues/977)) up to a declared ceiling that, on a single-socket machine, neither the host nor the miner unit
  can grow past ([#1103](https://github.com/p2pool-starter-stack/pithead/issues/1103), [#1724](https://github.com/p2pool-starter-stack/pithead/issues/1724)); the CPU governor is set to performance; a hardware watchdog resets a
  box whose kernel or init has hung, with nobody present. The Tor-only egress firewall is enforced under the
  appliance's own container engine, and IPv6 fails closed. The mining-rig role ships RigForge
  1.18.0 code at commit
  `b2d4c3d9ca1da74d0e6d5ccce772d401acc8be03`, before its release tag
  ([#1826](https://github.com/p2pool-starter-stack/pithead/issues/1826),
  [#3029](https://github.com/p2pool-starter-stack/pithead/issues/3029),
  [#3116](https://github.com/p2pool-starter-stack/pithead/issues/3116)).
- **Service Diagnostics in the dashboard ([#913](https://github.com/p2pool-starter-stack/pithead/issues/913), [#943](https://github.com/p2pool-starter-stack/pithead/issues/943)):** the host doctor's detail and a
  bounded, redacted tail of each service's log, without a shell.
- **The dashboard says where a rig's running configuration came from ([#1345](https://github.com/p2pool-starter-stack/pithead/issues/1345)),** persists the
  revision each rig serves ([#1551](https://github.com/p2pool-starter-stack/pithead/issues/1551)), detects a rig running something other than what was
  applied ([#1367](https://github.com/p2pool-starter-stack/pithead/issues/1367)), and records a rig configuration change nothing else had recorded
  ([#1558](https://github.com/p2pool-starter-stack/pithead/issues/1558)). Worker Inspect is prefilled from the rig's own configuration ([#1235](https://github.com/p2pool-starter-stack/pithead/issues/1235)), and each
  node card says whether that node runs locally or remotely ([#1040](https://github.com/p2pool-starter-stack/pithead/issues/1040)). The XvB decision table is
  rebuilt as per-tier blocks ([#1316](https://github.com/p2pool-starter-stack/pithead/issues/1316)).
- **The boot menu says what each entry boots, and offers "Set up again" ([#1318](https://github.com/p2pool-starter-stack/pithead/issues/1318), [#1838](https://github.com/p2pool-starter-stack/pithead/issues/1838)).**
  A set-up-again boot opens the setup page beside the saved role; the page opens by naming what the
  machine already is, with its rig data kept and offered back.
- **An appliance rig mints its own control token and shows it once ([#1836](https://github.com/p2pool-starter-stack/pithead/issues/1836)),** beside the
  address to adopt it at; it serves the sister feed and pins control to its coordinator.
- **`pithead doctor --json` and `pithead support-bundle`:** a machine-readable doctor report, and a
  redacted bundle for a support request that masks wallet and onion addresses as well as
  credentials ([#1585](https://github.com/p2pool-starter-stack/pithead/issues/1585)).

### Changed

- **Enabling or re-pointing Tari on a mining box keeps Monero mining while Tari syncs.** The
  preview row says so. The sync hold then applies to Monero only, so the miner and workers carry
  on; merge-mining starts when Tari has synced. The first-install hold on both chains is
  unchanged ([#3094](https://github.com/p2pool-starter-stack/pithead/issues/3094)).
- **New installs start from safer defaults in both wizards.** Tari is off unless you say yes (#3333),
  the XvB raffle is off and not asked about, a dashboard login is
  generated and shown once unless you choose no login, and the first sync runs over Tor. The faster sync is an opt-in that
  covers each chain run locally and warns that it exposes your IP. Upgrades keep their config
  ([#3099](https://github.com/p2pool-starter-stack/pithead/issues/3099)).
- **`setup`, `up` and `apply` always print the pool URL and the stratum password state.** The
  password reads `none set` when there is none. An `apply` that only toggles `local_miner`
  converges the local miner instead of reporting no changes ([#3090](https://github.com/p2pool-starter-stack/pithead/issues/3090)).
- **The command line confirms a payout address change by its last 8 characters**, as the
  dashboard already did; it used to ask for the first 8 ([#3097](https://github.com/p2pool-starter-stack/pithead/issues/3097)).
- **`apply` and the dashboard refuse a config with a duplicate JSON key or a `PASTE_` or `YOUR_`
  placeholder value.** The refusal names the key and never prints the value ([#3098](https://github.com/p2pool-starter-stack/pithead/issues/3098)).
- **Appliance documentation corrections** for identity and update recovery ([#3100](https://github.com/p2pool-starter-stack/pithead/issues/3100)).
- **Payout confirmation keeps one view-only wallet per payout address and view key.** Changing the
  address or key opens a separate wallet instead of reusing the old one, reverting reopens the
  earlier wallet, and an upgrade adopts the existing wallet without recreating it. A new automatic
  Monero wallet starts 100 blocks behind the local node's tip. `apply` refuses a view key that does
  not belong to the configured address, for Monero and Tari, so a key from the wrong wallet fails at
  once instead of scanning forever ([#3096](https://github.com/p2pool-starter-stack/pithead/issues/3096)).
- **Tari payout confirmation needs only the view key.** `apply` derives the public spend key from
  the dual-key `tari.wallet_address`; `tari.spend_public_key` is optional and, with `tari.view_key`
  set, must match the address. A single-key Tari address is refused while `tari.view_key` is set;
  mining to it still works ([#2732](https://github.com/p2pool-starter-stack/pithead/issues/2732)).
- **The docs show where each view key lives in the Monero GUI wallet and Tari Universe**, and
  `apply`'s view-key messages point there ([#3112](https://github.com/p2pool-starter-stack/pithead/issues/3112)).
- **The Configuration view works the same, minus the Telegram round-trip.** A disruptive change
  still asks you to type `APPLY`. A payout change also asks for the last characters of the new
  address, after the host validates its checksum and network. Future rewards go to the new
  address. The action button reads
  "Confirm & apply" in every case — there is no longer an "Approve & apply" variant. A sensitive
  commit no longer depends on Telegram being set up at all: on a stack that never configured the
  bot, these changes used to fail with an approval-unavailable error and now apply normally.
- **Sensitive commits audit without an approver.** `commit-approved` and the audit log's `approver`
  field had exactly one writer, the Telegram verifier, so sensitive commits now record as `commit`
  or `commit-confirmed` against the signed-in dashboard user. Existing log rows are unchanged.

- **Remote nodes on a dual-stack LAN must be entered by their private IPv4 address**
  ([#2351](https://github.com/p2pool-starter-stack/pithead/issues/2351)). With the default Tor
  egress firewall, the setup wizard refuses a dual-stack hostname and names the private-address
  remedy.

- **The worker list keeps RigForge status chips short**
  ([#3031](https://github.com/p2pool-starter-stack/pithead/issues/3031)). Power and temperature
  stay in the list alongside warnings; version, mainboard, HugePages, a healthy governor, tune
  target and autotune details move to Worker Inspect, which keeps every existing row.

- **Every mutating `pithead` verb runs behind one mutation lock ([#1342](https://github.com/p2pool-starter-stack/pithead/issues/1342), [#1482](https://github.com/p2pool-starter-stack/pithead/issues/1482)).** Setup,
  apply, upgrade, the resets, rotate-secrets and the OS-update verbs serialise; a second invocation
  that arrives while one holds the lock is refused and told why, instead of two writers racing on
  the same files.
- **The Tari disk budget is 200 GiB ([#1011](https://github.com/p2pool-starter-stack/pithead/issues/1011)),** which raises the free space setup and
  `doctor` ask for.
- **The appliance builds docker-compose and cosign from source in its rootfs** instead of
  downloading release binaries.
- **A failed setup keeps the machine's existing configuration ([#1059](https://github.com/p2pool-starter-stack/pithead/issues/1059))** rather than discarding
  it, and the CLI degrades instead of aborting when the optional dashboard auth key is absent
  ([#1246](https://github.com/p2pool-starter-stack/pithead/issues/1246)).
- **The setup wizard opens on Pithead + RigForge, and the miner select is the switch ([#1830](https://github.com/p2pool-starter-stack/pithead/issues/1830)).**
- **The dashboard's Configuration view never shows `ssh.*` and never changes it ([#1850](https://github.com/p2pool-starter-stack/pithead/issues/1850)),** and
  its Advanced pane says what it does with a key.

### Removed

- **Release images no longer accept the `ssh.*` configuration options.** SSH is now a debug-build
  property; a carried 1.x `ssh.enabled: true` setting is ignored and reported rather than blocking
  an update.

- **Telegram is a read-only notification channel.** The bot still answers `/status`, `/info`,
  `/hashrate`, `/workers`, `/sync`, `/system`, `/pool`, `/xvb`, `/earnings`, `/luck` and `/help`,
  and still sends every event alert and the daily summary. Its two write surfaces are gone
  ([#2076](https://github.com/p2pool-starter-stack/pithead/issues/2076)):
  - The `/restart` and `/apply` control commands ([#338](https://github.com/p2pool-starter-stack/pithead/issues/338)),
    with the `telegram.control` config block (`enabled`, `allowed_ids`, `confirm_timeout`).
  - The Telegram approval tap on a sensitive Configuration-view commit ([#911](https://github.com/p2pool-starter-stack/pithead/issues/911)).
    Changing a payout wallet, a node endpoint or any other sensitive setting no longer sends a
    prompt to Telegram and no longer waits for anyone to tap a button.

  `apply` drops `telegram.control` from an existing `config.json` on the next run, so no manual
  edit is needed. If you had the control commands enabled, it says so once as it removes the key.

- **The two 1.x configuration aliases ([#1832](https://github.com/p2pool-starter-stack/pithead/issues/1832)).** `dashboard.workers[]` is `workers.list[]`, and
  `xmrig_proxy.{enabled,url,donor_id}` is `xvb.*`. A 1.x configuration is migrated in place once, the
  first time 2.0.0 reads it; after that the old names are unknown to the product. A configuration that
  sets a non-default old value and its replacement to different values is refused.

### Fixed

- `pithead apply` now finishes a caddy restart that an earlier, interrupted apply never completed, so the dashboard login always matches the rendered config (#3332).
- `pithead restore` after `pithead config-reset` no longer refuses on the appliance with "could not verify that the stack is stopped": the configless running-container check lists container states once instead of asking Podman for the `restarting` state it does not have (#3346).
- A fleet `workers.api_port` outside 1-65535 (or not an integer) is now refused at dashboard preview and by `pithead apply`, instead of rendering an invalid `XMRIG_API_PORT` (#3358).
- A Configuration preview is now rejected at commit if the live config changed after it was made, so a stale preview from another tab can no longer silently overwrite a newer edit; preview again (#3352).
- A one-field save in the dashboard Configuration view no longer adds untouched default arrays (`workers.list`, `notifications.webhooks`) to a minimal `config.json` (#3355).
- **After a dashboard update, the original tab leaves "Rebooting" by itself** once the appliance
  reports the new version ([#3415](https://github.com/p2pool-starter-stack/pithead/issues/3415)).
- **An upgrade with a data migration commits unattended.** This holds even when a mining release
  was saved before the update ([#3267](https://github.com/p2pool-starter-stack/pithead/pull/3267)).
- **Boot health probes no longer count as failed logins**, so they do not raise failed-login
  warnings ([#3269](https://github.com/p2pool-starter-stack/pithead/pull/3269)).
- **Tor self-heal resets its outage clock when Tor is restarted outside the healer**
  ([#3302](https://github.com/p2pool-starter-stack/pithead/pull/3302)).
- **An apply that restarts the dashboard keeps it available** when the old container's stop times
  out ([#3307](https://github.com/p2pool-starter-stack/pithead/pull/3307)).
- **Discarding a rejected configuration preview clears its error.** The dashboard no longer shows
  the old preview error above the clean form after **Discard edits**, including after you move to
  another view and back ([#3354](https://github.com/p2pool-starter-stack/pithead/pull/3354)).
- **Configuration drafts survive a view change.** Edits in the configuration editor are kept when
  you move to another dashboard view and back, and after an apply that fails ([#3273](https://github.com/p2pool-starter-stack/pithead/pull/3273)).
- **The setup wizard's plain-HTTP port redirects to HTTPS.** A plain `http://` LAN URL is
  redirected to an HTTPS host address: the host you typed, or the first host address or
  `pithead.local`. Caddy keeps a recognised typed host after provisioning ([#3236](https://github.com/p2pool-starter-stack/pithead/pull/3236)).
- **The boot menu names the boot disk.** Each GRUB entry says whether it boots the USB stick or the
  internal disk, and a debug build's label appears only in the slot title ([#3230](https://github.com/p2pool-starter-stack/pithead/pull/3230),
  [#3238](https://github.com/p2pool-starter-stack/pithead/pull/3238)).
- **The boot health wait shows progress.** The appliance reports what it is waiting for on the
  console during the health gate ([#3203](https://github.com/p2pool-starter-stack/pithead/pull/3203)).
- **Failed-login counts survive Caddy log rotation.** The security view keeps its recent
  failed-login history when the access log rotates ([#3270](https://github.com/p2pool-starter-stack/pithead/pull/3270)).
- **`restore` works after `config-reset` on the Docker-Compose install** ([#3282](https://github.com/p2pool-starter-stack/pithead/pull/3282)).
- **`pithead doctor` shows no tip age for an unset Monero tip timestamp**, instead of an age
  measured from 1970 ([#3280](https://github.com/p2pool-starter-stack/pithead/pull/3280)).
- **Expected Tor recovery refusals are not reported as aborts.** A healthy Tor that refuses
  `tor-recover` no longer leaves abort diagnostics ([#3266](https://github.com/p2pool-starter-stack/pithead/pull/3266)).
- **The backup kit survives a failed archive download.** A download that fails (the Chrome case
  included) keeps the kit available for a retry; the backup guide has the clean-profile workaround
  ([#3272](https://github.com/p2pool-starter-stack/pithead/pull/3272)).
- **P2Pool pool statistics are hidden while the sidechain syncs**, instead of showing bootstrap
  values ([#3250](https://github.com/p2pool-starter-stack/pithead/pull/3250)).
- **Update errors can be dismissed, and the dashboard explains how to reconnect** after the
  certificate changes ([#3243](https://github.com/p2pool-starter-stack/pithead/pull/3243)).
- **The what-if calculator rejects a malformed hashrate** and parses grouped numbers ([#3268](https://github.com/p2pool-starter-stack/pithead/pull/3268)).
- **Worker Inspect edits survive an appliance rig's reboot.** The rig role's boot-time rebuild of
  RigForge's config no longer drops `DONATION`, `autotune`, `watchdog`, `watchdog_interval_min` and
  `max_temp_c`; a pool change still reverts (see Known issues)
  ([#3204](https://github.com/p2pool-starter-stack/pithead/issues/3204)).
- **Worker Inspect says a `DONATION` below the miner's built-in minimum has no effect**
  ([#3206](https://github.com/p2pool-starter-stack/pithead/issues/3206)).
- **XvB keeps its full P2Pool dwell when the raffle is disabled** ([#3226](https://github.com/p2pool-starter-stack/pithead/pull/3226)).
- **Workers and rigs are probed only while online**, or while their feed last answered
  ([#3211](https://github.com/p2pool-starter-stack/pithead/pull/3211)); workers are kept across a
  transient proxy fetch failure ([#3201](https://github.com/p2pool-starter-stack/pithead/pull/3201)).
- **The setup wizard rejects duplicate JSON keys and template placeholders** ([#3200](https://github.com/p2pool-starter-stack/pithead/pull/3200)).
- **`pithead doctor` accounts for stratum protection and Tor control** in its exposure checks
  ([#3202](https://github.com/p2pool-starter-stack/pithead/pull/3202)).
- **A legacy payout wallet is verified before it is adopted** ([#3177](https://github.com/p2pool-starter-stack/pithead/pull/3177)).
- **A crashed LAN-published node restarts** while the LAN-guard source rule is live ([#3295](https://github.com/p2pool-starter-stack/pithead/pull/3295)).
- **`cosign` and `docker-compose` are built on Go 1.26.9**, which clears two Go standard-library
  CVEs in the image scan ([#3294](https://github.com/p2pool-starter-stack/pithead/pull/3294)).
- **Persistent HugePages setup keeps cloud GRUB arguments.** Setup writes its own
  `/etc/default/grub.d/zz-pithead-hugepages.cfg`, keeps existing boot arguments including cloud
  console settings, verifies the generated kernel entries after `update-grub`, repairs earlier
  Pithead reservations on re-run, and asks for no second reboot when the running kernel already has
  the flags ([#3281](https://github.com/p2pool-starter-stack/pithead/pull/3281)).
- **A Tari outage no longer rejects workers at once.** With `tari_required`, workers are rejected
  only after a sustained Tari RPC outage; migrating, starting and syncing only alert. Once the
  Monero node has answered, an outage, local or remote, always rejects ([#3091](https://github.com/p2pool-starter-stack/pithead/issues/3091)).
- **Tor recovers from a saturated circuit-build history.** An early alert, and under
  `tor.auto_heal` a self-heal, reset Tor through the gated `./pithead tor-recover`; the doctor and
  the Monero card's advice name it ([#3118](https://github.com/p2pool-starter-stack/pithead/issues/3118)).
- **An IPv6 address that arrives after boot no longer leaves a permanent doctor FAIL (#2463).** A new
  timer checks the machine's addresses every five minutes and, when they changed since the last
  render, re-renders the dashboard certificate and Caddyfile and restarts Caddy if either changed.
  The certificate check also compared an IPv6 address's two spellings (openssl's expanded form and
  `hostname -I`'s compressed one) as different strings, so any IPv6 address was reported uncovered and
  re-minted the certificate on every render; both sides are now canonicalised.

- **Clearnet initial sync works behind the default egress firewall
  ([#2649](https://github.com/p2pool-starter-stack/pithead/issues/2649),
  [#2678](https://github.com/p2pool-starter-stack/pithead/issues/2678)).** An opted-in Monero or
  Tari node gets its own temporary direct-dial exception while other containers stay restricted.
  On sync, the host closes and verifies that exception before the node restarts on Tor; the
  dashboard keeps the transition warning until the host verifies the live Tor daemon and rules.
  A completed sync stays on Tor across apply and reboot.
- **monerod flushes every chain-database commit to disk
  ([#2471](https://github.com/p2pool-starter-stack/pithead/issues/2471)).** monerod's default
  database mode, `fast:async`, opens LMDB with `MDB_NOSYNC` while the node is syncing and only
  syncs its commits once it reaches the chain tip, so a power cut during the initial sync or a
  catch-up could lose commits the node had already made. The bundled node now runs with
  `db-sync-mode=safe`, which syncs every commit, so a power cut can no longer take the chain back
  below a height it had already committed. At the tip nothing changes. While syncing, each commit
  now waits for two disk flushes, and the bytes written are the same. Counted from the monerod
  0.18.5.1 source, a full pruned mainnet sync to height 3.77 million makes at most about 295,000
  commits when every download batch is full, and at most about 7.56 million if every batch holds
  one block. The added time is the number of flushes times the disk's flush time, which was not
  measured: for each millisecond a flush takes, about 10 minutes with full batches and at most
  4.2 hours.

- **Tari payout confirmation now finds payouts
  ([#2731](https://github.com/p2pool-starter-stack/pithead/issues/2731)).** The view-only wallet's
  `tari.payout_scan_birthday` counts days since 2022-01-01, Tari's unit (Tari Universe's
  `wallet_birthday` works as-is). `auto` was computed from 1970, a day in 2078, so the wallet started
  at the chain tip and missed every earlier payout; a birthday later than today is now refused. The
  wallet also scans through the local Tari node's wallet HTTP service on the internal network only;
  it had no working base-node setting and fell back to Tari's public node over clearnet. The wallet
  also never started. Its volume was mounted where the image's uid-1000 user could not write, so it
  crash-looped creating its config directory. It now uses a new volume, `tari_wallet_db`, on the
  image's own `/var/tari/wallet`, so every install creates the wallet fresh and scans from the
  birthday. The old `tari_wallet_data` volume never held a wallet; `uninstall` removes it.

- **A slow first Tor bootstrap no longer fails provisioning
  ([#2648](https://github.com/p2pool-starter-stack/pithead/issues/2648)).** monerod and tari wait
  for Tor's healthcheck, and the healthcheck marked Tor unhealthy about 3.5 minutes after it
  started. A cold bootstrap on a fresh Tor data directory has taken 5 minutes. When it ran that
  long, `docker compose up` stopped with `dependency tor failed to start` and never started the
  nodes. On the appliance, the setup wizard reopened with the configuration marked as failed. Tor
  now has 10 minutes to bootstrap before failed checks count against it. A Tor that bootstraps
  sooner is marked healthy at its next 30-second check, as before. A Tor that never bootstraps
  now fails `up` after about 12.5 minutes instead of 3.5.

- **Inbound peers reach the Monero onion, and the P2Pool onion on main and nano
  ([#2936](https://github.com/p2pool-starter-stack/pithead/issues/2936)).** The bundled monerod
  bound its anonymous P2P listener to its own container's loopback, which the Tor container cannot
  reach, so the Monero onion answered no peer. It now listens on the stack's container bridge at
  `:18084`; the port is still not published on the host. The P2Pool onion always forwarded to
  `37888`, the mini sidechain's port, so on main or nano it led nowhere. It now forwards the
  selected sidechain's P2P port: `37889` main, `37888` mini, `37890` nano. RPC access and remote
  nodes are unchanged.

- **The Tor self-heal no longer leaves Tor stopped after a restart
  ([#3032](https://github.com/p2pool-starter-stack/pithead/issues/3032)).** With `tor.auto_heal`
  on, the heal's stop request gave up after 60 seconds, just before a wedged Tor finished stopping.
  The start that followed was answered "already running" by the Tor that was still going
  down, so Tor stayed stopped and monerod sat with no outgoing peers until someone started it. The
  stop now waits up to two minutes, an unconfirmed stop gets up to 30 seconds to settle before the
  start, and an unconfirmed start is tried up to three times, five seconds apart.

- **`./pithead tor-recover check` accepts a peerless Monero node that still reads synchronized
  ([#3033](https://github.com/p2pool-starter-stack/pithead/issues/3033)).** The check, which
  `tor-recover apply` repeats before it resets a saturated Tor circuit history, looks for a local
  Monero node stalled with no peers. It required `synchronized: false`, but monerod keeps its last
  value after losing every peer, so a node held at one height with 0 outgoing peers for three
  minutes was refused. The check now takes 0 outgoing peers at an unchanged height as the stall,
  whatever `synchronized` says. Every other guard is unchanged.

- **The Monero payout wallet stays healthy while a restarted wallet catches up
  ([#2756](https://github.com/p2pool-starter-stack/pithead/issues/2756)).** The scan grace applied
  only to a newly created wallet. A reopened wallet that had to catch up, for example after the
  Monero node came back from remote mode, blocked its RPC for the whole catch-up and `pithead status`
  reported it unhealthy. The wallet now marks a scan on every start, bounded by the same 24-hour
  grace.
- **The Monero payout wallet's scan grace ends at monerod's tip, and a crash loop no longer renews
  it ([#2720](https://github.com/p2pool-starter-stack/pithead/issues/2720)).** The RPC answers
  between refresh passes, so the first answer no longer retires the grace mid-scan; the healthcheck
  clears it once the wallet height reaches monerod's block count. A restart keeps an existing
  marker's age, so a wallet that never catches up still turns unhealthy after 24 hours. Its ring
  database moved into the wallet volume, off the read-only root filesystem.
- **Worker Inspect can adopt a rig again
  ([#2641](https://github.com/p2pool-starter-stack/pithead/issues/2641)).** The former perimeter
  policy refused every change to `workers.list[]`, including the append the **Adopt this rig**
  form sends, so the form always failed at the preview. An appliance rig set up by the wizard had
  no way to be adopted short of a configuration stick. The host now lets an append through: every
  existing descriptor must come back unchanged, a new rig may not reuse an existing rig's name,
  its host must not resolve to loopback, link-local or the stack's own docker-bridge subnet, and
  the commit needs the typed `APPLY`. The preview names the rig and the
  address the dashboard will send its control token to, and the audit log records the commit as
  confirmed with `workers.list` as its key. Repointing or removing a rig the dashboard already
  controls is still refused.

- **An unreachable image registry is no longer reported as a bad signature
  ([#2735](https://github.com/p2pool-starter-stack/pithead/issues/2735)).** When cosign cannot
  reach the registry, for example `no route to host`, the start and upgrade paths still refuse to
  pull, and now say the image is unverified because of a network error. Before, they said the published image did not
  match the release key, which sent operators looking for a tampered image.

- **A restore at setup no longer carries the source machine's released miner onto new hardware
  ([#2626](https://github.com/p2pool-starter-stack/pithead/issues/2626)).** The backup's dashboard
  database records that the source machine's chains had synced and its miner was released. Restored
  onto a machine whose chains had not synced, the dashboard never held `p2pool`, which ran without
  its stratum port and stayed unhealthy, so the appliance boot never committed. The wizard and
  carried restore doors now leave a marker that makes the dashboard hold the miner until this
  machine's own chains are synced. `./pithead restore`, the same-box recovery command, is
  unaffected: its box's chains never desynced, so it keeps the backup's gate state as before.

- **A source checkout starts the whole stack after `uninstall` or on a new host
  ([#2654](https://github.com/p2pool-starter-stack/pithead/issues/2654)).** `setup`, `up`, `apply`
  and `upgrade` on a source checkout run Compose with `--pull never` so the local `:dev` images are
  built, not pulled. The digest-pinned Tari, Caddy and socket-proxy images have no build context, so
  once `uninstall` had removed them only `tor` started. `pithead` now pulls the missing images that
  have no build context before it starts the stack. An explicit `PITHEAD_PULL` still overrides this.

- **`pithead` no longer logs a false `pithead aborted unexpectedly (exit 2)`
  ([#3047](https://github.com/p2pool-starter-stack/pithead/issues/3047)).** Tidying the dashboard's
  control results printed that error whenever there was no backup archive to prune, for example at
  every appliance boot, while the command carried on and finished. What is pruned is unchanged.

- **A restore at setup that fails while writing its files no longer leaves the machine half
  restored ([#2689](https://github.com/p2pool-starter-stack/pithead/issues/2689)).** It used to
  replace `config.json` and `.env` first and could then fail on the Tor keys or the dashboard
  database, leaving the archive's configuration beside this machine's own keys. Every item is now
  staged beside its destination and swapped in only when all are ready; any failure puts back
  the previous configuration, Tor keys and database, and removes the chain files the restore
  added.

- **`pithead doctor` no longer reports HugePages OK for a pool too small to use
  ([#2610](https://github.com/p2pool-starter-stack/pithead/issues/2610)).** Any non-zero
  `HugePages_Total` read OK, so a box with 186 pages passed while P2Pool's RandomX dataset and caches
  need 1296. doctor now holds the pool to this machine's budget (3072 pages, or the appliance's
  reduced pool, never below 1296) and warns when it is short. The warning gives the shortfall and
  the memory P2Pool uses outside the pool instead. It stays a warning, never a failure, because the
  appliance's update commit gate takes doctor's exit code.

- **P2Pool no longer restart-loops with exit 137 when the HugePages reservation is short
  ([#2562](https://github.com/p2pool-starter-stack/pithead/issues/2562)).** Without enough free
  HugePages, P2Pool puts its 2592 MiB RandomX dataset and caches in ordinary memory. Its 1 GB
  container ceiling OOM-killed it while it filled the dataset, on every start. That happened on a
  host where `setup` skipped the persistent GRUB change and was then rebooted, and on a pool other
  processes had used up. The ceiling is now 4 GB, both in Compose and in the appliance's units.
  When the reservation holds the dataset, which is still the fast path, nothing changes.

- **Mining no longer starts on a Monero chain that has not synced
  ([#2472](https://github.com/p2pool-starter-stack/pithead/issues/2472)).** A local monerod that has
  just restarted and has no peers yet reports a target height of 0. The dashboard read that as
  "synced", released `p2pool` and `xmrig-proxy`, and saved the release, so every later dashboard
  restart kept the miner running. The sync gate now also waits for monerod's own `synchronized`
  flag, and it counts an empty or partial node reading as not synced.

- **An approved configuration apply is no longer failed by a container that is merely
  mid-restart ([#2218](https://github.com/p2pool-starter-stack/pithead/issues/2218)).** The
  dashboard stops and starts p2pool on its own for the sync gate and for node-down worker
  failover, so a `docker compose up` could reach that container between states. Compose aborts
  the whole `up` when one container is in an improper lifecycle state, which failed the apply
  outright — the configuration was written, the containers were not recreated, and the box was
  left needing a manual `pithead apply` nobody was there to run. Dashboard container start/stop
  requests now take the same advisory lock as CLI mutations, so either operation waits for the
  other to finish instead of sending overlapping lifecycle requests to the engine.

- **The setup wizard's restore accepts a genuine backup from a prior supported release.** A
  backup made by the v1.20.0 Compose bundle stores its files under whatever directory the
  operator ran it from, not this appliance's own working directory. The wizard's restore used to
  compare every archive member against its own directory only, so a real v1.20.0 archive was
  refused before it ever reached configuration validation
  ([#2181](https://github.com/p2pool-starter-stack/pithead/issues/2181)). It now finds the
  archive's own working directory from where `config.json` sits and accepts the same backup
  layout rooted there, still refusing anything that mixes roots or strays outside it.
- **The installer-carried restore lands on a `wipe=keep` target, and never forces a chain resync
  ([#2195](https://github.com/p2pool-starter-stack/pithead/issues/2195)).** A `wipe=keep`
  reinstall keeps the target's prior `config.json`, and firstboot used to skip the carried
  restore entirely whenever that file was already present — it now always attempts it, and a
  present `config.json` is simply what the restore replaces. Restoring `data/monero`,
  `data/tari` and `data/p2pool` also used to delete the target's own directory outright before
  writing the archive's; it now merges the archive's files in instead, so the target's already-
  synced chain data survives a restore that carries none of its own.

- **An editor-saved 1.x configuration upgrades without a false XvB conflict**
  ([#2690](https://github.com/p2pool-starter-stack/pithead/issues/2690),
  [#2699](https://github.com/p2pool-starter-stack/pithead/pull/2699)). Untouched `xmrig_proxy.*`
  reference defaults no longer conflict with customised `xvb.*` values in either CLI migration or
  wizard restore; `xvb.*` wins and the removed block is dropped. A non-default legacy value that
  differs from its replacement is still refused.

- **The boot health gate re-mints a TLS certificate that the machine's address outran
  ([#1265](https://github.com/p2pool-starter-stack/pithead/issues/1265)),** `apply` reaches that re-mint on an unchanged configuration, and a rollback names
  the check that held the gate instead of a generic message. A slot that fails its health gate
  reboots once instead of stalling ([#1065](https://github.com/p2pool-starter-stack/pithead/issues/1065)), and the post-commit release of the chain services
  retries a container caught mid-transition and alerts when it cannot start ([#1684](https://github.com/p2pool-starter-stack/pithead/issues/1684)).
- **A failed data-migration fallback restores the data-partition floor ([#1393](https://github.com/p2pool-starter-stack/pithead/issues/1393))** from the
  record the raise now leaves, instead of leaving it wrongly raised.
- **The setup wizard's plain-port redirect ([#1118](https://github.com/p2pool-starter-stack/pithead/issues/1118)) and a provisioned machine's port-80 redirect
  ([#1123](https://github.com/p2pool-starter-stack/pithead/issues/1123)) no longer trust the Host header;** the dashboard is kept off globally routable
  addresses ([#1021](https://github.com/p2pool-starter-stack/pithead/issues/1021)); boot asks for the dashboard's own site and tells it apart from the default
  virtual host ([#1140](https://github.com/p2pool-starter-stack/pithead/issues/1140)); a wizard retry keeps its TLS session ([#1063](https://github.com/p2pool-starter-stack/pithead/issues/1063)).
- **The installer's remote-node preflight tests for a live ZMQ publisher ([#1497](https://github.com/p2pool-starter-stack/pithead/issues/1497)),** not just an
  open port. A checksum-invalid Monero or Tari payout address is refused before anything launches.
- **Slow image loads on USB media are narrated ([#1028](https://github.com/p2pool-starter-stack/pithead/issues/1028))** with a rising elapsed count, so a
  working box no longer looks like a hung one, and setup states its stop reason on every console.
- **The xmrig-proxy healthcheck no longer raises a false alarm on an image that predates its
  healthcheck script ([#1098](https://github.com/p2pool-starter-stack/pithead/issues/1098)).**
- **doctor's remedial text names what the operator can actually reach on the surface they are on
  ([#1213](https://github.com/p2pool-starter-stack/pithead/issues/1213)),** and looks for the control units where `apply` writes them ([#1151](https://github.com/p2pool-starter-stack/pithead/issues/1151)). The
  stratum-exposure warning names the one remedy an appliance operator has and stops printing the
  host's public address ([#1772](https://github.com/p2pool-starter-stack/pithead/issues/1772)); the missing-data-dir warning is worded the same way
  ([#1776](https://github.com/p2pool-starter-stack/pithead/issues/1776)); and a failed configuration save in the dashboard labels the host's `apply` log as
  the machine's own log and names only the controls on that page ([#1769](https://github.com/p2pool-starter-stack/pithead/issues/1769)).
- **Dashboard:** the XvB Odds cell names what it is waiting for instead of showing a dash
  ([#1231](https://github.com/p2pool-starter-stack/pithead/issues/1231)); an audit row id no longer collides with another rig's ([#1566](https://github.com/p2pool-starter-stack/pithead/issues/1566)); a failing payout
  sync no longer skips the steps beneath it ([#1644](https://github.com/p2pool-starter-stack/pithead/issues/1644)); the poll counter advances through a
  failed poll ([#1637](https://github.com/p2pool-starter-stack/pithead/issues/1637)); Monero clients validate the shape of a response body ([#1592](https://github.com/p2pool-starter-stack/pithead/issues/1592)); a
  full history window no longer fails to settle who changed a configuration ([#1369](https://github.com/p2pool-starter-stack/pithead/issues/1369)), and a
  failed history read is no longer shown as another dashboard's change ([#1409](https://github.com/p2pool-starter-stack/pithead/issues/1409)).
- **A reinstall's pre-fill drops the login but keeps the switches that need it ([#1846](https://github.com/p2pool-starter-stack/pithead/issues/1846)),** and a
  rig running from the USB stick is no longer told the disk is being copied ([#1835](https://github.com/p2pool-starter-stack/pithead/issues/1835)).
- **The confirm countdown for settings applied from the stick stays bounded when a login prompt
  contends for the console ([#1823](https://github.com/p2pool-starter-stack/pithead/issues/1823));** the console read that could park forever now runs under a
  timeout, at the cost of a countdown up to twice its length on a contended console.
- **The persistent journal has one home ([#1791](https://github.com/p2pool-starter-stack/pithead/issues/1791)):** its bind onto `/var/log/journal` is ordered
  after the `/var` overlay, so `journalctl --list-boots` lists every boot instead of the ones that
  won a race. On a mining rig the bind stands down, and the rig's write-minimising reclaim no
  longer fails the boot when it meets a journal bind that is still mounted ([#1817](https://github.com/p2pool-starter-stack/pithead/issues/1817)).

### Security

- **The dashboard password hash no longer reaches the appliance journal** ([#3131](https://github.com/p2pool-starter-stack/pithead/issues/3131)).
- **The Tor-only egress firewall now survives a DIY host reboot.** A reboot emptied `DOCKER-USER`
  while the containers restarted on their own, so a DIY host mined without the fail-closed rules
  until someone ran `./pithead up`. `up`, `apply` and `upgrade` now install
  `pithead-egress.service`, ordered before `docker.service`, which restores the rules before any
  container starts; `doctor` warns when it is not enabled
  ([#2460](https://github.com/p2pool-starter-stack/pithead/issues/2460)).
- **The Tari node no longer runs its own Tor
  ([#2653](https://github.com/p2pool-starter-stack/pithead/issues/2653)).** The upstream
  `minotari_node` image is built with Tari's `libtor` feature, and `use_libtor` defaults to on.
  Under the `tor` transport the node therefore started an in-process Tor, gave it its control port
  and hidden service, and let it dial Tor relays straight from the tari container rather than
  through the stack's `tor` container. Tari's source shows the same default in the released 5.3.1
  pin. The egress firewall drops those dials. A tier-4 run found one still open after a fault test
  briefly removed and reinstalled the rules; the firewall's established-flow accept kept it
  ([#2672](https://github.com/p2pool-starter-stack/pithead/issues/2672)). With the firewall off,
  nothing stopped them. Tari now uses the `socks5` transport through the stack's Tor SOCKS port
  with `use_libtor = false`. Onion and `/ip4` peers are both dialled through Tor, and inbound peers
  reach the node through the stack Tor's Tari onion, which now has a listener behind it. A node
  upgraded from the `tor` transport keeps its old onion in `config/base_node_id.json` under the
  Tari data dir, next to the stack's one. Nothing serves the old onion any more. That is harmless:
  peers still reach the node through the stack's onion.

- **The LAN switches now enforce LAN sources**
  ([#2616](https://github.com/p2pool-starter-stack/pithead/issues/2616)).
  `monero.rpc_lan_access`, `monero.zmq_lan_access` and `tari.grpc_lan_access` accept connections
  only from loopback, private and CGNAT (`100.64.0.0/10`) addresses; before, their ports took any
  source that could route to the host. See
  [LAN-only sources](docs/configuration.md#lan-only-sources).

- **The LAN-only source rule now survives a DIY host reboot.** A reboot cleared the rule while
  Docker restarted the node containers still published on every interface, so `18081`, `18083`
  and `18142` took any source until `./pithead up`. `pithead-lan-guard.service`, ordered before
  `docker.service`, now restores the rule. The node containers that publish a LAN port run with
  restart policy `no`, and `pithead-lan-hold.service` starts them only after the guard succeeds, so
  a guard that fails at boot leaves them stopped instead of exposed. While the rule is missing, the
  nodes refuse to start with a LAN bind however they are started (`docker start`, a compose run
  outside pithead), and `./pithead restart` and the Tor auto-heal do not try. Docker no longer restarts a
  crashed `monerod` or `tari` on such a host; `./pithead doctor` and a `container_unhealthy` alert
  name the node and the reason, and `./pithead up` recovers. The first `up` after upgrading
  recreates those containers once. If either unit cannot be installed, the ports stay on `127.0.0.1`
  ([#2749](https://github.com/p2pool-starter-stack/pithead/issues/2749)).

- **The dashboard alerts when the Tor-only egress firewall is missing.** The dashboard took the
  firewall's state from `network.tor_egress_firewall`, so it reported "blocked by the egress
  firewall" over an open egress. `pithead-egress.timer` now runs `pithead egress-status` every two
  minutes and writes the host's live verdict for the dashboard. A missing firewall turns the egress
  badge and panel into a warning and sends one `clearnet_exposed` alert, with one more when the
  rules are back. A missing or stale verdict reads as unverified, not as green
  ([#2599](https://github.com/p2pool-starter-stack/pithead/issues/2599)).

- **Dashboard authentication is the configuration-editing perimeter**
  ([#1959](https://github.com/p2pool-starter-stack/pithead/issues/1959),
  [#2305](https://github.com/p2pool-starter-stack/pithead/pull/2305),
  [#2428](https://github.com/p2pool-starter-stack/pithead/pull/2428)). Low-risk operational
  settings commit directly; other reference settings use the typed confirmation. A signed-in
  operator can change payout addresses, view keys, node and stratum credentials, XvB destinations,
  notification credentials and URLs, onion exposure, LAN binds, the control-channel switch and the
  Tor egress firewall. The dashboard password and the wallet-change and clearnet-exposure alarm
  toggles also confirm behind typed `APPLY` and the confirmation envelope. The preview names the
  password's session-lockout cost (on the appliance it also changes the console `root` login),
  silenced alarms and changed exposure. `ssh.*` is absent from release images.
- **Confirmation prevents mistakes; it is not a second identity.** The Telegram tap is gone.
  A compromised dashboard process can supply its own actor, `APPLY`, confirmation envelope and
  payout suffix. The audit records the signed-in actor but cannot prove that actor approved a
  request created after compromise. Host-side schema and payout-address validation, authenticated
  node reachability checks, credential-to-destination binding and data-root confinement still
  apply. A payout change cannot share a commit with `dashboard.data_dir`, preserving the
  wallet-change alarm's baseline through the supported commit path. The dashboard's own database
  and notifiers are not independent protection against a full process compromise.
- **Existing rig descriptors remain host-only.** The dashboard may append a new rig behind typed
  `APPLY` and host-side target validation, but cannot edit, repoint, reorder or remove an adopted
  rig, including its credentials. Those changes use `./pithead apply` on a DIY host or a
  configuration stick on an appliance. Host-side bearer requests are pinned to the numeric address
  that passed validation. See [`SECURITY.md`](SECURITY.md).
- **Dashboard passwords stay out of process arguments**
  ([#2799](https://github.com/p2pool-starter-stack/pithead/issues/2799),
  [#2803](https://github.com/p2pool-starter-stack/pithead/pull/2803)). Setup, apply, dashboard
  password changes and restore feed the password to Caddy's hash command through Docker stdin,
  rather than `--plaintext` in a command line readable by another local user.

- **Secrets stay out of what the product prints.** A Monero address in log body text is redacted,
  not only on the launch line ([#1750](https://github.com/p2pool-starter-stack/pithead/issues/1750)); the p2pool entrypoint's audit line masks secret values
  and keeps flag names visible ([#1586](https://github.com/p2pool-starter-stack/pithead/issues/1586)); the pool credential is masked rather than stripped so
  a dashboard Apply cannot wipe it ([#1548](https://github.com/p2pool-starter-stack/pithead/issues/1548)); the pool password is no longer kept in the
  worker-change record ([#1543](https://github.com/p2pool-starter-stack/pithead/issues/1543)); an audit row's id is bounded and digested so an unauthenticated
  rig cannot grow it without limit ([#1561](https://github.com/p2pool-starter-stack/pithead/issues/1561)); adopting a rig from the dashboard passes a
  resolve-and-check gate against server-side request forgery.
- **A rig's own input cannot stop or grow the dashboard.** The out-of-band change audit's flood
  cap bounds how many device-chosen names hold a window at once, so a rig that varies its name
  cannot grow the dashboard's memory without limit ([#1695](https://github.com/p2pool-starter-stack/pithead/issues/1695)); during a flood a name with no live
  window is refused and one marker records the episode. A change id, reason or worker name that
  sqlite cannot encode is handled at the bind instead of ending the poll step ([#1696](https://github.com/p2pool-starter-stack/pithead/issues/1696)).
- **Shipped images carry current fixes.** openssl is patched past the digest-pinned base images
  (CVE-2026-14456, [#1438](https://github.com/p2pool-starter-stack/pithead/issues/1438)); x/crypto and grpc are raised so the appliance rootfs scan is clean
  ([#1649](https://github.com/p2pool-starter-stack/pithead/issues/1649)); a CVE in the appliance rootfs is fixed at its source ([#1153](https://github.com/p2pool-starter-stack/pithead/issues/1153)).

### Known issues

These ship in 2.0.0 and are fixed after it.

- **Tor auto-heal needs dashboard control.** Without `dashboard.control.enabled`, which includes every
  appliance set up with **No login**, `tor.auto_heal` only detects and logs Tor trouble and cannot
  refresh or recover Tor; `pithead doctor` says so. Turn dashboard control on, or restart Tor by hand with
  `./pithead restart tor` ([#3166](https://github.com/p2pool-starter-stack/pithead/issues/3166)).

Older releases (before 2.0.0) are archived in [docs/changelog-archive.md](docs/changelog-archive.md).
