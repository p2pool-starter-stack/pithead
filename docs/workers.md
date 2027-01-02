# Connecting Miners

How to point miners at the stack. Every miner connects to one endpoint; the stack handles pool
selection, payouts, and the P2Pool/XvB split centrally.

Choose [coordinator-only, coordinator plus a local worker, or worker-only](hardware.md#choose-the-arrangement)
before sizing the machines. The appliance's [role chooser](appliance.md#what-is-this-machine)
sets that arrangement; a worker-only machine holds no chain data or payout wallet configuration.

The endpoint is the `xmrig-proxy` service on port `3333` by default. Every successful coordinator
`setup`, `up`, and `apply` prints the pool URL and says whether stratum authentication is on, or
states that no password is set. When authentication is on, get the password from the
dashboard's **Connect a miner** block. This includes an `apply` with no configuration changes and a
host with local mining enabled.
When stratum TLS is enabled, the output also includes the certificate fingerprint to pin on rigs.
The pool URL uses the dashboard hostname for an all-interface bind, or the configured stratum
bind address; a loopback bind permits local connections only. The dashboard's Connect a miner card
follows the same rule and says so for a loopback bind.

> Do not put a wallet address in your miner config. The P2Pool service on the stack handles payouts.
> Miners only need to know where the stack is.

---

## Already have miners? Connect them

If you already run [XMRig](https://github.com/xmrig/xmrig) (or any RandomX miner), point it at the
stack host on port `3333`:

```json
{
    "pools": [
        {
            "url": "YOUR_STACK_IP:3333",
            "user": "my-rig-01"
        }
    ]
}
```

That is the whole pool config. Start the miner; it appears in the dashboard's Workers Alive table
within a few seconds. Until the first worker connects, that table shows this connect hint with the
stack's address filled in.

- `user` is a label for the rig. Use its hostname to tell workers apart on the dashboard. (No wallet
  address; see above.)
- Point every rig at the same `YOUR_STACK_IP:3333`. The stack aggregates them; nothing per-rig to
  configure beyond the label.
- `YOUR_STACK_IP` is the stack host's IP or a DNS-resolvable hostname. For a stable address on a home
  LAN, set a DHCP reservation (or a static IP) for the stack host.
- Add a backup pool for failover. List a second entry in `pools` (a public pool, or another stack).
  If the Monero node goes down, is still syncing, or P2Pool or monerod cannot make valid work (no
  peers, no ZMQ), the stack stops accepting work so rigs fail over to the backup, then switch back when it recovers. A Tari outage or resync does the same while
  `dashboard.tari_required` is `true` (the default); set it to `false` and only Monero gates the
  work.

### Miner version & compatibility

There's no required miner version. The stack's `xmrig-proxy` and P2Pool speak the standard Stratum
protocol and accept any miner that supports NiceHash (XMRig enables this automatically when it
connects through a proxy). Any reasonably recent XMRig (5.0+, which introduced RandomX) works; the
stack's component versions don't dictate a miner version. When in doubt, run the latest XMRig.

### Networking notes

- Miners connect over your local network (plain stratum). The Tor layer is for the stack's upstream
  connections to the Monero/Tari/P2Pool networks. Your rigs don't need Tor.

### Firewall

- Port `3333` must be reachable from each miner to the stack machine. If the stack host has a
  firewall, allow inbound `3333` from your LAN.
- By default the stack publishes `3333` on all of the host's interfaces (`0.0.0.0`) so any rig on
  your LAN can connect with no extra setup. On a host with a public IP, that port is reachable from
  the internet, and plain stratum is unauthenticated by default, so it should never be exposed there.
  Lock it down with controls that complement each other: narrow the bind address with
  [`p2pool.stratum_bind`](configuration.md#configuration-reference), restrict the source range with a
  host firewall, and/or require a password with [`p2pool.stratum_password`](#authentication).
- `pithead setup` warns when the host has a public IP and stratum is bound to all interfaces
  or to that public address. `doctor` reads the rendered password and TLS settings: neither set
  warns about unauthenticated, cleartext access; password only warns about cleartext; TLS only
  warns that rigs not switched to TLS still connect in cleartext without authentication. Both set
  produces INFO, since cleartext rigs can still connect. Restrict access to your network even with
  both configured. A NAT'd home host with no public IP on its interfaces needs no exposure warning.

#### `p2pool.stratum_bind` — which interface to listen on

This is the host bind address: it controls which network interface the `3333` port is published on.
It takes a single IPv4 address (it maps directly to Docker's port-publish host IP), not a
subnet/CIDR. `192.168.1.0/24` is invalid and is rejected at setup.

| Value | Effect |
|---|---|
| `0.0.0.0` (default) | All interfaces. Every rig on the LAN can connect (and the public IP, if any). |
| `192.168.1.10` | Only the interface holding that LAN IP, not published on a public/WAN interface. Must be an IP actually assigned to the host. |
| `127.0.0.1` | Loopback only. Disables LAN access entirely (e.g. when every worker runs on the stack host itself). |

Narrowing the bind to a LAN IP stops the port appearing on a public interface, but any host that can
route to that LAN IP can still connect. To allow only a specific subnet, use a firewall.

#### Restricting by subnet — use a firewall

Limiting which source addresses may connect (e.g. only `192.168.1.0/24`) is source-based access
control, which a bind address can't express. That's a firewall rule. Examples that allow your LAN
subnet and drop everything else on `3333`:

```bash
# ufw (Ubuntu's default): allow the LAN subnet, deny the rest
sudo ufw allow from 192.168.1.0/24 to any port 3333 proto tcp
sudo ufw deny 3333/tcp
```

```bash
# nftables: allow 192.168.1.0/24, drop other inbound 3333
sudo nft add rule inet filter input tcp dport 3333 ip saddr 192.168.1.0/24 accept
sudo nft add rule inet filter input tcp dport 3333 drop
```

Adjust `192.168.1.0/24` to your own LAN range. Combining both (bind to the LAN IP and firewall the
subnet) is the belt-and-suspenders setup for a host that also has a public IP.

If a worker doesn't show up, see
[Operations › Troubleshooting](operations.md#troubleshooting).

#### Non-standard stratum port

The stratum endpoint is published on `3333` by default. That's the standard path and needs no
configuration — every example on this page assumes it. Only change it if another service on the
host already holds `3333`. Set the port with [`p2pool.stratum_port`](configuration.md#configuration-reference):

```jsonc
// config.json
"p2pool": { "stratum_port": 4444 }
```

After `pithead apply`, point every rig at the new port (`YOUR_STACK_IP:4444`) — a rig still on the
old port can't connect. Configuration preview, `pithead apply --dry-run` and `pithead apply`
check a changed stratum port on the configured bind address and refuse it if the host already
holds it. The control runner repeats this check before committing the configuration. The
current port remains usable for unrelated configuration changes. The check does not reserve
the port; a service that binds it afterwards can still make apply fail.

`apply` requires confirmation for a port change because it disconnects the rigs. The
firewall rules above must allow the new port instead of `3333`. On [RigForge](https://github.com/p2pool-starter-stack/rigforge),
set the matching `pool.port` and run `rigforge apply`.

Only the operator-facing published port moves. P2Pool's own container-internal stratum stays on
`3333` (only `xmrig-proxy` dials it, on the Docker bridge — nothing outside the stack sees it), so
the internal wiring is untouched.

### Authentication

New installs have **no stratum password**. The CLI and appliance setup wizards ask
**Enable stratum password?**, default off. Choose Yes to generate one. Existing and restored
configurations retain their password setting; `"auto"` continues to reuse its saved secret.
The proxy rejects a miner whose `pass` does not match a configured password.

`setup`, `up` and `apply` print the connection details and authentication state. The appliance setup
hand-off shows the password before provisioning. The dashboard's **Connect a miner**
block shows the LAN pool URL, password with Reveal and Copy, and the TLS fingerprint when enabled.
A dashboard without a login also shows the password: anyone on that LAN can retrieve it. Enable
dashboard authentication before sharing access. When no password is set, all these surfaces say so
and miners connect without one.

To adopt it on an existing fleet, update
the rigs first (set each rig's `pass`, or push it over the rigs' control API from the dashboard's
Worker Inspect), then set the password on the stack — a rig with the wrong `pass` is rejected the
moment the stack enforces it.

```jsonc
// config.json — "auto" generates a stable random secret; or set your own string
"p2pool": { "stratum_password": "auto" }
```

After `pithead apply`, get the password from the dashboard's **Connect a miner** block
(it's also saved in `.env` as `PROXY_STRATUM_PASSWORD`). Add it as the `pass` field on every rig;
rigs without it are rejected:

```json
{
    "pools": [
        {
            "url": "YOUR_STACK_IP:3333",
            "user": "my-rig-01",
            "pass": "the-stratum-password"
        }
    ]
}
```

Using [RigForge](https://github.com/p2pool-starter-stack/rigforge) (below)? It's the same
`pools[].pass` field. Set it in the rig's `config.json` and run `rigforge apply`. See
[RigForge › Pithead Integration › Stratum authentication](https://github.com/p2pool-starter-stack/rigforge/blob/main/docs/pithead-integration.md#stratum-authentication-optional).

NOTE: the password travels in cleartext over plain stratum, so this is access control (who may
mine), not eavesdropping protection. On a trusted LAN it's enough; on a shared or untrusted
network, add [TLS](#stratum-over-tls) for confidentiality. Setting it to `""` (or deleting the key)
turns authentication off and keeps the open, no-password behavior.

### Stratum over TLS

`p2pool.stratum_tls: true` (default off) makes the stack serve TLS on the **same** stratum port
(#261). xmrig-proxy detects TLS vs plain per connection, so nothing re-points and a mixed fleet
migrates one rig at a time — rigs still on cleartext keep mining throughout. On the first
`apply`, the stack generates a self-signed certificate (kept beside the chain data, so its
identity survives upgrades) and prints the **SHA-256 fingerprint**; `pithead status` repeats it.

The fingerprint is the whole trust model: XMRig does no CA validation for stratum, so each rig
pins it explicitly. On a rig, set:

```jsonc
// the rig's pool entry (RigForge: same fields, added to its config.json by hand — setup
// prompts only for the pool URL and stratum password, then `sudo ./rigforge.sh apply`)
{ "url": "YOUR_STACK_IP:3333", "tls": true, "tls-fingerprint": "<the printed fingerprint>" }
```

A pinned rig refuses to talk to anything that doesn't hold the stack's exact certificate — a
man-in-the-middle on the LAN gets a handshake failure, not shares. Rotation is regenerate +
re-pin: delete the two files in the stack's `proxy-tls` data directory, run `./pithead apply` (it
prints the new fingerprint), then `./pithead restart` — the proxy reads the certificate at process
start, so a running one keeps serving the old cert until it restarts — and update the fingerprint on
each TLS rig (cleartext rigs are unaffected).

TLS adds confidentiality (nobody on the network reads your worker names or the access password);
the [password](#authentication) stays the access control. Use both. The protection is per-rig:
a rig still on cleartext is still readable — and silently downgradeable — by an on-path
attacker; only the pinned-TLS rigs are covered. Turning the knob off again only affects rigs
with `tls: true` — switch them back to cleartext first.

### Reading each worker's stats (the dashboard's worker API probe)

Beyond what the proxy reports, the dashboard fetches each connected miner's own xmrig HTTP API
(`http://<miner-ip>:8080/1/summary`) for uptime and per-miner hashrate. It does this one way, chosen
by config; there's no trial-and-error. Defaults match a stock
[RigForge](https://github.com/p2pool-starter-stack/rigforge) worker: an open, read-only API (xmrig
`http.restricted` with no `access-token`) on port `8080`, so the standard stack needs no
configuration.

`workers.api_port` uses port `8080` when omitted or set to `null`; a per-worker `workers.list[].port` overrides it for that rig.

To point it at a differently-configured fleet, set
[`workers.api_auth`](configuration.md#configuration-reference) (and `workers.api_port` /
`workers.api_token`):

| `workers.api_auth` | Use when… | Bearer sent |
|---|---|---|
| `none` *(default)* | miners expose an open, restricted API (no token) | — |
| `name` | each miner's `access-token` equals its stratum name | the worker's name |
| `token` | all miners share one API token | `workers.api_token` |

Only the worker's validated IP is ever contacted; a miner-controlled worker name is never used as a
request host (the SSRF guard). Only workers the proxy reports as online are probed, plus any rig
whose previous probe answered (a RigForge rig with its miner stopped but its feed up). A worker the
proxy still lists but reports offline, whose last probe failed, is not probed and carries no badge.
If a probe fails, the worker isn't dropped: it keeps its
proxy-reported hashrate and is badged on the dashboard, with a single log line naming the URL,
status, and likely fix, so a misconfigured API reads differently from an offline miner. Which badge
depends on whether the rig is *adopted* — whether its [`workers.list`](#per-worker-overrides) entry
carries a control token:

| Rig | Badge | Meaning |
|---|---|---|
| adopted | `api ⚠` | the configured probe failed — check `workers.api_auth` / `api_port`, or the miner's xmrig `http` settings |
| not adopted | `not adopted` | the probe failed and the dashboard holds no control token for the rig. A rig the setup wizard set up needs adopting from [Worker Inspect](dashboard.md#worker-inspect); a miner you configured yourself needs the same check as the row above |

> Upgrading? Earlier builds provisioned each miner with `access-token = <worker name>`. If your
> miners still carry a token, set `workers.api_auth: name`, otherwise the new no-auth default probe
> gets `401` and every worker is badged — `api ⚠` if adopted, `not adopted` if not; both tooltips
> name this key. (Reprovisioning the miners to drop the token is the
> other option; new RigForge workers ship open by default.)

#### Per-worker overrides

`workers.api_auth`/`api_port`/`api_token` set the probe for the *whole* fleet. When one rig differs
— its API is on a different port, on another interface than the address it mines from (NAT,
multi-homed), or carries its own read-only probe credential — override just that rig with
[`workers.list`](configuration.md#configuration-reference), a list of
`{name, host?, port?, api_token?, token?, watts?, control_port?, rig_id?}` objects. Every field but `name` is optional:

```jsonc
// config.json — the rest of the fleet keeps the workers.* defaults
"workers": {
    "list": [
        { "name": "rig-01", "port": 18080, "rig_id": "0a1b2c3d4e5f60718293a4b5c6d7e8f9" },
        { "name": "rig-02", "host": "10.0.0.9", "api_token": "read-only-probe-secret" }
    ]
}
```

`dashboard.workers` was a deprecated alias for `workers.list` (#506) and was removed in 2.0.0
(#1832): it is no longer read. A config from before the move still works, because the first
command to read it migrates it in place — the entries move to `workers.list`, the old key is
deleted, and the pre-migration file is kept beside the config as `config.json.bak-1x`. A restored
1.x backup is migrated while it is staged and leaves no `.bak-1x`: the archive is the
pre-migration copy. The same pass renames a `xmrig_proxy.*` block to `xvb.*`. Setting an old and a new key to *different*
values is refused, so the migration never has to guess which one you meant; set to the same value,
the old key is dropped. Schema defaults never refuse either: an empty array carries no descriptors
(#679), and a `xmrig_proxy.*` value at its 1.x default (`enabled: true`,
`url: na.xmrvsbeast.com:4247`, `donor_id: auto`) is what a 1.x config editor saved beside your
`xvb.*`, so the `xvb.*` value is kept (#2690).

The merge rule is: **per-worker field > fleet default > built-in default.** A rig with no entry (or
an entry that only sets `port`) inherits everything else from `workers.*`. A per-worker `api_token`
turns on token-auth for that one rig regardless of the fleet-wide `api_auth` mode. It requires an
operator-set `host`, is bound to that host and API port, and must be read-only at the miner.
`workers.list[].token` is different: it is the write-capable RigForge control token, retained
host-side for Worker Inspect; it is never copied into dashboard `.env` or used as a probe Bearer.

`watts` is a manual power-draw estimate (in watts) for the dashboard's
[energy & profit calculator](dashboard.md#energy--profit). Set it only for a rig whose enriched feed
reports no measured watts — macOS (the RAPL probe is Linux-only), a non-RigForge miner, or an older
kit — so the fleet power total still counts it (marked *estimated*). A RigForge rig on Linux reports
its own watts and needs no estimate.

`control_port` (default `8082`) is the rig's writable control API port (remote rig control is beta
in 2.0.0: an appliance rig listens for control at every boot, pinned to the coordinator and gated
by its token, and dashboard writes need adoption), used by
[Worker Inspect](dashboard.md#worker-inspect) to push config changes from the dashboard. Set it
alongside `host` and `token` to make a rig editable — either by hand in `config.json`, or from
Worker Inspect's own **adopt form** on a rig that doesn't have an entry yet; leave the whole
feature off by not enabling the dashboard control channel. The token is the rig's `ACCESS_TOKEN`;
the Adopt POST handles it transiently, then Pithead persists it host-side for writes. The steady
dashboard runtime gets only a lowercase hex HMAC-SHA256 read bearer (token as key,
`rigforge:api-read:v1` as the message). This split requires a
cryptographically random token of at least 32 ASCII characters; generate one with
`openssl rand -hex 16`. A shorter legacy token still works for raw host control but gets no derived
read bearer, because the bearer would make guessing that token offline practical.

An appliance rig defaults `DONATION` to 0 and honours any value from 0 up: the XMRig it runs is
patched with a minimum donate level of 0 (RigForge 1.18.1 and later compile the same minimum; an older
RigForge-built rig needs a RigForge upgrade first). Machines › rig shows the level the miner reports and,
when it differs, the configured one with the reason ([XMRig developer donation](donation.md#xmrig-developer-donation)).

! The control token is **write-capable** and travels in **cleartext HTTP** over the LAN (like the
stratum password): a change can alter a rig's pools or its thermal `watchdog`/`max_temp_c`, so anyone
who can sniff or MITM the mining LAN and capture the token can push config to your rigs. Keep the
mining LAN isolated from untrusted devices, and treat the token as a secret. After the Adopt POST,
it is retained only in owner-protected host config and spool state, never in dashboard responses,
logs, feed credentials, support bundles, or other exported artifacts. A separate `api_token`, if
configured for a non-RigForge miner, is a read-only probe credential and reaches only the
dashboard's owner-protected environment; do not put a write-capable token in that field.

NOTE: a rig provisioned by the appliance (the setup page's RigForge choice) ships with control
**on**, pinned to the Pithead it was pointed at. Its rendered RigForge config carries the `pools`
entry — pool, worker name, stratum password — plus an `ACCESS_TOKEN` minted at setup, `api:
enabled` and `control: enabled` with `api_allow_from` set to that Pithead's IPv4 address.
`control_upgrade` stays off: an appliance rig updates through its own signed image, never through
RigForge's upgrade path, and the coordinator's **Upgrade rig…** offer does not apply to it — see
[Updating a rig](appliance.md#updating-a-rig). The token is shown once, on the setup page's rig card, beside the rig's
address. Until you adopt the rig — paste both into Worker Inspect's adopt form, or add its
`host` + `token` entry to `workers.list[]` by hand — the dashboard's probe is refused (the feed
wants the token) and the rig's row is badged `not adopted`, though it mines all the while. A rig
pointed at a pool with no IPv4 address (an onion address) renders with control off and the feed
on. The appliance's built-in miner (the **Pithead + RigForge** choice) still ships without
control: it sits on the same machine as the dashboard.

Entries are matched by `rig_id` first, then `name`, then IP. A match on `rig_id` — the rig's
32-character lowercase hex identity id, which the rig's RigForge feed reports and adoption records —
wins over the other two whenever both the feed and the entry carry an id, so a renamed rig keeps its
record. `name` is the rig's stratum worker name (the part before any `+` suffix); on a miss the
dashboard falls back to matching the rig's connecting IP against an operator-set `host`. A name or IP
match whose id differs from the entry's never adopts that record: the row surfaces as an *identity
change* instead of being silently taken over. The id is a lookup hint only — it authenticates
nothing, and a rig claiming an unknown id answers exactly like a rig whose feed carries none.
Duplicate names are legal but only the first-declared entry wins, so **renaming a rig means
updating its entry** here — unless adoption recorded its `rig_id`, which survives the rename.

`host` exists for the case where a rig's API isn't reachable at the address it mines from. It must
be set by you in `config.json` and is never taken from anything a miner advertises: the dashboard
will not send a configured token to a host a miner could control (the same [SSRF guard](#authentication)
as the worker-name rule). `host` is required for `api_token` and for RigForge read-bearer derivation.
Both probe credentials are bound to the configured name, host, and API port, so a stale map fails closed during
an endpoint change instead of forwarding the old rig's read capability to a new address or service.

The standard fleet — everyone on `8080`, token = rig name or open — needs no `workers.list`
at all.

#### RigForge enriched feed

A [RigForge](https://github.com/p2pool-starter-stack/rigforge) rig also serves an enriched read API
on port `8081`: the same `/1/summary` the dashboard already polls, plus a `rigforge` block carrying
the rig's RigForge version, tuning state, power draw and efficiency, CPU/firmware health, and
watchdog temperatures — and, on current RigForge, the appliance `os_version`, the rig's identity
`rig_id`, and display-only hardware hints (MAC prefix, board UUID, CPU model) on authenticated
reads. Point that rig's descriptor `port` at it to pick the block up:

```jsonc
"workers": {
    "list": [
        { "name": "rig-01", "port": 8081 }
    ]
}
```

The feed's top-level `generated_at` stamp decides whether its live telemetry is current, and
`xmrig_api: "unreachable"` shows the miner as down. The `config` block is the rig's effective writable
config, which Worker Inspect prefills from. A RigForge older than v1.10.0 sends none, so the editor
falls back to the last config Pithead pushed.

Nothing else changes — the enriched feed is a superset, so uptime and per-miner hashrate come from
the same response. The dashboard then shows attention and live chips (alarm states, power, temperature) in the list and
the full health/power/tune/watchdog detail in Worker Inspect for that rig (see
[Dashboard › Workers Alive](dashboard.md#workers-alive)). A plain-xmrig rig
on `8080` sends no `rigforge` block and reads exactly as before — no chips, no error. The same is
true of any of the new fields individually: an older RigForge reports no `rig_id` or `os_version`,
and an identity probe that found nothing reports a null hint (the hints are display-only — nothing
authenticates from them); each absence is *unknown*, never an error. Each worker response is read
under a fixed 1 MiB ceiling — measured well above the largest legitimate `/1/summary` — so an
out-sized reply fails that one worker's probe (with one rate-limited log line) instead of the
whole poll. The feed is
open when the rig has no `ACCESS_TOKEN`. For an adopted token-protected rig, RigForge 1.17.2 or
newer accepts the read-only bearer Pithead derives; an older release needs a RigForge upgrade before
it can enrich (through Worker Inspect where remote upgrades are enabled, or locally otherwise). The
raw control token is not retained in the dashboard runtime or used for feed reads.

Current RigForge feeds stamp each response with UTC `generated_at`. Pithead ages that producer stamp,
not the HTTP fetch: cached bytes can still arrive successfully after the refresh job freezes. Reports
over a minute old show only their age; reports from older RigForge versions without the stamp show
**agent freshness unknown**. In either case Pithead hides the report's miner state, version, health,
power and temperature until a current stamped payload arrives. The proxy's connection and accepted
shares remain the source for whether the worker is online and for worker-offline alerts.

If the block also carries a `control` object — `{change_id, status, reason}`, mirroring the rig's
own control-API `/status` response read-only — the dashboard reconciles it against the [Worker
Inspect](dashboard.md#worker-inspect) change history (#579): a still-`accepted` row whose
`change_id` matches is updated to the reported terminal `status` — `applied` / `rejected` /
`rolled_back` / `failed` (a control-apply outcome), `noop` (already on the target) / `throttled`
(the rig's own anti-beacon window, retry-later not a fault — both control-upgrade outcomes) or
`superseded` (a newer change replaced it before it ran, from RigForge v1.20.0). This is how a
rollback, or any other terminal outcome the rig reports past the host runner's own status-poll
deadline, still reaches a terminal state without a second authenticated dial to the control port.

RigForge ships this mirror from **v1.15.0** (rigforge#346). A rig on an older release, or one with
no `control` block at all (plain xmrig, or a rig that has never taken a control-apply/-upgrade),
parses to nothing — a slow-terminal outcome on those rigs stays `accepted` until the rig reports a
status the dashboard recognizes.

#### A cloned, moved or dead stick

The rig id identifies a stick, so the dashboard can tell three look-alike situations apart. On
every poll it reads the id from each connected row's feed, then reads the proxy's connection
listing and counts each machine address connected under that row's worker name: the stratum
`rig-id` when the rig sets one, else its pool login. Only connection addresses count. A row's own
IP does not count, because the proxy keeps the IP of whichever connection joined last. The feed's
`rig_id` and the stratum `rig-id` are separate settings and need not match. Two machines that share
one pool login and set no stratum `rig-id` reach the proxy as one worker, and the dashboard cannot
tell them from a clone, so give each rig its own pool `user` or `rig-id`.

| Situation | What you see | What to do |
| --- | --- | --- |
| **Clone** — two machines boot from copies of one stick, so both carry the same name, token and rig id | The proxy lists both machines as one worker row whose IP is whichever copy spoke last; presence alone hides the second copy. Within three poll intervals (90 seconds at the default `UPDATE_INTERVAL`) the id answers from two machine addresses. The worker carries a **duplicate identity** fault, and Worker Inspect's apply, upgrade and restart refuse before anything is sent to either rig: *shares its rig id with another machine … re-key one copy*. A poll in which the rig's feed does not answer leaves the fault set. | Re-key one copy: give it its own worker name (pool `user`), a new rig id and a new access token, then adopt it from its own row under that name. The fault clears within one window, once the old id answers from one machine address only. A new token alone, or a re-keyed copy that keeps the worker name, still reaches the proxy as one worker, so the fault stays. |
| **Moved stick** — the same stick in different hardware | One IP keeps answering with the same id while the display hints (MAC prefix, board UUID, CPU model) change. It is recorded as an info event, `rig-identity` / `moved-hardware`, in the Security panel's event log, at most once an hour per rig id, however long the stick was off between the two answers. The event needs the same address: hardware that gets another DHCP address records no event. Nothing is blocked. | Nothing: the record, history and token follow the id. |
| **Dead stick** — the machine is gone or off | The row goes offline and stops answering. No fault is raised by the dead stick alone; a replacement booted from a copy counts as a clone only while the original's last answer is still inside the window. | Adopt the replacement; remove the dead entry once the replacement is live. |

A clone shares the token, so rotating the token on one rig (the Remove rig action, tracked in
issue #4016) reaches only the copy that answers the rotation; the other copy keeps the old token until it
is re-keyed, which is why the fault stays up until one copy is re-keyed. The fault state is held in
memory: a dashboard restart forgets it and raises it again within the window if both copies still
answer. A stick whose DHCP address changes can raise the fault for up to one window while the old
address is still inside the window, then it clears on its own; two stratum connections from the
same address — a miner running several stratum threads — never raise it. A failed feed read does
not lift the fault at once: for one window after the rig's last answer, the dashboard keeps
counting the worker's connections under the rig id it last reported. Neither the pool login nor the rig id authenticates anything: any machine on the LAN that
opens a stratum connection under a worker's name, or whose feed serves that worker's rig id under
another name, raises that worker's fault, and the fault stays until that machine disconnects. It
blocks control and update for that worker and gives the machine no access to the rig.

#### RigForge new-release badge

When `dashboard.check_for_updates` is on, the dashboard also compares each rig's reported RigForge
version against the latest published RigForge release and badges the rigs that are behind — in the
Workers Alive table and in Worker Inspect, next to the version. The badge is notify-only and links
to the release notes; upgrading the rig is still done on the rig.

One fetch covers the whole fleet: the release check is hourly, rides the same Tor route as the
stack's own new-release check, and fails silent offline (no badge, no error). The same
`dashboard.check_for_updates` flag gates both checks — off means neither dials GitHub.

Only rigs on the enriched `8081` feed report a version. A plain-xmrig rig on `8080` has no version
to compare, so it shows no badge — that reads as "unknown", not "up to date".

#### One-click rig upgrade

With the control channel on (`dashboard.control.enabled`) and the rig editable (an operator-set
`host` + `token` in `workers.list[]`), the badge gains an **Upgrade rig…** button in
[Worker Inspect](dashboard.md#worker-inspect): arm, confirm, and the rig checks out and installs
the latest RigForge release itself — the per-worker twin of the stack's one-click upgrade.

The rig side must opt in: RigForge's `control_upgrade` capability (default off, on top of its
`control` flag, bearer token, and source pin) and RigForge **v1.11.2 or newer** — earlier versions
refuse legitimate upgrades on a fresh clone. See
[RigForge › ADR 0002](https://github.com/p2pool-starter-stack/rigforge/blob/main/docs/adr/0002-remote-worker-upgrade.md)
for the rig's own guard chain (monotonic version, tag must be an ancestor of `main`, rollback when
the miner doesn't come back live, and a six-hour throttle between attempts).

What the dashboard sends is a proposal, not a target: the host-side runner re-derives the real
latest release from the RigForge release API over Tor and refuses a mismatch, then resolves the
rig's address and bearer from `config.json` — the container never holds the token and cannot choose
what gets installed. The dial to the rig itself rides the mining LAN, like every control-path dial.
A rig already on the latest release short-circuits to a no-op without dialing, so the rig's
six-hour window isn't burned; a repeat click inside that window surfaces as retry-later.

An upgrade can rebuild the rig's miner (about ten minutes when the XMRig pin changed). The runner
polls the rig to a terminal outcome with a hard cap; past the cap the panel reports the upgrade
still running. Once the runner reports the rig rebuilt (or is still rebuilding), the dashboard
re-reads that one rig's status itself — a few bounded tries, not a new steady-state poll — instead
of waiting out the normal 30-second cycle, so the version and the badge usually clear within
seconds of the rebuild finishing rather than up to a full cycle later. Each probe writes to the
worker's current entry, so a main-loop cycle that lands mid-refresh does not orphan the result.

Worker Inspect then re-reads the rig every three seconds, for up to 90 seconds, until it reports the
target version; the upgrade result line and any unsaved edits stay put, and a "waiting for the rig
to report" note shows meanwhile. If the rig has not reported by then the note says so and asks for a
reload. A rejected or failed upgrade is re-read once and shows its message without waiting.

#### Restart a rig

With the control channel on and the rig editable, **Restart rig…** under Advanced in the
[lean preview's Machines inspector](dashboard.md#machines-in-the-lean-preview)
restarts that rig's miner through the rig's own `POST /restart` on its control port. RigForge added
the verb in v1.20.0 ([rigforge#874](https://github.com/p2pool-starter-stack/rigforge/issues/874)),
so the dashboard offers it only for a rig whose fresh feed reports v1.20.0 or newer, and
`POST /api/control/worker-restart` answers `409` for any other. The request carries the rig's name
only; the host-side `worker-restart` action resolves the address and bearer from `config.json`, like
`worker-apply`, and one restart runs per drain. The rig's token needs the restart grant
(`ACCESS_TOKENS_RESTART` on the rig, or the main `ACCESS_TOKEN`). Like apply and upgrade, a restart is
refused for a rig that shares its rig id with another machine.

The runner polls the rig's `/status?change_id=…` for about 90 seconds. `applied` means the miner
reports a live hashrate again; `failed` means it restarted and never went live; `rejected` carries
the rig's reason (a thermal hold, or another apply or upgrade in flight, which the rig answers with
`409`); `throttled` means the rig's own 60-second window. A restart still running at the cap is
recorded as `accepted`. A rig that answers `404` predates the verb. Poll the outcome with
`GET /api/control/result?id=…` like any control request.

#### Update all rigs

The Machines page offers it as **Update all rigs to <version>** with a review dialog and a progress list; see [Machines in the lean preview](dashboard.md#machines-in-the-lean-preview).

`GET /api/control/worker-upgrade-all` lists what an update-all run would do, and `POST` starts it.
The plan names the target version (the cached latest RigForge release), the managed rigs that are
behind it, and the rigs that cannot take the upgrade with the reason: offline or stale telemetry, an
unrecognised version, not adopted, control API unreachable, or an appliance rig that updates with its
Pithead OS image instead. A rig already on the latest release is not listed. The control
channel and its editor must be on, as for the single-rig upgrade.

The start request carries only the version the operator reviewed. The dashboard derives the rig
names itself and refuses with a conflict when the latest release changed, when no managed rig is
behind, or when a run is already in progress (including one just started from another click). The host-side `worker-upgrade-all` action then runs
the single-rig upgrade for each rig in turn, so every guard above applies per rig: the host
re-derives the target, resolves each rig's address and bearer from `config.json`, and polls to a
terminal outcome. One rig's failure never stops the others.

The run's result file lists every rig with its settled outcome (`applied`, `noop`, `throttled`,
`rolled_back`, `rejected`, `failed`, or `accepted` while the rig is still rebuilding) as it lands, and
`GET` returns the newest run, including a run the host rejected whole (for example inside the cooldown), so progress and refusals survive navigation and reload. An accepted request is not
reported as done. Each outcome is also recorded in the rig's change history, and one Telegram (and
webhook or ntfy) summary is sent when the run settles. It names each rig that did not finish cleanly
with its outcome only: the rig's own reason text stays in the change history and is never sent to a sink.
It goes to every enabled sink, with no per-event toggle, so it is silent only when notifications are off.
The dashboard also refreshes the telemetry of each `applied` or `accepted` rig in the background, one
rig at a time; neither the summary nor the next run waits for that refresh.

The runner handles one request at a time, so a run holds it for up to about two minutes per rig,
and one run takes at most 20 rigs. Rigs beyond that report `not_started`; start another run for
them once the five-minute cooldown after a run has passed. Other control requests wait behind a run. If the dashboard restarts mid-run, the host
finishes the run, but the history rows and the summary are not written.

---

## New to mining? Start with RigForge

If you don't have miners set up yet, use
[RigForge](https://github.com/p2pool-starter-stack/rigforge), the companion miner kit for this stack.

RigForge builds XMRig from source, applies CPU- and kernel-level tuning (HugePages, MSR, NUMA), and
runs it as a managed service. During setup it asks for your stack's hostname and configures the
`3333` connection.

```bash
git clone --branch v1.18.1 https://github.com/p2pool-starter-stack/rigforge.git
cd rigforge
chmod +x rigforge.sh
sudo ./rigforge.sh
```

See the [RigForge README](https://github.com/p2pool-starter-stack/rigforge) for the full guide,
including [worker hardware requirements](https://github.com/p2pool-starter-stack/rigforge#-hardware-requirements),
kernel tuning, and verification.

## Mine on the stack host itself

Opt in to a co-located RigForge worker on the stack host, pointed at the stack's own stratum over
loopback — no LAN exposure, no firewall rule, no Tor hop. Leave CPU and memory headroom for the
coordinator; available CPU alone does not establish useful hashrate or absence of contention.
See [Hardware Requirements](hardware.md#choose-the-arrangement) for the separate budgets and
the pending co-location measurement.

**On the appliance, this is built in.** The image carries a pinned RigForge tree and a prebuilt
XMRig, so answering yes to "Mine on this machine too?" in the setup wizard is the whole job:
pithead renders the miner's configuration (pool, stratum password, the stack's HugePages
headroom, and a ceiling on how large the HugePages pool may grow), runs RigForge's setup in its
appliance mode after the stack is up, and repeats that on every boot — the miner's service lives
in `/run` and is re-created each time, like every other
derived thing on the appliance. The worker appears in the dashboard's Workers Alive table; toggle
`local_miner.enabled` from the dashboard's configuration view to turn it off or on again. The
miner's own API is enabled on loopback port 8081 with a token pithead mints and keeps, and the
dashboard probes it there; the proxy reports the miner from the Docker bridge gateway, so that
row is matched by the miner's name and gateway source, shown as "this machine", and never
adopted. A `local_miner` field in a rig's API reply is ignored: only that name-and-gateway
match marks a row as this machine. If the API does not answer, the row says "api unreachable". Apply
starts or stops the built-in miner without rebooting, even when this is the only setting changed.
`up` also converges the built-in miner after starting the stack, including after a shell restore
following config-reset and reboot. Boot-owned startup defers miner setup until after the A/B
slot commits, including when migration releases the held chain services. The boot then runs miner
setup once with a 30-minute timeout; a slow or failed miner cannot delay the commit. Interactive
setup also provisions the miner once, after its stack-start prompt. Miner setup failures warn
without failing stack startup. The rest of this section is the DIY flow.

Opt in during `./pithead setup` (the prompt "Also mine on this machine with its spare CPU?", off by
default), or set it in `config.json`:

```json
{
  "local_miner": {
    "enabled": true
  }
}
```

Run `./pithead apply`. Setup, up, and apply print the local pool
URL (`127.0.0.1:3333` by default, or your `p2pool.stratum_bind` address and `p2pool.stratum_port`)
and authentication state, including an explicit “none set” when authentication is off.
Get a configured password from the dashboard's **Connect a miner** block.
Install [RigForge](https://github.com/p2pool-starter-stack/rigforge) on the same host and enter the pool
URL and password when it asks; the worker self-registers and appears in the dashboard's Workers Alive
table like any other rig.

On DIY, Pithead does not install, run, or tune the miner. RigForge owns all host-level tuning —
HugePages, GRUB, MSR, the CPU governor, and the miner service. Two things to know before enabling
it:

- **RigForge's tuning is host-global.** It sets a `performance` CPU governor and may reserve
  HugePages box-wide, which affects every workload on the machine, not just the miner. That is fine
  on a dedicated appliance; weigh it on a shared home server (see
  [Co-hosting on a shared server](configuration.md#co-hosting-on-a-shared-server)).
- **The stack always wins.** Cap the miner's thread count in RigForge so mining never starves the
  node's sync or share submission. The mining path is plain stratum over loopback, so it carries no
  privacy impact.

---

## See also

- [Getting Started](getting-started.md) — first-run setup and what to expect while the node syncs.
- [The Dashboard](dashboard.md) — the Workers Alive table and per-worker stats.
- [Hardware Requirements](hardware.md) — sizing the stack host (miners are sized in RigForge).
