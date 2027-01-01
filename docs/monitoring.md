# Monitoring & alerting

Pithead can ping an external **dead-man's switch** so you find out when your mining host
goes down — even when it can't tell you itself. It also serves a
[Prometheus `/metrics` endpoint](#prometheus-metrics) for operators who run their own
monitoring stack.

## Why an *external* monitor?

If the stack hits a problem while the machine is still alive — a node falls out of sync, a
container crashes — it can notice and react locally. But the failures that hurt most are the
ones that kill the whole host: **power loss, a kernel panic, a dead NIC, the box hanging**. A
dead machine can't send its own "I'm down" alert.

[Healthchecks.io](https://healthchecks.io) solves this by inverting the logic. The stack
periodically pings a unique URL; **Healthchecks.io alerts you when the pings *stop***. Because
the alert is evaluated on Healthchecks.io's servers, it survives the very outage you want to
catch. It's a *dead-man's switch*: silence is the alarm.

This is **off until you configure it** and entirely optional — with no ping URL set, nothing
pings and nothing is logged.

---

## Setup (about 5 minutes)

### 1. Create a check on Healthchecks.io

1. Sign up at [healthchecks.io](https://healthchecks.io) — the **free tier** (20 checks, 3
   months of history) is plenty for one stack. (Prefer to self-host? See
   [Self-hosting](#self-hosting-your-own-instance) below.)
2. Create a new check. Name it something like `pithead`.
3. Set its schedule. The recommended values pair with Pithead's fixed 60-second ping and with
   the Tor egress healer's first repair, which comes 5 minutes after egress fails:
   - **Period — 5 minutes.** How often Healthchecks.io *expects* a ping.
   - **Grace — 5 minutes.** How long after a missed period before you're alerted. Period plus
     grace is about **10 minutes** of true silence, longer than the healer's time to first
     action, so a Tor fault the stack can repair is repaired before the alert fires. Keep period
     plus grace above 5 minutes. Shorten it for faster alerts (more false positives on Tor
     faults and dashboard restarts), lengthen it to tolerate longer ones.
4. Copy the check's **ping URL** — it looks like `https://hc-ping.com/<uuid>`.

### 2. Choose where alerts go

On the check's **Integrations** tab, point it at however you want to be notified — **email**,
**Telegram**, Slack, Discord, a webhook, and more. If you already run the [Telegram
bot](telegram.md), route Healthchecks.io to the **same** Telegram group, so host-down alerts and
in-stack events land in one place — step-by-step in
[Telegram › Adding Healthchecks.io to the same group](telegram.md#adding-healthchecksio-to-the-same-group).

### 3. Paste the ping URL into `config.json`

Add a `healthchecks` block with your ping URL — that URL is the on switch (see
[`config.reference.json`](../config.reference.json)):

```json
{
    "healthchecks": {
        "ping_url": "https://hc-ping.com/your-unique-uuid-here"
    }
}
```

`ping_url` is the only key — an `http://` or `https://` URL turns the monitor on, blank keeps it
off. A value with any other scheme is treated as unset: nothing pings, and nothing is logged.

### 4. Apply

```bash
./pithead apply
```

`apply` previews the change and recreates the dashboard container. The ping URL is treated as
a secret — it's stored in the owner-only `.env`, never echoed by `apply`, and never logged.

That's it. Within a cycle or two the check on Healthchecks.io turns green. Kill the stack (or
the whole host) and, once the period + grace elapses, Healthchecks.io alerts you.

---

## How it works

- A task of its own in the dashboard process sends the ping every 60 seconds, started at dashboard
  startup and independent of the data-collection loop, so a stalled collector or a long `apply`
  lock does not delay it. Each attempt runs in a child process that is killed
  after 30 seconds, whatever the endpoint sends, so a stalled or trickling endpoint cannot hold the
  ping. A failed attempt is retried once, in the same cycle, on a fresh isolated Tor circuit, and
  both attempts are recorded. If the host
  dies, the dashboard dies with it, the pings stop, and the alert fires. If only the dashboard
  container restarts briefly, the **grace period** absorbs the gap.
- **A stalled data loop shows on the dashboard instead.** The ping keeps its rhythm whatever the
  data loop does. When the loop has completed no poll for 15 minutes, the dashboard header shows a
  **Data loop stalled** badge; see [Data loop stalled](#data-loop-stalled).
- **What the check means: host up and Tor egress working.** The ping travels over Tor, so the
  check goes red when the host is down, when the dashboard is not running, or when Tor egress
  stays broken. It does not mean the host alone is down.
- **Liveness only — is the *stack* up.** This is a pure dead-man's switch: it reports that the
  dashboard loop (and therefore the host) is alive, nothing more. It deliberately does **not** try
  to say whether a node is synced or a miner is connected. In-stack health — monerod or Tari down
  while the box is still running — is reported by the [Telegram alerter](https://github.com/p2pool-starter-stack/pithead/issues/121)
  (#121), which can send a specific, actionable message a single red check can't. Two tools, two
  jobs: Healthchecks answers "did the whole thing die?", Telegram answers "what's wrong inside it?".
- **Always over Tor.** The ping goes through the stack's [Tor](architecture.md) SOCKS proxy, so the
  endpoint only ever sees a Tor exit, not your host IP — it's never a clearnet beacon. This means
  your ping URL must be reachable over Tor (hosted `hc-ping.com` is; a self-hosted instance must be
  public or an onion service — a LAN-only address won't work). See the [Privacy note](#privacy-note).
  Because the ping needs Tor, a Tor outage stops it and trips the check: the alert is evaluated on
  Healthchecks.io's servers, so it reaches you even though the stack's own Telegram alerts, which
  also travel over Tor, cannot leave the box. Healthchecks.io going quiet is the backstop for that
  outage. For the detail the silence cannot give, open the dashboard over the LAN: it shows
  **Monero node offline** with the auto-heal state, and needs no Tor.
- **Fails quietly, rejects loudly.** A ping that can't get out — you're offline, or Tor is
  momentarily down — is logged at debug level only; Healthchecks.io alerts on the missed ping
  regardless, which is the point. A ping the endpoint *answers* with a non-2xx status is different:
  a revoked or mistyped URL logs `Healthchecks ping rejected: HTTP <code>` once, on the transition.
- **A failed ping leaves a record.** Every failed attempt is appended to a ring of the last 50 rows
  in the dashboard's own store: a timestamp, a reason class — Tor proxy, name resolution,
  connection, or the HTTP status the endpoint answered — and nothing else. The ping URL is
  **never** stored: it is the check's credential, so what gets recorded is the exception's class
  and the status code, never a message. The **Stack Topology & Egress** card shows the recent
  failures under **Monitoring ping** — "No failed pings recorded." while things are calm, a
  timestamped list afterwards — so a broken Tor path and a dead stack stop looking identical from
  the outside. Recording can never disturb the loop that keeps the box alive: a failing write costs
  a row, nothing more.

---

## Configuration

There's a single key: **`healthchecks.ping_url`** — set it to turn the monitor on, leave it blank
to keep it off. The stack then pings that URL over Tor every 60 seconds. Full reference (with the
secret-handling and Tor-reachability notes): [Configuration › reference](configuration.md#configuration-reference).

> Auto-provisioning the check via the Healthchecks.io Management API (so you wouldn't have to
> copy the URL by hand) was considered but deliberately left out: it would mean storing a
> high-privilege API key in your config. Manual setup keeps it simple, secret-free, and works
> equally well with a self-hosted instance.

---

## Self-hosting your own instance

Healthchecks is open source and [self-hostable](https://healthchecks.io/docs/self_hosted/). To
point Pithead at your own instance, just paste its full ping URL into `ping_url` — it already
carries your host, so nothing else is needed:

```json
{
    "healthchecks": {
        "ping_url": "https://hc.example.com/ping/your-unique-uuid-here"
    }
}
```

Because the ping **always goes over Tor**, your instance must be reachable that way: expose it as
an **onion service** (best for privacy — the ping stays on Tor end to end) or on a public URL. A
LAN-only address (e.g. `http://192.168.1.10/...`) won't work — Tor can't route to private addresses.

---

## Privacy note

The ping is **always routed over Tor**, reusing the same bridge Tor SOCKS proxy as the XvB fetch —
so the endpoint sees a **Tor exit**, not your host's IP, and the DNS lookup goes through Tor too
(`socks5h`). There is no clearnet mode; the dead-man's switch is never an IP beacon.

Two things to know:

- **Tor is part of the ping path.** If the Tor container is down while the host is up, the ping
  can't get out and the check will eventually alert, reading as "host down" while the host is up.
  With `tor.auto_heal` on and `dashboard.control.enabled: true`, the first repair (a circuit
  refresh) comes 5 minutes after egress fails, inside the recommended period plus grace, and pings retry every minute, so only a
  sustained Tor outage trips it. That's usually what you want (Tor down *is* a problem worth knowing about, and
  it silences the [Telegram alerts](telegram.md#privacy-and-secrets) too). One such outage is
  Tor stuck on a **failing guard** — bootstrapped, mining fine, but clearnet exits dead (#424):
  `./pithead doctor` diagnoses it. `tor.auto_heal: true` tries bounded circuit
  refresh, then a host-gated state reset, before one possible Tor restart, including on **No login**
  appliances through a host-restricted healing channel; `./pithead restart tor` is the manual restart. See
  [Operations › Troubleshooting](operations.md#troubleshooting).
- **Your ping URL must be Tor-reachable.** Hosted `hc-ping.com` is. A self-hosted instance must be
  public or, better, an **onion service** — paste its `.onion` URL and the ping stays on Tor end to
  end with no exit node in the middle. A LAN-only address won't work (Tor can't route to it).

---

## Optional: a host-level ping, independent of the dashboard

Pinging from the dashboard loop covers the big failure modes (host death, dashboard crash). If
you want a liveness signal that doesn't depend on the dashboard at all — handy on a dedicated
mining box — add a small **systemd timer** on the host that curls the same (or a second) ping
URL:

```ini
# /etc/systemd/system/pithead-heartbeat.service
[Unit]
Description=Ping Healthchecks.io (host heartbeat)
[Service]
Type=oneshot
ExecStart=/usr/bin/curl -fsS -m 10 --retry 3 https://hc-ping.com/your-unique-uuid-here
```

```ini
# /etc/systemd/system/pithead-heartbeat.timer
[Unit]
Description=Run the Healthchecks.io heartbeat every minute
[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
[Install]
WantedBy=timers.target
```

```bash
sudo systemctl enable --now pithead-heartbeat.timer
```

Use a **separate** check for the host timer if you want to tell "the host is up" apart from
"the mining stack is up."

---

## Verifying & troubleshooting

- **The check never goes green.** Confirm `ping_url` is set and you ran `./pithead apply`, then
  check the dashboard logs (`./pithead logs dashboard`) for a `Healthchecks.io dead-man's switch
  enabled` line at startup — if it's absent, no ping URL is configured. The ping is always over
  Tor, so a URL your Tor exit can't reach (e.g. a LAN-only self-hosted instance) will never land;
  unreachable-endpoint failures are logged at debug level only. A URL the endpoint *rejects* logs
  `Healthchecks ping rejected: HTTP <code>` once — grep the dashboard log for it before assuming
  the ping is landing.
- **Test it end to end.** Stop the stack (`./pithead down`) and wait for the period + grace to
  elapse — you should get the alert. Start it again and the check recovers. `./pithead test-alert`
  deliberately excludes Healthchecks because sending a ping would move the dead-man switch.
- **Too many false alarms.** Increase the **period** and/or **grace** on Healthchecks.io.

### Data loop stalled

The dashboard's data loop runs the mining guard, the healers and every alert. A poll counts as
completed only when it reaches its end without an error, after the healers have run. When none has
completed for 15 minutes, `/api/state` puts a **Data loop stalled** badge first in the header, with
the minutes since the last completed poll in its tooltip. Until the first poll completes, the time
counts from the dashboard's start. The age uses a monotonic clock, so a wall-clock correction
neither raises nor clears the badge.

Time the loop spends waiting for the host operation lock does not count. `apply`, restore and the
other `./pithead` commands that change containers hold that lock while they work, and the loop
waits up to 30 seconds for it before each container stop or start. A self-heal start queued to run
once the lock is free does not hold up the loop, so its wait is not left out. At most one hour of
lock wait since the last completed poll is left out. A lock that is never released, such as from a hung
`./pithead` command, does not raise the badge: each wait ends after 30 seconds and the poll still
completes. Look instead for `Container <name> <action> not sent: pithead lock still held after 30s.`
in the dashboard log: the dashboard logs it each time a container start or stop gives up its
30-second wait for the lock.
`backup` stops the dashboard with the rest of the stack, and an upgrade recreates it; either one
starts the count again.

`/api/state` waits up to two seconds for the dashboard's database lock before it builds the state,
and the rest of the dashboard keeps running during that wait. If the lock is still held after two
seconds, the dashboard page's own poll gets the last state built for the same query, with a
**Dashboard storage busy** badge whose tooltip gives that state's age, after the stall badge when
the loop is stalled. The dashboard keeps that state for the eight most recent queries. Every other
reader gets `503` with `Dashboard storage is busy.` and the stall badge, if any. That includes the
container healthcheck (`HEAD /api/state`), `./pithead status`, `doctor`, and a page query with no
saved state; the page shows itself as disconnected in that last case. So a database write that
never finishes still marks the container unhealthy.

On a dashboard behind its login, every page request first passes the login check, which waits for
the same lock without a limit. While the lock is held, the page therefore shows itself as
disconnected instead of the cached state.

The build reads the database several times, and a write can take the lock after the check and before
any of those reads. Other parts of the dashboard, the data loop among them, also read the database
without a limit. A write that never finishes can therefore still hold up the whole dashboard; the
container healthcheck and the Healthchecks.io ping then report it down.

The badge is not sent to Telegram, webhook or ntfy, and it does not change the Healthchecks.io ping.
If the badge stays, check `./pithead logs dashboard` for `Data Collection Error` lines and restart
the dashboard.

---

## Prometheus metrics

The dashboard exposes its live operational figures in Prometheus text format at `/metrics` —
hashrate averages, worker counts, PPLNS shares, luck and expected time-to-share, the trailing-1h
reject rate, node sync/health, XvB state, disk usage, and database health as gauges named
`pithead_*`, plus three counters: cumulative accepted shares (`pithead_shares_accepted_total`),
rejected shares (`pithead_shares_rejected_total`), and pool blocks found
(`pithead_pool_blocks_found_total`). `pithead_snapshot_age_seconds` reports how old the data
loop's snapshot is — alert on it growing past a few update intervals to catch a wedged loop
that would otherwise keep scraping as healthy. The reject-rate gauge is omitted while no shares
were submitted in the window (no shares is not 0% rejected). `pithead_node_sync_percent` has no
Monero sample while a remote node is refused because its address is not a private IP address: the
node is not read, so there is no percentage to report. The endpoint renders the same metrics
snapshot the dashboard UI uses; it is always on and needs no configuration. The
[host metrics](#host-metrics) below are the exception.

`/metrics` is served on the same routes as the dashboard itself: Caddy fronts it on the
dashboard port, and when a dashboard password is set (`dashboard.auth.password`, see
[Configuration](configuration.md)), the scrape needs the same credentials. A minimal
`scrape_configs` entry:

```yaml
scrape_configs:
  - job_name: pithead
    metrics_path: /metrics
    scheme: https
    tls_config:
      ca_file: pithead-dashboard-ca.crt   # see below
    basic_auth:                           # only when dashboard.auth.password is set
      username: admin
      password: <your dashboard password>
    static_configs:
      - targets: ["<host>"]
```

`<host>` must be a name or address the dashboard's certificate covers (`dashboard.host`). On a DIY
install, export the stack's root certificate for `ca_file` as described under
[Exposing the dashboard safely](configuration.md#exposing-the-dashboard-safely). The appliance serves its own self-signed
certificate: save it once from a network you trust, compare its fingerprint with the one your
browser shows for the dashboard, and point `ca_file` at that file:

```bash
openssl s_client -connect <host>:443 -servername <host> </dev/null | openssl x509 > pithead-dashboard-ca.crt
openssl x509 -in pithead-dashboard-ca.crt -noout -sha256 -fingerprint
```

### Host metrics

With `dashboard.mode` set to `api` or `both`, `/metrics` also describes the machine. The default
`dashboard` mode leaves these families out, and so does every request that comes from the stack's
own container network, which is where the onion service connects from.

| Family | Labels | Value |
|---|---|---|
| `pithead_host_cpu_used_percent` | | CPU busy between the last two data-loop readings. |
| `pithead_host_load1`, `_load5`, `_load15` | | Load averages. |
| `pithead_host_memory_total_bytes`, `_memory_available_bytes` | | `MemTotal` and `MemAvailable`. |
| `pithead_host_swap_total_bytes`, `_swap_used_bytes` | | Both zero on a host with no swap. |
| `pithead_host_filesystem_size_bytes`, `_filesystem_avail_bytes` | `mount` | `data` is the dashboard's data directory and `p2pool-stats` the P2Pool stats directory, the two the container can see. They are often the same filesystem, so do not add them up. |
| `pithead_host_temperature_celsius` | `sensor` | Sensor name; absent where the machine exposes none. |
| `pithead_host_network_receive_bytes_total`, `_network_transmit_bytes_total` | `interface` | Counters for physical network interfaces. Bridges, veth pairs, tunnels and loopback are left out. A MAC address inside an interface name is replaced by `x`. |
| `pithead_host_uptime_seconds` | | Host uptime. |
| `pithead_host_collector_up` | `collector` | 1 or 0 for `cpu`, `load`, `memory`, `swap`, `temperature`, `filesystem`, `network` and `uptime`. |

A family whose source cannot be read is left out, not reported as zero. CPU, load, memory, swap and
temperature come from the data loop's last reading and drop out once it is older than the greater of
60 seconds or three collection intervals; the others are read on each scrape. No label carries a
hostname, IP address, MAC address or serial number.

In Grafana, add the Prometheus server that runs the job above as a data source and chart, for example:

```promql
pithead_host_cpu_used_percent
100 * (1 - pithead_host_memory_available_bytes / pithead_host_memory_total_bytes)
100 * (1 - pithead_host_filesystem_avail_bytes{mount="data"} / pithead_host_filesystem_size_bytes{mount="data"})
rate(pithead_host_network_receive_bytes_total[5m])
```

The exposed values are current only — no history; the dashboard's own database keeps the
persisted series. Scraping over Tor from outside the LAN (e.g. via the
[onion service](configuration.md#remote-access-over-tor-onion-service)) is out of scope here;
scrape from the same network.

---

## See also

- [Configuration](configuration.md) — the full `config.json` reference.
- [Architecture](architecture.md) — the privacy model and the Tor routing this feature rides.
- [Operations & Maintenance](operations.md) — the `pithead` command reference, logs, and
  troubleshooting.
