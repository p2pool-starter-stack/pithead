# Mining Dashboard

The monitoring web UI and XvB switching engine for Pithead. It aggregates stats from the local
collectors, the XMRig proxy, and the Tari node, and serves a single-page dashboard (behind Caddy)
on `127.0.0.1:8000`.

The app refuses requests that do not carry Caddy's secret header. pithead generates
`DASHBOARD_PROXY_SECRET` into `.env` with the other generated secrets and passes it to the Caddy
and dashboard containers.
Caddy reads it from its environment (`{env.DASHBOARD_PROXY_SECRET}`, so the rendered Caddyfile and
Caddy's config never hold the value) and sends it as `X-Pithead-Proxy-Secret` on every request it
forwards, `forward_auth` checks included, with `Host` set to `127.0.0.1:8000`. The app answers 403
to a request without the header, with a wrong value, or with a `Host` other than `127.0.0.1:8000`
or `localhost:8000`. An empty or unset secret refuses every request. Only `GET /api/health` answers
without the header (it still checks `Host`).

Local callers send the header themselves: the container healthcheck (`healthcheck.sh`) sends
`HEAD /api/state` with the value from its own environment, so a 200 proves the server answers and
the state builds; `pithead status` and `doctor` read the value from `.env` and pass it to curl on
stdin (`--header @-`), never as an argument; doctor's "dashboard app answers" check uses
`/api/health`. pithead keeps the value across applies; to replace it, delete its line from `.env`
and run `apply`. The value also sits in the Caddy and dashboard container environments, which the
read-only Docker API on `127.0.0.1:12375` returns to anyone on the host, so the header does not keep
out a local process that queries that API (see `SECURITY.md`).

## Architecture

The server is a data API; the browser renders the UI. There is no server-side templating.

- `GET /` serves a tiny static HTML shell.
- `GET /api/state?range=…` returns the whole dashboard as JSON, the contract built by
  `views.build_state`. Computed domain values (effective hashrate, P2Pool/XvB averages, XvB tier
  qualification, shares-in-window, sync/down state) live in one typed place,
  `service/metrics.py` → `build_metrics() -> Metrics`. The view layer formats those into display
  strings and semantic tokens (`variant: "ok"`, `level: "high"`) and emits no HTML. The same
  `Metrics` is meant to back future consumers (Telegram #45, calculator #12) without re-deriving
  from the raw dict.
- `Metrics` fields whose values need a key: `monero_mode` is `Pruned` or `Full` for a local node and
  `Unknown` for a remote one; `tari_mining` is true while P2Pool's stats list a Tari merge-mining
  chain, whether or not the link to the Tari node is up. `monero_local` and `tari_local` say whether
  each node runs on this machine (#1040), because the operator cannot fix a remote node from here;
  `tari_local` is `None` when `tari.mode` is `off`. `xvb_registered_at` is the epoch second of the
  last successful XvB registration, 0 for never, and `xvb_registration_state` is empty,
  `registered`, `invalid` or `failing` (#263). `xvb_stale` is true when XvB is on and the last
  xmrvsbeast.com fetch is too old to trust (#311): the credited 1h and 24h figures are then frozen,
  so the UI marks them ⚠ and the XvB controller, which uses the same check, stops steering by them.
  `p2pool_30d` is the P2Pool-routed average over the 30 days that the Earnings — Expected vs Actual
  card covers (#808, #817), so a fleet that grew or shrank is compared with the hashrate it ran;
  history is kept for the same 30 days.
- Each `workers[]` row carries `mining`, the rig's own connection verdict (#4071):
  `{"state", "pool"}` with `state` one of `mining_here`, `local`, `on_backup`, `not_connected` or
  `unknown`. The stack's own built-in miner (`local_miner`) is `local` whenever its API answers,
  whatever pool string it reports, unless its `connection.uptime` is 0 or less, which is
  `not_connected` (the proxy rule below applies to it too). A failed probe of it is
  `api_unreachable`; once the proxy lists it offline and it is no longer probed, its row is `local`
  again and reads DOWN. For every other row the verdict is read from the `connection` block (`pool`
  as `host:port`, `uptime`) of the rig's summary feed, the shape rigforge's
  `tests/contract/v1/feed.json` pins. A live pool whose host
  is one of this host's names (`HOST_IP`, the detected host IPv4, a specific `STRATUM_BIND`, the
  host name and `<host name>.local`, so `pithead.local`, or loopback) is `mining_here` on
  `STRATUM_PORT` and `on_backup` on any other port. A pool at another IP address is `on_backup`
  once this host knows a non-loopback address of its own. A pool named by a host name the
  dashboard cannot match, or a pool string without a port, is `unknown`: it is never verified as
  foreign. `pool` carries the reported string. A rig with no live connection (`uptime` 0) is
  `not_connected`, and a rig that answers without a `connection` block is `unknown`. "Workers
  Alive" (`proxy_workers`), the total hashrate, the per-window totals and the "Mining paused
  here" header's backup-rig count use these verdicts: each counts only online rows that are not
  `on_backup` or `not_connected`. One miner API can answer for two worker rows, so an
  `on_backup` or `not_connected` verdict yields to the proxy: the row is `mining_here`, with
  `pool` `null`, when this pass's proxy poll answered and reports a positive connection count for
  it. Such a row counts its proxy rates everywhere, the live header included. When the proxy lists
  another row with the same API address, online or not and whether or not that row was probed (an
  offline row is probed only while its last probe answered), it also takes no telemetry, uptime or
  RigForge data from its probe and drops the RigForge report it held from earlier passes. Only the
  fleet power total (#5092, below) and a worker-upgrade request, which checks the rig's appliance
  flag and running version, still read that probe's report. A row that is alone on its API shows its
  own data. A row with no connection, a pass whose proxy poll failed (rows then come from the last
  answer, kept for up to 300 seconds) and an `unknown` verdict keep the probe's verdict.
  The rig's own hashrate is the `telemetry_h10`, `telemetry_h60`
  and `telemetry_h15` fields (H/s, `null` when not probed). The 10-minute total
  (`total_live_h15`, the proxy's 10-minute rate, else its 1-minute rate) uses only stratum-side
  figures; the `h15` and "15m" names are historical and mean 10 minutes. It feeds history, the
  XvB controller and tier, the low-hashrate and degradation checks, Telegram ("10m avg") and
  Prometheus (`pithead_hashrate_15m_hs`).
  The header "Total Hashrate (live)" is `Metrics.total_now` (#4590), recomputed every data-loop
  pass. Per counted row it takes the rig's own 10-second rate (`telemetry_live`), else the
  proxy's 1-minute rate (`h60`), else the 10-minute rate. `telemetry_live` is set only when a
  miner-kind probe (not a proxy-kind one) answered with a number, and, for a RigForge rig, only
  when its `generated_at` stamp is fresh; a stale, missing or unreadable stamp leaves it unset,
  so that rig counts its proxy rate. It also stays unset on a row whose `on_backup` or
  `not_connected` verdict yielded to the proxy. A rig that reports 0 H/s counts 0.
  A reading is one miner's rate, while the proxy keeps one row per worker name, so
  `service/live_total.py` counts each miner once. The proxy's open-connection count for the name
  (`proxy_connections`) decides what a row can count. With one connection it can count a reading.
  With several, the name covers several miners and the row counts its proxy rate, which is their
  sum. With none, the row is what a renamed, stopped or moved rig leaves behind: the proxy's last
  accepted share keeps it online for up to 300 seconds. It then counts only its 1-minute rate, and
  nothing while a connected row with the same `ip` counts a reading. When several connected rows
  reach the same miner API, the reading goes to the row whose 10-minute rate is closest to it; the
  1-minute rate holds about two shares per rig, too few to match on. In the first minutes after
  a proxy restart the 10-minute rates are still filling, so on a host with two miners and one API
  the reading can go to the wrong row. Each row in `/api/state` carries `telemetry_live`,
  `proxy_connections`, `proxy_h60` and `proxy_h15`, the inputs of this choice.
  Measured power is also counted once per miner API (#5092). When several rows hold a fresh RigForge
  watts reading from one probed address, `build_energy` gives it to a connected row, else an online
  row, else the first. It chooses among the rows still listed, so dropping an offline row does not
  drop the reading. The address travels inside the report, so a report kept over a failed probe stays
  grouped. It skips the other rows' measured watts and `workers.list[]` estimate and does not mark the fleet total
  incomplete for them. Every repeated row's 1-minute rate counts towards H/s per watt: the proxy
  moves the 1-minute rate from the old name to the new one over a minute after
  a rename, so the rows together hold the rig's rate. Every row keeps its RigForge data in the
  Workers table, except a row that yielded to the proxy on a shared API (above). One API reached
  through two different host strings is counted as two.
  "Shares in window" and luck count P2Pool shares that the dashboard recorded (#4592); luck is
  shares in window divided by `p2pool_1h x pplns_window x block_time / sidechain difficulty`,
  times 100. New shares are the increase of P2Pool's cumulative `shares_found` counter between
  polls; the first poll and a counter that went backwards only set a new starting point. Shares are
  keyed by timestamp, so a batch is stored one whole millisecond apart, ending at the last share's
  time (#5139). After a
  restart P2Pool first mines a private bootstrap chain from sidechain height 0 at a difficulty from
  100000 up, and counts those shares although they never reach the real sidechain. A batch is
  therefore not recorded, and leaves no row in the `shares` table, while the reported sidechain
  height is below the PPLNS window, nor in the first poll after that, which can still count
  bootstrap shares; a real share found in that one poll is not recorded either. As a second check,
  a batch is not recorded when its sidechain difficulty is below a tenth of the median difficulty
  of this sidechain's shares recorded in the last 24 hours. The median is weighted by difficulty:
  low-difficulty rows left by an older version lower it only once their difficulties add up to as
  much as the real rows'. The baseline is per sidechain (Main, Mini or Nano, detected from peer
  ports and kept in `kv_store` as `share_baseline_chain` and `share_baseline_since`, so it
  survives a restart): after a change of sidechain, only shares recorded since the change count.
  With no baseline rows the share is recorded. A share whose difficulty is not a positive number
  is recorded with difficulty 0, and stored rows whose difficulty is not a number are ignored.
  A database written before this rule stores no sidechain, so its baseline starts with every row
  of the last 24 hours: after a sidechain switch less than 24 hours before that upgrade, shares on
  the new sidechain stay unrecorded until the old rows age out of the 24 hours.
  Own PPLNS weight is the sum of the recorded share difficulties in the window. The header strip
  shows "Raffle Eligible" and "XvB Tier" only while XvB is on; a payload without `xvb_calc` counts
  as off. "Raffle Eligible" reads Yes only in a donor tier while this node holds a PPLNS share.
  The Workers table (#4072) renders the verdict in each row as "on backup pool: <pool>", "not
  connected to this Pithead" or "mining location unknown", adds no note for a `local` row (the
  built-in miner's own "this machine" badge is its label), never lists a rig mining elsewhere as
  alive, and explains a `DOWN` row that still has telemetry as "telemetry only — not this
  Pithead" (or "no live connection here" when only the proxy's decaying rate remains). The 1m and 10m columns (`h60`/`h15`, with `h60_str`/`h15_str` and a `h60_title`/`h15_title`
  tooltip naming source and window) pick one figure per window server-side (#4591). The rig's
  own figure fills a cell only for an online rig whose verdict is `mining_here` or `local`: 1m is the rig's
  60 s rate, else the proxy 1m when above 0; 10m is the proxy 10m when above 0, else the rig's 15m
  rate (labelled 15m in the tooltip). With no usable reading the cell is `—` (`null`) with a
  tooltip, so 0.00 H/s appears only when the rig itself reports 0. A rig mining elsewhere keeps
  its note, and its own rate appears only in the tooltip. A proxy client with no rig name (`-` or empty) is a row named `unnamed proxy worker
  (<address>)` with `unnamed: true`, shown with its address and proxy hashrate and without a
  Worker Inspect link.
- The client (`static/dashboard.js` + `components.mjs`) is a small Preact app, rendered with `htm`
  tagged templates (no JSX, no build step). It polls `/api/state` every 30s and renders
  declaratively, so the chart instance, table sort, selected range, and the simple/advanced view
  all survive each refresh. UI state lives on the client; data lives on the server. The My P2Pool
  Node Stats, Global P2Pool Stats and XMR Network cards show the figures an operator checks first and
  keep the rest behind "Show all (N)" (`MoreStats`).

Everything is served from `/static`: the vendored Preact, htm and Chart.js (`static/vendor/`), plus
the app modules and `dashboard.css`. Nothing is inlined and the libraries are eval-free, so the
page runs under a strict Content-Security-Policy with no `'unsafe-inline'`/`'unsafe-eval'`.

Testing: the Python API, where the logic and formatting live, is unit-tested. The client-side
tests run under Node's built-in runner (`node --test dashboard/tests/frontend/`) — no
`package.json`/`node_modules`/build step, so the repo stays Node-free. They cover the pure logic
(`logic.test.mjs`: worker sort, tooltip formatting, hero-KPI selection), the chart helpers
(`chart.test.mjs`: `withAlpha`, `padYAxis`), the topology geometry (`topology.test.mjs`),
component rendering (`components.test.mjs`: every card driven through `App` against a real
`build_state()` fixture, via a DOM-free vnode walker), and the entry point
(`dashboard.test.mjs`: `initDashboard()` takes its browser seams — DOM, storage, fetch, history,
timer, render — as parameters with real defaults, so the poll loop, its hang-abort, and the
preference wiring run against fakes). The DOM-bound wiring (Chart.js canvas, the SVG topology
component) needs a browser and is left to a manual smoke test.

## Layout

```
mining_dashboard/
├── main.py            # entry point: build_app() wires everything; `python -m mining_dashboard.main`
├── config/            # configuration from environment variables
├── client/            # external service clients (xmrig, xmrig-proxy, xvb, tari gRPC, monerod RPC, docker control)
├── collector/         # local stats collectors (pools, system, docker logs)
├── service/           # algo_service (XvB switching), data_service (the aggregation poll loop),
│                      #   data_helpers (the pure parsers/aggregators behind that loop, plus
│                      #   WorkerLifecycle), storage_service (SQLite),
│                      #   metrics (typed computed domain values consumed by the view layer)
├── sim/               # donation_model (the XvB donation simulator; property-tested, #284)
├── web/               # server.py (transport: / shell + /api/state + middleware),
│                      #   views.py (build_state: the JSON state object), charts.py (the chart
│                      #   window/range hub views.py re-exports), xvb_views.py (XvB, earnings
│                      #   and top-bar badges), paused_badge.py (the "Mining paused here" line),
│                      #   infra_views.py (host, rig, energy, proxy,
│                      #   Tari and sync sections; logs as "WebViews" like views.py),
│                      #   worker_windows.py (Workers 1m/10m cells), series_views.py (share health, blocks,
│                      #   payouts, disk growth, XvB history, hashrate and cadence),
│                      #   templates/index.html (static shell),
│                      #   static/ (Preact app + dashboard.css + vendored libs)
└── helper/            # formatting utilities
```

It is an installable package (`pyproject.toml`): all internal imports are absolute
(`mining_dashboard.*`), and it runs as a module, with no `PYTHONPATH` gymnastics.

## Development

```bash
# from dashboard/ — uv creates .venv and installs from the hashed uv.lock (Python 3.11+)
uv sync --locked --extra test
```

Requests keeps its SOCKS support. The dependency metadata requires urllib3 2.8.1 or
newer for HTTPS proxy TLS isolation and bounded chunk-size parsing; `uv.lock` pins
the installed version. Regenerate the lock when changing dependency requirements.

## Tests

```bash
pytest                                   # quick run
pytest --cov=mining_dashboard --cov-report=term-missing --cov-fail-under=80

# client-side tests (needs only Node >= 18, no install):
node --test tests/frontend/
```

Or from the repo root: `make test-dashboard`. The same Python suite runs in the Docker test stage:

```bash
docker build --target test ./dashboard
```

Tests are hermetic: no network, no containers, no real database (an in-memory SQLite is used via
the `state_manager` fixture and the auto-applied DB-isolation fixture in `tests/conftest.py`).

Two coverage ratchets back the suite: a total floor (`--cov-fail-under=80`) and a patch gate
(`make test-patch-coverage` → `diff-cover` ≥ 90% on changed lines, #286). The money/numeric logic
(earnings, the XvB controller, the donation simulator) also has property-based tests (`hypothesis`, #284)
asserting invariants — non-negativity, conservation, monotonicity, clamp bounds — across a
wide input range, the class of bug example tests miss (cf. the #70 overshoot).

Typing roadmap (deferred): the app is lightly annotated today, so a static type-checker gate is
premature (and `ty` is still pre-1.0). The on-ramp — turning on ruff's `ANN` ruleset as a
non-blocking annotation ratchet, then adopting `ty`/`pyright` once coverage is meaningful and `ty`
reaches 1.0 — is a post-1.0 follow-up (#284), not a v1.1 blocker.

## Image

The `Dockerfile` is multi-stage:

- `base`: uv (digest-pinned) + system deps + lock/metadata + source.
- `test`: `uv sync --locked --extra test` then `pytest --cov-fail-under=80` (build with `--target test`).
- `production`: `uv sync --locked` (runtime deps only) + entrypoint (the default `docker compose build` target).
