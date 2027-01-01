# Security Policy

The security policy for Pithead: supported versions, how to report a vulnerability,
and the stack's default security posture.

Pithead runs a Monero full node, P2Pool, Tari merge-mining, and a dashboard on your
hardware, and it handles wallet payout addresses.

## Supported versions

Security fixes land in the latest release. There are no long-lived release branches.
Run `./pithead version` and report what it prints; upgrade before reporting, in case the issue is
already fixed — `./pithead upgrade` on a Compose install, `./pithead os-update` on the appliance.

| Version                              | Supported          |
|--------------------------------------|--------------------|
| latest release (`./pithead version`) | ✅                 |
| anything older                       | ❌ (please update) |

## Reporting a vulnerability

**Please do not open a public issue for security problems.**

Use GitHub's private vulnerability reporting instead: go to the **Security** tab and
click **Report a vulnerability**. This opens a private advisory visible only to the
maintainers, for triage and coordinated disclosure.

Include:

- A description of the issue and its impact.
- Steps to reproduce, and the affected component (node, P2Pool, proxy, dashboard, Tor,
  `pithead` script, etc.).
- Any relevant logs or configuration (redact wallet addresses and secrets).

## Security posture

The stack's defaults:

- Least-privilege containers: every daemon that touches the network or the chains — `monerod`,
  P2Pool, the Tari node, `xmrig-proxy`, the dashboard, Tor — runs as a non-root user. Caddy and the
  two Docker socket proxies run as uid 0 inside their containers, which is why they hold no chain
  data, drop every Linux capability, and sit on host-loopback-only ports. Leaf services run with
  `no-new-privileges` and drop all capabilities; internet-facing and Docker-socket-facing services
  also use a read-only root filesystem.
- SHA256-verified, version-pinned binaries.
- Digest-pinned **and signed** images
  ([#376](https://github.com/p2pool-starter-stack/pithead/issues/376)): the release bundle pins
  every first-party image to an immutable `@sha256` digest, so a tampered registry can't swap what
  gets pulled, and the bundle itself is fetched over TLS from GitHub Releases. `cosign.pub` is
  committed at the repo root and ships inside the bundle, so a release install has the verifier
  without a git checkout. `scripts/release/release.sh` signs each promoted digest and the install bundle
  whenever the signing key is present on the release box; it warns and ships unsigned if the key is
  missing, so check a release's signature rather than assuming it. Releases before v1.18.1 are
  unsigned. Limits: a compromise of the release box itself, which holds the signing key, is outside
  what a signature can prove. See
  [Releasing › Signed releases](docs/dev/releasing.md#signed-releases) for the verification mechanics.
- Localhost-only RPC.
- LAN-scoped (and narrowable) stratum port.
- Scoped Docker socket proxies.
- Tor for all node networking with the bundled nodes, enforced fail-closed by a host firewall
  (`network.tor_egress_firewall`, default on). Two opt-ins leave that path: the clearnet initial
  sync (`monero.clearnet_initial_sync` / `tari.clearnet_initial_sync`, default off), and remote-node
  mode (`monero.mode` / `tari.mode: remote`), where the node legs are direct connections to the
  machine you named. The firewall still confines those to private ranges. See
  [Privacy & Network Egress](docs/privacy.md).
- A one-way host-control boundary for dashboard config editing and upgrades (`dashboard.control`,
  default off): the dashboard container can only *ask* — it writes typed JSON intents into a spool
  directory whose other legs (staged configs, results, the audit log) are host-owned and mounted
  read-only. A root systemd unit re-validates every intent with pithead's own config validation
  and dispatches a fixed, small set of actions (`apply --dry-run` for a preview, `apply -y` for a
  config commit, a release upgrade, the appliance's staged OS-update steps, a backup, and the
  worker operations); no string from the container is ever executed. The upgrade intent carries only the
  version the operator confirmed: the runner re-derives the target itself from the GitHub release
  API (over the stack's Tor SOCKS), refuses any mismatch or non-release tag, and limits attempts
  to one per 10 minutes — the container cannot choose an image, tag, or registry. The appliance's
  OS-update verbs hold the same line, one step per intent (check, download, verify, install, and
  a separate reboot): the host re-derives the release target, downloads the signed OS bundle to
  `/data` itself, and judges the local file (RAUC signature against the baked keyring, machine
  `compatible`, the downgrade/`/data`-migration floor and a same-version reinstall — the
  dashboard door only ever moves forward — build-variant posture) before any slot is
  written — a refused bundle is deleted with no override, and every verb refuses outright on a
  non-appliance host. The reboot intent is refused unless an install completed within the last
  24 hours. That gate proves *an installed update is waiting*, not *the operator asked now*:
  inside the window, a compromised container that can write the spool can time the reboot
  itself — the TTL bounds that exposure rather than removing it. Enabling the
  channel without a dashboard password is a validation error, on a published onion it additionally
  requires Tor client authorization, and every mutation is audited host-side. Low-risk operational
  settings commit directly; every other reference setting commits behind a typed confirmation in
  the dashboard. Dashboard authentication is the access-control perimeter. The dashboard app on host
  loopback port 8000 answers only requests that Caddy forwards: Caddy adds a header carrying a
  generated secret to each one, and the app refuses (403) a request without it or with a `Host` other
  than its own loopback address. Only `/api/health` answers without the header. This keeps out a request
  that does not pass through Caddy, such as a web page or a process that only knows the port. It does not
  keep out a process on the host that reads the read-only Docker API on host loopback port 12375: that API
  answers container inspect without authentication, and the Caddy and dashboard container environments
  carry the secret, as they carry the other rendered secrets. Treat every local account on the host as
  trusted. Typed `APPLY` and payout suffixes protect against mistakes, not a compromised dashboard process, which can write both its
  request and its confirmation. A node-endpoint change carries a second, non-cosmetic gate: the host
  probes the staged endpoint and refuses one it cannot reach, so a dashboard cannot park a chain on
  a node that is not there. The node RPC username and password confirm the same way (#2367/#2368):
  before an endpoint or login change commits, the host authenticates to the staged endpoint with
  the staged login, and the preview never echoes the credential. A dashboard-confirmed
  data-directory move is further held to an
  **allowlist** (#728): the new location must sit under the
  stack's own data root (the install dir's `data/`) or a parent the stack already keeps data in;
  a move to any other absolute path is refused even with the typed confirmation and stays host-CLI
  only. The host CLI keeps its wider blocklist check — a shell operator already has filesystem-wide
  reach. An authenticated dashboard session can repoint payouts, credentials, onion exposure, the
  control channel, and the Tor egress firewall. The operator owns that exposure, including password
  strength and how the dashboard is exposed over Tor.
  **The per-rig worker descriptors** (`workers.list[]`, each rig's control host and API token) are
  editable behind typed `APPLY` (#2641, #912): the dashboard can add, repoint, edit, reorder and
  remove rigs. No name may be listed twice, and a new or repointed host must not resolve to
  loopback, link-local, this machine's own interface addresses, or any bridge subnet on it. A
  repointed rig must arrive with a token entered again, so the host never sends a stored token to
  an address the operator did not type. The audit log records the commit as confirmed and names
  `workers.list`. Every host-side control request to a rig is pinned to the
  numeric address that passed that check, so a later DNS answer cannot redirect it; the
  dashboard container's own read probes and adopt request are not host-pinned. The typed
  `APPLY` is friction, not a second identity: the dashboard container writes its own request, so a
  compromised dashboard can add or repoint a rig at a LAN address of its choosing and send that
  address a token it chose, or drop a rig from management. The preview refuses a repoint that keeps a
  masked stored token, so it cannot move a token it only holds masked; the host gate cannot tell a
  retyped token from the stored one, so this assumes the dashboard cannot read stored rig tokens.
  No reference field is refused from the dashboard (#2367); `ssh.*` is absent from release
  images. The dashboard password is changeable behind typed `APPLY` and the
  confirmation envelope, so a signed-in session can replace the login it arrived with (on the
  appliance also the console `root` login); the preview names the cost. The wallet-changed and
  clearnet-exposed tamper alarms are always on at every Telegram alert level and have no switch;
  clearing the bot token or chat id stops delivery and takes the same typed `APPLY` and envelope.
- Attack visibility (#349): Caddy writes a JSON access log for every dashboard vhost (LAN and
  onion), and the control channel's host-side audit log records who changed what (setting names
  only, never values). The dashboard surfaces both read-only — a burst of 401s is the
  rotate-the-password signal — and treats every logged field as hostile input: strings are
  whitelisted to a safe character set before display, because the access log echoes
  attacker-chosen bytes (request paths, attempted usernames) and rendering them raw would hand an
  anonymous prober stored XSS against the operator. Both logs are size-bounded (Caddy's native
  rolling; a trim-before-append cap in the audit writer). Neither ever records a secret: Caddy
  redacts credential headers by default, and the audit writer logs key names only.
- Out-of-band change detection (#530, #1551): the audit trail above only sees requests the
  dashboard itself handled. Its poll loop separately watches for a `config.json` change with no
  matching control-channel commit, a worker control-API report for a change the dashboard never
  sent, and a rig whose own config revision moved with no new change id beside it — the edit made
  underneath RigForge, which reports nothing to notice. All three — `host-edit` / `rig-edit` /
  `rig-drift` — append to the same trail, keys or worker names only. The persisted trail (mirrored
  `control.log` rows plus these three out-of-band kinds) lives in the dashboard's own database, not
  just the log tail, so the Security panel's range presets, date fields and search cover more than
  `control.log`'s own trimmed window. The `rig-edit` and `rig-drift` sources both read off the
  unauthenticated worker feed, so they SHARE one rate cap per worker (#724): a rig reporting
  distinct change_ids — or a fresh revision — on every poll can add at most a bounded number of
  rows per hour between them before the rest are dropped behind a single `rate-limited` marker that
  names which of the two tipped it. One budget rather than one each, because two would double what
  that device can make permanent. The cap is keyed on the worker name the device presents, which a
  device chooses freely, so a second bound sits beside it (#1695): only a fixed number of worker
  names may hold a live window at once, and a name that holds none yet is refused once that
  ceiling is reached, so a rotating device no longer draws a fresh budget per name. What a flood
  cannot do is displace a name that already holds a live window. It does NOT leave every
  established rig alone, and the difference is the residual: holding a window means having
  produced an out-of-band detection within the last hour, not being a device we know, so a rig
  whose changes all go through the dashboard holds none — and during a flood its FIRST detection
  is refused and dropped behind the episode marker. The best-behaved rig is the least protected.
  That is disclosed rather than fixed: this feed carries no authenticated identity to key
  admission on instead. The refusal is as visible as the per-worker cap: one `rate-limited` marker
  for the episode, naming no rotated name, because a marker per name would be the flood the
  ceiling exists to stop. And it bounds how many rows arrive, not how large each one is, so the
  row's own identifier is bounded separately (#1561): every audit row id
  is length-capped and whitelisted at the writer, the one field the trail's sanitizer used to skip,
  and `rig-drift`'s revision is validated to a short opaque token at the point it is read as well.
  A rig does still CHOOSE the contents of its own `rig-edit` row's identifier — that id is built
  from a `change_id` it picks freely — but it can no longer make one arbitrarily large or carry
  markup into it, which is what matters on a table that is never pruned. Nor can it steer that id
  onto a row that is not its own: each rig-chosen part is escaped before the parts are joined
  (#1566), so an id is a one-to-one function of the worker name and the change id it was built
  from. That is the property this table needs rather than a tidier one, because rows are written
  with `INSERT OR IGNORE`: two detections that minted the same id produced no error and no second
  row, and the later detection was DROPPED. The same escaping settles the `host-edit` and
  `control.log` identifiers by construction instead of by reading the call sites — those carry no
  `:` and every out-of-band id does, so a rig cannot mint one however it names itself.
  Nor can either source stop the poll step that detects them (#1696). Both read strings the device
  picks — its change id, the reason beside it, its own worker name — and a rig's JSON may legally
  carry a lone surrogate, which sqlite refuses to store. That refusal is a `ValueError` rather than
  a database error, so it used to travel through the store's fail-closed handlers and end the step:
  an unauthenticated device on the LAN could halt out-of-band detection with one character. Each
  rig-chosen string `worker_config_store` binds is now checked before it is bound, and each caller
  answers in its own direction. An unstorable change id reads as one this dashboard never sent, so
  the rig is flagged rather than excused — the opposite direction from a read error, and
  deliberately so, since treating it as already-known would have let a rig opt out of being audited.
  An unstorable reason is dropped while the outcome beside it is still recorded. One case is
  disclosed rather than fixed: a rig whose worker NAME is unstorable is not drift-checked at all for
  as long as it keeps that name, because a name the database cannot hold is one no later poll can
  compare against.
  The `host-edit` and mirrored `control.log` rows are not attacker-controllable and are not capped.

### Telegram is read-only (#2076)

The Telegram bot reports and never acts. It answers the status commands (`/status`, `/info`,
`/hashrate`, `/workers`, `/sync`, `/system`, `/pool`, `/xvb`, `/earnings`, `/luck`, `/help`) and
sends event notifications and the daily summary. It has **no** control verbs, no inline buttons, no
`callback_query` handling, and no path into the host-control spool, so a compromised chat — or a
stolen bot token — cannot restart the stack, re-apply the config, or approve a configuration
change. `getUpdates` requests `allowed_updates=["message"]`, and the single-chat access control
below still drops everything from any other chat.

This replaces two surfaces that shipped earlier and are now removed: the `/restart` and `/apply`
control commands (#338) and the Telegram approval tap on a sensitive dashboard config commit
(#911). Both required an allow-listed operator id and an in-chat confirmation; neither exists any
more, and `telegram.control` is no longer a config key — `apply` drops it from `config.json` on
upgrade.

**What this costs.** The Telegram tap was the only second identity on a sensitive config commit.
Issue #1959 deliberately does not replace it: dashboard authentication is the access-control perimeter,
and every reference value below the physical-presence boundary is reachable through the dashboard.
Typed `APPLY`, the approval envelope and payout-suffix checks are typo protection, not proof of who
asked; a compromised dashboard can write every one of them into its own request. The audit records
the signed-in actor but cannot prove that actor approved a request created after compromise.

The host still validates the staged configuration, address checksums, worker targets, data-root
destinations and node reachability. Payout changes also retain detection: switching the
wallet-change or clearnet-exposure event off from the dashboard needs typed `APPLY` and the
envelope and previews as its own DEST row, and a payout-address change cannot share a commit with
`dashboard.data_dir`, so a new database cannot silently seed a changed
wallet as its baseline through the supported commit path. This is not an
RCE-proof tripwire: a process that fully controls the dashboard can also rewrite its writable
database or suppress a notifier that runs in that process. The confirmed alarm toggles and
preserved baseline protect normal configuration commits; they do not create an independent monitor.

### Secret trust boundary for dashboard config editing

The dashboard container never mounts the raw `config.json` (#440). When `dashboard.control` is
on, the host renders a **pre-masked copy** of the config into the control spool — every set
secret leaf (node credentials, the stratum and dashboard passwords, the Telegram token, the
Healthchecks ping URL) already replaced by a sentinel — and the editor form prefills from that
copy, mounted read-only. An untouched secret rides back to the host as the same sentinel, and the
host swaps it for the live value when it stages the intent, so the editor and browser never receive
the existing value from this path. Endpoint-coupled sentinels are restored only while their worker,
Monero RPC, or ntfy destination is unchanged; a repoint requires an explicit credential. Host-side
staged copies, which do carry merged secrets, live outside every mount and are written mode 600.

This masking is not a process-isolation claim. The running dashboard necessarily receives the
runtime credentials it consumes — node authentication, the fleet worker bearer, notification
tokens and capability URLs — through its environment, plus derived per-worker read credentials.
A full backend compromise can read those values, rewrite the dashboard database, suppress its
notifiers, and ask to replace any configuration value below the physical-presence boundary. It
also sees the read-only mutation-lock inode and its non-secret holder record so its container
start/stop requests can serialize with host CLI mutations. Read-only prevents it from rewriting
the record, not from holding the advisory lock: a compromised dashboard can make host mutations
time out, an availability impact. Treat the container as semi-trusted and keep the onion behind
Tor client authorization: the request spool is a mutation-request surface, while masking protects
the editor/browser and raw-config mount boundary.

Report any gap in these.
