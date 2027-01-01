# Integration Testing

This suite validates Pithead end-to-end against a real Ubuntu server running full Monero and
full Tari nodes. It is the runtime/integration half of testing and the blocking pre-release
gate described in [Releasing](releasing.md) (issue
[#54](https://github.com/p2pool-starter-stack/pithead/issues/54)).

The other suites are client-side and never touch a daemon: the `pithead` shell tests stub out
`docker`/`sudo`, the compose test only checks `docker compose config` interpolation, and the
dashboard pytest mocks its clients. They prove the code is correct. They can't prove that a
real `apply → sync-gate → mine → status` flow works on a real host. This suite proves that.

> This live matrix is tier 4 of a four-tier plan. The runtime situations a healthy box can't
> show (cold sync, node-down, unhealthy containers, XvB tiers) are simulated more cheaply at
> lower tiers: unit tests, a client contract test against controllable fakes
> ([`tests/integration/fakes/`](../../tests/integration/fakes/)), and a fake-daemon docker
> mini-stack ([`tests/integration/mini-stack/`](../../tests/integration/mini-stack/)). See
> [Testing Strategy](testing-strategy.md) for the full picture and scenario catalog.

The suite lives under [`tests/integration/`](../../tests/integration/):

| File | Role |
|---|---|
| `run.sh` | Entry point. Connects to the box (SSH or `--local`), iterates the config matrix, asserts, captures artifacts, restores. |
| `scenarios.sh` | The declarative config matrix. Adding a case is a one-line data edit. |
| `lib.sh` | Shared helpers: target I/O (SSH/local), assertions, readiness waiters, config rendering, secret redaction. |
| `selftest/` | Harness logic and bounded local fixtures, run by `make test-integration-selftest` in CI on every PR. The abort-trap controls signal a process group after its foreground child reports READY, keeping the victim alive until the signal. Missing readiness fails the trial and kills and reaps the group. |

---

## How it works

The suite assumes the box is already deployed and synced with miners connected. A dedicated test
server syncs the full Monero and Tari nodes once and reuses them, so each scenario runs in minutes
instead of waiting days for a chain sync.

Given that, the harness moves between matrix scenarios with non-interactive `pithead apply -y`,
which:

- recreates only the containers whose resolved config changed,
- reuses the synced chain data dirs (it never re-syncs, never re-provisions Tor), and
- preserves secrets (`PROXY_AUTH_TOKEN`, onion addresses).

For each scenario it renders `config.json` from the saved baseline. Remote Monero overrides
clear `monero.view_key` unless the scenario carries `payout_confirm=env` (`remote-main-payout-confirm`, #2866); remote Tari overrides clear `tari.view_key` and `tari.spend_public_key`.
These local-only payout inputs stay intact for the other currency. Wallet addresses, scan
heights and data directories are preserved. It applies the config, then waits on real readiness signals
(container health, `pithead status`, dashboard sync %, miner-released) with timeouts. Never a
fixed `sleep`. Mining readiness waits for every expected proxy worker and non-zero stratum
hashes before taking the assertion snapshot. Pool readiness uses the configured sidechain, defaulting to mini when
`p2pool.pool` is omitted. It then runs the assertion battery below. All reads happen on the box
(`pithead status`/`doctor` and `curl http://127.0.0.1:8000/api/state`), so SSH and `--local`
behave identically and never depend on resolving the box's dashboard hostname.
The commands `rx` and `on_bench` send define a `curl` wrapper first: a request to
`http://127.0.0.1:8000/` gets the `X-Pithead-Proxy-Secret` header the running dashboard container
expects (read with `docker exec dashboard printenv`), passed to curl through a process substitution
(`--header @<(...)`), so the value never reaches argv and stdin stays free for a request body. Every
other URL goes to curl unchanged. A command that runs its own shell (`bash -s`, a script) defines the wrapper
itself or reads the value from `.env`.

The e2e deploy, preflight and restore sync waits require `done/done` from a live dashboard
snapshot. They compare `pithead_snapshot_age_seconds` with the current container uptime before
reading sync state, then recheck container identity and start time. Restored snapshots, missing
freshness data and a dashboard restart cannot satisfy the wait. Metrics reads are capped at
64 KiB and state reads at 1 MiB; duplicate readings and unknown sync states are refused.
The existing timeout still applies.

Before the first scenario it snapshots the box's original `config.json` and a fingerprint of
its secrets. After the run it first finishes a hardening restoration that failed (see
`--hardening`). An image gate then returns the exact old release and its quiesced writable
state; any other run rolls back to the safety backup when something failed, then restores the
original config, including both currencies' payout
inputs, and re-applies (unless `--keep`). It waits for health and verifies the config and
secret fingerprint match the baseline. The safety archive is removed only after that
restore is verified.

### Safety model

The test box holds real synced nodes and real keys. Treat it as production-sensitive.

- Never replaces or deletes canonical chains during the ordinary matrix. The real daemons keep
  their canonical read/write mounts and may advance them normally. The destructive `monero.prune`
  axis (a pruned vs. full DB are different on disk) is only exercised against a separate
  synced data dir you pass with `--pruned-data-dir` / `--full-data-dir`. Without it the case
  is reported `SKIPPED`, never run against the canonical DB.
- No silent coverage drops. Any scenario whose prerequisite is missing (an alt data dir, a
  remote endpoint) is logged as `SKIPPED` with the reason. It never quietly disappears.
- Secrets hygiene. Secret-preservation is checked by hashing on the box (`sha256sum`) and
  comparing the hash, so the plaintext never crosses the wire. Captured artifacts pass through
  the shared redactor. Assertion failure details use its onion-shape rule and the harness-password
  scrubber before they are written to the harness log. This covers both sides of a failed comparison
  even after uninstall/setup removes or changes an identity, while preserving already-scrubbed
  compound diagnostics. Comparisons, failure counts and assertion names remain unchanged.
  **What the artifact redactor covers is narrower than "artifacts are redacted" suggests**, and the
  gap is worth knowing before you trust a bundle. It reaches: a `KEY=value`
  line and a JSON `"key": "value"` whose key ends in one of a SINGLE shared list of secret words —
  `password`, `token`, `key`, `username`, `wallet`, `ping_url` and the rest — the JSON side matched
  without regard to case, so `apiKey` and `PASSWORD` are reached alongside `api_key`, the
  `KEY=value` side uppercase-only because `.env` is generated uppercase throughout; a credential
  given as a flag value; a v3 onion; any opaque run of 90 or more characters (and a sha512 with
  them); the token after `--wallet` and the one after `--merge-mine`'s URI, by POSITION; and a
  globally-routable IP address, by SCOPE. The IP rule protects the reserved ranges by mangling one
  dot to a `\x01` sentinel and restoring it at the end, and it neutralises any sentinel already in
  the input before doing so ([#1613](https://github.com/p2pool-starter-stack/pithead/issues/1613)):
  without that step the closing restore ran after every rule, so a `\x01` sitting inside what would
  otherwise be a public quad came out as a dotted, routable address that no rule had inspected.
  What it keeps is exactly the set `is_public_ip` calls non-public — loopback, RFC1918, link-local
  and shared address space (CGNAT) — because an artifact whose
  port map and container addresses have been stripped cannot be triaged, and because holding the two
  lists identical is what makes the coverage argument checkable rather than anecdotal.
  [#1582](https://github.com/p2pool-starter-stack/pithead/issues/1582) closed the flag-value and
  address-shape gaps; [#1587](https://github.com/p2pool-starter-stack/pithead/issues/1587) added
  the JSON one; [#1596](https://github.com/p2pool-starter-stack/pithead/issues/1596) added the
  positional one; [#1609](https://github.com/p2pool-starter-stack/pithead/issues/1609) added the
  IP one, after an audit found `pithead doctor` writing the host's own public address into
  `doctor.txt`; and [#1611](https://github.com/p2pool-starter-stack/pithead/issues/1611) put the
  `KEY=value` rule onto the JSON rule's vocabulary. Those two had DRIFTED, which is a sharper
  failure than a missing spelling: the same field carrying the same value was classified two ways
  depending only on the syntax it arrived in, so a wallet address below the length bar was
  redacted in `config.json` and survived verbatim in `env.redacted.txt`. Keying one rule on the
  other's list leaves one list to extend rather than two to drift apart, and the self-test asserts
  mechanically that they still agree. **The length rule never covered wallet addresses as widely as it read**: a
  positional argument has no name to key on, so that rule was the ONLY one reaching the Tari
  address, and of the three Tari forms this repo accepts it reached only the base58 one — by a
  single character.
  Lowering the bound is not available: it starts matching ordinary log tokens well before it
  reaches the 48-character form, and no bound reaches the emoji form at all.
  **The JSON rule is keyed on the field NAME, not the value, and that is forced**:
  a view key and a container digest are both 64 hex characters, so nothing in the value separates
  them. **The name list is open, and three fields are out of the FILTER's reach** — `notifications.ntfy.url`
  is a capability URL whose key is the bare word `url`, which only its nesting separates from the
  public `xvb.url`, and a line-wise filter cannot see nesting. `notifications.webhooks[]` is the
  same kind of URL one shape over: the rule needs the key's colon to be followed by the value's own
  quote, and a JSON list puts a bracket in between. The list shape alone is enough to defeat it —
  `webhook_urls` sits in the redactor's vocabulary, and a value written as `["…"]` under that very
  key still comes through raw. `xvb.standby.source` is the third, and it is a plain name gap: the
  masked-config pass treats it as a secret, and no suffix in either vocabulary carries the bare
  word `source`. That is a limit of the filter, not
  of the bundle: since [#1630](https://github.com/p2pool-starter-stack/pithead/issues/1630) the
  `config.json` artifact is masked BY PATH before it reaches the filter (*Artifacts & triage*
  below), so the topic does not survive a capture. The self-test states the filter's gap rather
  than hiding it, and deliberately does not assert a redaction the filter cannot deliver. **Two further JSON shapes are stated rather than closed**
  ([#1590](https://github.com/p2pool-starter-stack/pithead/issues/1590)): a JSON payload logged as
  an escaped string inside another field (`"msg":"{\"password\":\"…\"}"`), and a secret whose
  value is not a string (`"api_token":12345678`). Both were measured absent from every artifact
  the harness captures — the container logs contribute JSON from one service only, Caddy, and not
  one of its keys is secret-named in any case — and the one-character fix for the second replaces
  the value's trailing delimiter along with the value, so it corrupts the JSON it is meant to
  protect. The self-test pins both at today's behaviour, so a row fails if either shape arrives.
- Continue-on-error. A failing assertion doesn't abort the run. The whole matrix is collected
  and summarized, with per-scenario artifacts for the failures. A failed pre-run safety backup
  stops before candidate deployment and leaves its complete redacted, control-free output in the harness log;
  the failure row also names the exit status and its last 20 lines. The wrapper emits a
  [version 1 backup-window result](backup-window-results.md) before restoration, separating the
  backup command's original exit from archive validation, Tor restart observations and later
  wallet/candidate failures. Its result and sanitized diagnostics use a fresh caller-side directory;
  they do not depend on the candidate creating its results directory.

---

## Provisioning the test box

A one-time setup. Target the Ubuntu LTS releases the stack supports (22.04 / 24.04).

1. Install and deploy Pithead normally (see [Getting Started](../getting-started.md)) and let it
   fully sync. You want the box in steady state: all containers healthy, Monero + Tari synced,
   and at least one miner (ideally two) connected and submitting shares.
2. Reusable synced data. The synced `monero.data_dir` and `tari.data_dir` are reused across
   every scenario. The same synced full monerod is also what the `remote` scenario points at as
   an external node (see `--remote-monero-host`).
3. Tools on the box: `jq`, `curl`, `docker` (with compose v2), and `sha256sum`. The first three
   are already Pithead prerequisites; `sha256sum` ships with coreutils. The machine running
   `tests/integration/e2e.sh` also needs `python3` to sanitize safety-backup output and emit its structured result.
4. Access. Key-based SSH from wherever you run the suite, or run it on the box with `--local`.
   If Docker needs root there, use `--pithead "sudo ./pithead"`.
5. Optional: a second synced data dir for the opposite prune mode if you want to cover both
   pruned and full in one run. See the prune axis above.
6. Cross-version upgrade: leave the old signed release running at `--dir`. Supply an independently
   prepared private `pithead.tar.gz` and detached signature without a public release or `latest` tag,
   and keep the trusted `cosign.pub` outside that candidate. The signed archive must contain
   `pithead/PITHEAD_COMMIT` with the exact 40-hex candidate commit. `make_bundle` writes that anchor;
   the appliance gate's [`image-upgrade-bundle.sh`](../../tests/os/image-upgrade-bundle.sh) reuses
   its release file list, resolves and digest-pins the candidate image references, and signs the
   result with the phase's test key. The normal release path builds and signs the same artifact
   shape before its confirmation prompt and before any tag, push, or GitHub release. At that point
   the promoted images carry their real
   `org.opencontainers.image.revision`, the bundle is digest-pinned, and nothing has shipped. The harness snapshots all three inputs,
   rejects unsafe archive members, authenticates the whole digest-pinned Compose manifest through
   the signed bundle, and additionally verifies every Pithead-built image selected by the active
   service profile against the external key and exact OCI revision before staging a byte. Third-party images are
   digest-pinned by the authenticated manifest; they are not claimed as Pithead-signed. The harness
   captures the old release files and derived-host fingerprint, stops the stack, and takes private
   snapshots of the enumerated persistent mounts before staging. Every bind mount (the chain and
   data dirs, and the version dir's own `data/` subdirectories) is cloned beside its source with
   `cp --reflink=always`; on a filesystem that cannot do a CoW clone the gate refuses before
   staging and never starts a full copy of a chain with the stack stopped. Only named volumes (the
   small wallet databases and Caddy's data, which a container engine keeps on its own root whatever
   the stack directory — #2057) are copied with `cp --reflink=auto`. It restores those
   snapshots, old files, rendered state, image refs, and revisions afterward. This deliberately
   rewinds the reserved bench to the quiesced pre-run point; do not use it on production or
   reward-bearing state. Use
   `--safety-backup`. Every bind source and its parent directory, the install dir included, must be
   on one reflink-capable filesystem; the target account must
   have passwordless sudo for the snapshot/restore, firewall inspection, and owner-only Tor-key
   fingerprint reads. The workflow's destructive command runs as a bounded systemd transient service;
   a runner heartbeat stops a cancelled payload and waits for its EXIT rollback. Systemd and passwordless `systemd-run` are hard
   release-runner prerequisites.
7. XvB route smoke: start from `xvb.enabled=true`, with XvB reachable through Tor, at least one miner actively hashing, and a recent
   share still inside the PPLNS window. The smoke uses the real donor-tier controller decision;
   it does not inject a raffle result.

> NOTE: Keep the box least-privilege and network-isolated; it holds real keys. This is a bench-ci
> tier-4 gate, not something to run on GitHub-hosted CI.

---

## Running it

```bash
# Non-destructive health check first (recommended): no config changes, no apply
tests/integration/run.sh --host miner@10.0.0.5 --dir pithead --check

# Whole matrix over SSH
make test-integration ARGS="--host miner@10.0.0.5 --dir pithead"

# …or directly
tests/integration/run.sh --host miner@10.0.0.5 --dir pithead

# On the box itself, plus the lifecycle + node-down failover phase
tests/integration/run.sh --local --dir /home/miner/pithead --lifecycle

# A single scenario (see --list for names)
tests/integration/run.sh --host miner@10.0.0.5 --scenario remote-main-secure-tari \
    --remote-monero-host 10.0.0.6 --remote-monero-rpc-port 28081 \
    --remote-monero-zmq-port 28083 --remote-tari-host tari.example

# Cover the OPPOSITE prune mode. The box mines one mode against its live chain; the other is
# skipped unless you supply a chain for it (it's otherwise covered by the fake mini-stack). A
# pruned box supplies a full chain; a full box supplies a pruned one (build one with
# tests/integration/tools/build-pruned-chain.sh). See docs/dev/release-server.md → prune-axis recipe.
tests/integration/run.sh --host miner@10.0.0.5 --full-data-dir /srv/monero-full

# One combined heavy gate: --dir is the running old release; the candidate stays separate.
tests/integration/run.sh --local --dir /srv/pithead/current --workers 2 --safety-backup \
    --image-upgrade <old-40-hex-sha> <new-40-hex-sha> \
    --candidate-bundle /srv/candidates/pithead.tar.gz /srv/candidates/pithead.tar.gz.sig \
      /etc/pithead-release/cosign.pub --lifecycle --xvb-routing-smoke

# Repeatable focused XvB smoke — the mode combination the deleted `release-gate.yml` ran.
tests/integration/run.sh --local --dir /srv/pithead/current --workers 2 --safety-backup \
    --scenario local-pruned-main-secure-tari --xvb-routing-smoke
```

Useful flags (full list in `run.sh --help`):

| Flag | Purpose |
|---|---|
| `--host <user@host>` / `--local` | Drive the box over SSH, or a stack on this machine. |
| `--dir <path>` | The Pithead stack directory on the box, relative to the SSH login dir or absolute (default `pithead`). Avoid a literal `~`; your local shell expands it before the box sees it. |
| `--pithead <cmd>` | How to invoke pithead there (e.g. `"sudo ./pithead"`). |
| `--check` | Non-destructive: assert the box's current live state only. No config change, apply, or restore. LAN guard namespace probes, rule flushes, boot-failure injection and node restarts run only in deploying scenarios. It runs #274's sustained IPv4 TCP observation for active bridge apps and #206's XvB Tor configuration assertion. With XvB off, both this check and deploying scenarios observe 95 seconds of dashboard logs after at least 60 seconds of uptime: no early P2Pool dwell exit and at most one P2POOL switch. The shipped dwell must exceed the observation window. An unstarted algorithm or rejected workers skip by design; unreadable probes or a dashboard restart fail. It also runs `pithead doctor`, `/metrics` through Caddy, and share-health checks. The host-network dashboard is not process-attributed and UDP is not captured; the focused smoke separately proves the candidate client with a kernel-isolated wallet-bearing real fetch. This does not prove the already-running dashboard process cannot bypass its configured proxy. The egress observation is a counted by-design skip during explicit clearnet initial sync; XvB wiring is a counted by-design skip when XvB is disabled. `/metrics` through Caddy needs `IT_DASHBOARD_PASSWORD` (env; never a flag — the box's real dashboard login plaintext, only the bcrypt hash of which the box itself can produce) when the box has a dashboard login set; without it the leg is a counted `missing` skip ([#2058](https://github.com/p2pool-starter-stack/pithead/issues/2058)). This is a bench operator input, not a dev-checkout default: on the bench-ci-run boxes it is supplied via the runner's own per-tier knob, `[tiers."pithead/tier4-e2e"] env = { IT_DASHBOARD_PASSWORD = "…" }` in bench-ci's config, the same mechanism RigForge's `tier4-e2e` already uses for `stratum_pass`/`dash_auth` — never through this repo or a request body. |
| `--readiness` | Non-destructive: assess whether the box is fit to be a release/validation server (Monero caught up within 240 s, Tari dashboard sync `done` within 240 s, `pithead status` healthy within 240 s, snapshot-capable FS, disk headroom, secrets owner-only, dashboard localhost-only). A Tari-only timeout tells bench-ci to restore and retry as an environment wait. See [Release Server](release-server.md). |
| `--scenario <name>` | Run just one scenario. |
| `--workers <n>` | Miners expected online while mining (default `2`). |
| `--no-mining-asserts` | Skip mining assertions — workers online ≥ `--workers`, stratum total hashes > 0 and cold-cache mining recovery — and the entire Tor clearnet probe fault, which requires a live mining witness. Each skip is logged; the Tor fault is classified `by-design` before any live probe or mutation. Other assertions stay binding. Use this for a box with no miner connected. `e2e.sh --no-miner` passes this automatically ([#905](https://github.com/p2pool-starter-stack/pithead/issues/905)). |
| `--remote-monero-host <h>` | Private IP address of the external Monero node used by the `remote` scenario; Pithead refuses a host name there. Pair it with `--remote-monero-rpc-port` or `--remote-monero-zmq-port` when the node does not use ports 18081 and 18083. `e2e.sh` accepts the same flags and carries them through its read-only pregate and detached harness run. |
| `--remote-tari-host <h>` | Bare host or IPv4 address for the external Tari node used by the `tari.mode=remote` scenario ([#103](https://github.com/p2pool-starter-stack/pithead/issues/103)). Pithead renders `tari.remote.grpc_port` separately; `e2e.sh` accepts and forwards the host. |
| `--pruned-data-dir` / `--full-data-dir` | Synced alt DB to enable the opposite prune mode. |
| `--lifecycle` | Also run the lifecycle phase (restart, setup/up/apply connection announcements including an unchanged apply, bounded worker return after a changed proxy start time (fresh proxy worker-list readings through a quoted Python argument in local and SSH modes: 480 seconds for reconnection, then 600 seconds for an accepted share per worker; cached dashboard counts do not qualify; no pre-step online worker or `SKIP_MINING_ASSERTS=1` produces a counted by-design skip for the mining comparison while the lifecycle command still runs; config-reset saves the pre-reset worker set before dispatch, preserving it if the reboot disconnects SSH and across the stopped restore/up span in both ordinary encrypted recovery and the wizard-startup restore fixture; private worker-set state uses `TMPDIR`, optional `RUNNER_TEMP`, or the platform temporary directory outside published results and is removed when the phase returns; unreadable preconditions and failed reconnect/share bounds retain bounded proxy/network, endpoint and host-miner unit diagnostics in that private directory, redact and emit them when the phase returns so command-output redirects cannot hide them, then remove the directory; tokens and full container environments are excluded), apply secret-preservation, backup→restore, which must keep every wallet, proxy, dashboard, RPC, and onion secret category exact (the onion key reads need passwordless sudo), then uninstall→setup). Before the Tari trial, the independent dashboard restore probe builds a separate candidate-schema configuration from supported baseline keys, preserving every wallet/payout field and saving the original baseline unchanged. Missing keys stay absent, using runtime defaults rather than inserting illustrative reference values. It takes a new backup, changes the energy cost, runs down → restore → up, and requires both dashboard APIs to return the archived value before any cleanup apply or restart. The retained probe output includes guest stderr and fixed failure-stage labels. Cleanup restores the original bytes and waits up to 240 seconds for consecutive healthy status reads; unverified cleanup retains its private recovery copy. Lifecycle verifies the original configuration hash, secret fingerprints and Tari mode even if the probe fails. The newer-backup refusal guard is unchanged. Same-box restore must preserve the prior sync-gate marker state (absent or durable Tari-only policy) and leave P2Pool running; introduced, changed or unreadable marker state fails. The Tari off→local trial requires proxy continuity, advancing proxy hash counts across the Tari-enable window regardless of Tari state (at least 120 seconds, with no 120-second hash stall), and later merge-mining templates; it retains the exact numeric diagnostic baseline as `height_before` in `tari-enable/snapshots.log` before changing Tari mode, alongside the separately observed snapshots, on pass and failure. It retains allowlisted per-poll observation timestamps, worker/hash counts, sync progress, template state and the P2Pool merge-mining stats receipt's write time, channel state and height in `tari-enable/samples.jsonl`. The receipt fields come from one bounded read and `fstat` of the same descriptor. A template assertion failure keeps its row name and reports the last observed sync state (required `done`), connection (required `true`), synced Tari height (required to be a positive integer), stats receipt write time (required at or after the retained pre-apply enable threshold), receipt channel state (required `READY`), receipt height (required to match the API template height) and template height (required above the synced height); an unreadable value is explicit. The announcement probe confirms the supported setup rerun through a terminal with `tests/integration/tools/connection-setup-pty.py`, answers each prompt when it appears, skips host tuning, and declines startup; it compares credentials on the target and retains only assertion results, the exit code, and fixed failure-stage labels in `connection-announcements.log`; raw CLI output and credentials are not retained. The confirmed dashboard data-dir carry saves redacted apply output to `dashboard-carry.apply.log`. Restore command, health, unreadable verification input, or failed restored pool/secrets assertion prevents later fault injection, which the summary then lists under "did NOT run"; peer-timing pool warnings remain non-fatal. |
| `--fault-injection` | Also break monerod (stop / SIGSTOP / remove) and assert `status`' down/unhealthy/missing verdicts and the failover→recovery cycle, plus a dashboard DB-write fault (data dir made read-only → `/api/state` reports `db_healthy:false` → write access restored, [#202](https://github.com/p2pool-starter-stack/pithead/issues/202)). The ENOSPC leg uses a run-specific tmpfs and one target-side exit/signal cleanup; dashboard recovery requires ownership-checked removal and verification of the original filesystem. Failed cleanup stops the phase. Destructive-then-restored; SSH or local; slow. Select `--fault-injection-ssh` through `e2e.sh --harness-arg` to exercise the phase's `rx()` SSH branch against the reserved bench's own alias. Direct `run.sh` callers must also provide `--fault-ssh-dest`. The configured `IT_SCRATCH_DIR` and matching `TMPDIR` are exported into each `rx()` SSH shell. This proves the extra shell layer and quoting, not a second machine's network; [#2000](https://github.com/p2pool-starter-stack/pithead/issues/2000) tracks the recorded live proof. |
| `--hardening` | Require `tor`, `monerod`, `p2pool`, `tari`, `xmrig-proxy` and `dashboard` to reject a write to their root filesystem with `Read-only file system`; a permission error does not pass, because the containers run as non-root ([#377](https://github.com/p2pool-starter-stack/pithead/issues/377)). Provision a temporary client-authorized dashboard onion alongside the host control spool. Independent Tor clients must reach it with fresh credentials from `pithead onion-client-key`, fail without credentials between successful authorized probes, and reach it again after a Tor restart. Recovery and keyless refusal require a reachable authorized baseline; live Tor connectivity failures leave recovery unasserted, while credential and probe errors fail. A failed post-restart probe reports a fixed stage label and numeric exit status, preserving the failure without exposing the onion address, credentials or raw client output. Exercise the host control spool through its systemd path unit. The wallet preview candidate clears the baseline view key so address/key validation does not reject it before the confirmation gate. The candidate is never applied. A wallet change must preview with typed confirmation required; a commit carrying the correct payout suffix but no `APPLY` must be refused by the host, leaving `config.json` and `.env` unchanged. With the temporary authenticated dashboard, three real wrong-password requests must remain in `/api/access` after authenticated padding moves them beyond 256 KiB, then after native Caddy rotation into a compressed generation. The assertion changes no rotation settings and never rewrites or truncates the security logs; padding and requests are bounded. Restores the captured phase-entry configuration, complete environment file and dashboard onion identity or its original absence. Every restoration attempt also removes this checkout's test-owned control units, even if an earlier step fails; Teardown uses the target CLI's unit-directory selection. Each present unit must identify this checkout or its configured control spool; foreign or unparseable units remain untouched. Teardown assumes the reserved test host has no concurrent operator provisioning. The phase-entry configuration can differ from the run-wide baseline after the matrix; its matching configuration must be used for the restore apply. Before it writes the phase-entry environment back, restoration leaves the CLI's `.env.apply-incomplete` and `.env.caddy-restart-pending` markers (existing markers are kept). The restore apply then recreates every service whose configuration diverged, regenerates the Caddyfile and restarts Caddy even though `.env` already matches, including on a retry after an interrupted apply, and verification fails while either marker remains. Restoration also starts Tor explicitly, then requires health before verification and recovery-copy deletion. A failed start retains the recovery copies and fails the row. After a successful restoration, the running dashboard's control, update-check and onion settings and the configuration Caddy has loaded (read from its admin API) must match their phase-entry readings. The run-level cleanup restores the run-wide baseline separately. It first retries a phase restoration that failed; if the retry fails too, it leaves the recovery copies to the run-level rollback, so the safety EXIT hook never writes the phase-entry files over the restored run baseline. The recovery parent must be a canonical directory owned by the configuration owner with no group or other write permission. Each snapshot remains owner-only. Protected host-only recovery copies in `backups/.hardening-onion-*` survive a failed restore or unit-cleanup failure; the transcript names the first failed restoration step and any differing state categories without printing values. Successful restoration verifies file contents, ownership, permissions and health before deleting the copies. Local mode only. |
| `--image-upgrade <old-sha> <new-sha>` | Run the supported `pithead upgrade` path and prove old/new image identities, exact persistent mount sources, Monero/Tari captured-prefix anchors and non-regressing heights, durable dashboard table continuity, categorized secrets, returning workers, and resumed hashes. Remote-node installs omit the absent local daemon from the running-image comparison and candidate verification. Prefix continuity does not claim that no same-chain bytes were re-downloaded. The pre-upgrade Tari block read retries three times and, when it fails, the check names the chain and the masked gRPC error (for example a `PermissionDenied` from a node that does not allow `ListHeaders`); the guest's remote-node-reachable stage also checks the external Tari gRPC port. Requires exact lowercase 40-hex commits, `--candidate-bundle`, `--safety-backup`, every data dir outside the running version dir (the same precondition `pithead upgrade` has for a fresh version dir; otherwise it refuses before stopping the stack), and a successful private snapshot of every enumerated persistent mount (a `cp --reflink=always` clone of each data-dir bind mount, a copy of each named volume) while writers are stopped; no upgrade starts if any trust, backup, derived-state fingerprint, or snapshot check fails. |
| `--candidate-bundle <tar.gz> <sig> <trusted-cosign.pub>` | Name the private candidate, detached signature, and its externally anchored bundle public key. All are absolute local paths; the signed archive's `PITHEAD_COMMIT` must equal `<new-sha>`. Before staging, the harness uses private snapshots to verify the bundle signature, requires every Compose image to be digest-pinned, and verifies the active service profile's Pithead-built image signatures and exact OCI revisions against `--candidate-image-key` when provided (otherwise the bundle key). The public key inside the candidate must match that external image trust root before the candidate CLI may use it. Registry trust follows `verify_release_images`: a `cosign.registry-ca.crt` inside the signed candidate is passed to cosign, otherwise a debug variant verifies from a non-ghcr registry over HTTP. A refusal names the trust sub-step it stopped at. |
| `--candidate-image-key <trusted-cosign.pub>` | Name the separate externally anchored image-signing public key. This permits an ephemeral test key for the candidate bundle while retaining the project image trust root. |
| `--xvb-routing-smoke` | From a known live `xvb.enabled=true`, `xvb.tor=true` baseline with hooked kernel DROP rules, prove the candidate wallet-bearing client in a temporary Tor-only Docker network, then use a strict apply that refuses to start containers unless those rules are installed. Observe the real proxy/dashboard move from P2Pool to XvB and naturally return, then restore exact enabled config, route, worker identities, hashes, and secrets. The isolated fetch proves the candidate client/network leg, not process attribution for the host-network dashboard. Requires `--safety-backup`; no recent PPLNS share is a failure. Every poll is bounded; worst case is about 45 minutes. |
| `--auth-fail-closed` | Also empty `PROXY_AUTH_TOKEN` in `.env` and assert `pithead up` refuses to start (the live counterpart to the tier-1 compose-config check, [#153](https://github.com/p2pool-starter-stack/pithead/issues/153)/[#203](https://github.com/p2pool-starter-stack/pithead/issues/203)), then restore the exact token and recover. Token edits keep the temporary and replacement `.env` owner-only (0600), preserve its owner and group, and remove the temporary file on failure. Restore mismatches report no token values. `selftest-auth-fail-closed.sh` covers permissions under a 022 umask and a failed-restore negative control without a live stack. Destructive-then-restored; ssh or local mode. |
| `--svc-restart` | Enable `dashboard.control`, restart `xmrig-proxy` through the control spool and assert the host runner applies it, the stack is healthy afterwards, the container's start time moved and the audit entry names the service; a repeat inside the cooldown and a service outside the allowlist are refused ([#4062](https://github.com/p2pool-starter-stack/pithead/issues/4062)). Local mode only; restores the baseline and removes the control units. |
| `--stratum-tls-repair` | Turn `p2pool.stratum_tls` on and check that the proxy serves the certificate on disk. Then remove `key.pem` and restart `xmrig-proxy`: it reports the incomplete pair, keeps its stratum port open, stops serving the earlier certificate, and `pithead doctor` names the missing file. A `pithead apply` must then create a new pair and restart the running proxy onto it: the apply output has the restart line, the container's start time moved, and the live certificate matches the new `cert.pem` and differs from the first ([#261](https://github.com/p2pool-starter-stack/pithead/issues/261)). Skipped when a key pair already exists on the box, so a certificate rigs already pin is never replaced. DESTRUCTIVE-then-restored: the baseline config is applied again and the phase's key pair removed. |
| `--rotate-onion` | Also run `rotate-dashboard-onion` on a reserved non-production fixture ([#2345](https://github.com/p2pool-starter-stack/pithead/issues/2345)). After the safety backup, `e2e.sh` creates a one-run Tor data directory and uses `pithead render` followed by the normal `rotate-dashboard-onion` path to mint and persist fresh dashboard, client-auth, and mining identities there after capturing the baseline chain snapshot and before deploying consumer containers; a provisioning failure refuses deployment. The bootstrap render explicitly adopts the reserved host's control and firewall units, as the following upgrade does; baseline restoration converges their original owner afterward. It binds the harness to that exact directory with a root-owned marker outside the mount, then removes the fixture and its credential snapshot after baseline convergence detaches its container mounts; no live identity is copied, and `--keep` is refused. The phase rotates the fixture again, then proves the new address answers over the real Tor network, the retired address becomes unreachable with its original key after a bounded transition, every fixture mining key stays unchanged, the Caddyfile names only the new vhost ([#546](https://github.com/p2pool-starter-stack/pithead/issues/546)'s regression), and `HOST_IP` survives the render ([#356](https://github.com/p2pool-starter-stack/pithead/issues/356)'s regression). Destructive-then-restored: keeps the client credential in a fingerprinted, owner-only file outside container mounts, swaps the saved Tor hidden-service key files back into place, verifies their fingerprints and hostname, renders the old address into the derived files, and proves it externally reachable again; the run-level EXIT restore does the same after a failed or interrupted phase. The wrapper retains the fixture and fails cleanup if either recovery copy remains after phase restoration. A missing, invalid, or unreachable fixture fails instead of skipping. |
| `--rigforge-control` | Also drive the RigForge WRITE paths against a real rig with `dashboard.control` on and the rig pinned in `workers.list[]` (#506; the deprecated `dashboard.workers[]` fallback was removed in 2.0.0 (#1832), so a baseline still carrying that key is migrated to `workers.list[]` before the legs run): the enriched read survives a populated masked-token descriptor ([#514](https://github.com/p2pool-starter-stack/pithead/issues/514)), the rig is editable and a reversible Worker Inspect edit lands on it on three of the six writable keys — `max_temp_c` ([#508](https://github.com/p2pool-starter-stack/pithead/issues/508)/[#513](https://github.com/p2pool-starter-stack/pithead/issues/513)), `watchdog_interval_min` ([#1236](https://github.com/p2pool-starter-stack/pithead/issues/1236)), and `pools` (needs `IT_RIG_POOLS_PROBE`, and leaves the rig on it); `autotune`, `watchdog` and `DONATION` are refused on purpose (#4184) — a rig-side edit reflects back in the feed + masked prefill ([#516](https://github.com/p2pool-starter-stack/pithead/issues/516)), and an auto-rollback is recorded end-to-end ([#517](https://github.com/p2pool-starter-stack/pithead/issues/517)). Destructive-then-restored; local mode only; each leg self-skips without its prerequisites (see below). A failed phase stops every later requested phase, and the summary counts and lists each of them under "did NOT run", including onion rotation and the Tari and Monero stranded-node smokes. Unrequested phases do not count as skipped. |
| `--failover-view` | Also fail the borrowed rig over to a second pool and back ([#4074](https://github.com/p2pool-starter-stack/pithead/issues/4074)). The harness serves a stratum on port 3399 of the bench (`fakes/fake_stratum.py`) and asks the controller, through the borrowed-miner handshake, to put it ahead of the stack's pool in the rig's config. The phase first pins the rig in `workers.list` so the dashboard polls it, then restores the baseline config in cleanup and from an EXIT trap. Within two minutes of each transition it asserts, from `/api/state`, that the rig's row reads `on_backup`, that Workers Alive and Total Hashrate count only rigs mining here, that no paused banner shows while the stack serves, and that the fake pool saw the rig log in. With a local monerod it then stops monerod and asserts, within three minutes (the node-health debounce runs first), that the "Mining paused here" banner carries a reason and the exact count of rigs on a backup pool, starts it again, and has the controller repoint the rig; the row, aggregates and banner must return within two minutes. The aggregates must match the rows' own rates to the displayed precision, so a borrowed rig's rate blended into a large Pithead's total fails. The fake pool is a stdlib listener on port 3399 of the bench, bound to all interfaces for at most an hour with bounded input; cleanup signals its recorded pid. DESTRUCTIVE-then-restored; self-skips without `--rig-name` and a borrowed rig, and the second-pool entry is removed from the rig's config on the return. |
| `--rig-host <h>` / `--rig-control-port <p>` | The borrowed rig's LAN host and writable control API port (default `8082`), used to inject a `workers.list[]` descriptor when the box's baseline lacks one ([#185](https://github.com/p2pool-starter-stack/pithead/issues/185)/#506). Pair with `IT_RIG_TOKEN` (env; never a flag). |
| `--subnet` | Also bring the stack down then up on a non-default `network.subnet` (`10.84.0.0/24`) and assert the moved prefix reached `.env`, the docker bridge, Tor's render-at-start IP, monerod's proxy IP, the dashboard SSRF CIDR, and the [#344](https://github.com/p2pool-starter-stack/pithead/issues/344) onion vhost, then run the standard battery ([#201](https://github.com/p2pool-starter-stack/pithead/issues/201)/[#180](https://github.com/p2pool-starter-stack/pithead/issues/180)). Destructive-then-restored; local mode only. |
| `--backup-only` | Take and validate a safety backup, wait for stack health, clean the archive and stop. No scenarios or lifecycle operations run. Exclusive of other phases, scenarios, `--rig-name`, `--rig-host`, `--check`, `--readiness` and `--keep`. |
| `--safety-backup` | Take a `pithead backup` before the destructive scenarios and auto-roll-back (down → restore → up) if anything fails; the archive is removed on success. After a successful harness backup (this one, and the one the default lifecycle phase takes without `--safety-backup`), keep the newest 10 recorded plaintext safety archives plus active restore anchors. Set `PITHEAD_E2E_BACKUP_KEEP` to another count, or `0` to disable deletion while still recording new archives. The harness records its own archives in `backups/.pithead-e2e-safety/`; existing unrecorded archives, manual backups, encrypted backups and chain backups remain untouched. Removing a harness archive also removes its record. Restore retains a valid dashboard-login bcrypt hash when its archived password fingerprint matches the restored configuration. A failed rollback names whether restore, startup, health, exact configuration, or secret verification failed; secret verification names only the mismatched category, never values or hashes. Recommended for the destructive matrix on a precious box; also exercises backup/restore end-to-end. This modifier does not select a phase or suppress scenarios. |
| `--keep` | Don't restore the original config (leave the box on the last scenario). |
| `--rotate-secrets` | Rotate live RPC, proxy API and stratum credentials, refuse the old credentials (HTTP 403 for the proxy's supplied stale Bearer token), verify the Monero → p2pool → proxy route, and restore the exact safety archive. Requires `--safety-backup`. With a reserved rig, the controller updates only its borrowed test-pool password before the upstream check, then proves an accepted share counted after that rearm. Config and miner-service restoration must verify before recovery copies or the runner's persistent recovery hold are released; an unverified restore retains the reservation for operator recovery. Interruption terminates the leg and attempts restoration through its EXIT-only trap, without continuing on a restored baseline. A real stratum login must return a valid mining job before the upstream assertion; its authenticated socket stays open during that check, including without a rig. The leg checks owner-only safety copies and cleans only copies created by this rotation. |
| `--out <dir>` | Where to write the manifest and failure artifacts. |
| `--list` | Print the matrix and axis coverage and exit. |

The runner exits non-zero if any assertion failed.

The appliance-owned `tests/os/run.sh --phase image-upgrade` supplies the release-shaped machine
that this gate needs. It creates its reflink XFS as a sparse loop-mounted file inside the disposable
KVM guest, verifies the unchanged signed v2.0.0 bundle, and uses the tier-4 remote Monero and Tari
endpoints. The gate's success signal is real mining, so it reserves no rig: the guest mines against
its own stack with the appliance's built-in miner, started through `pithead local-miner` — the same
invocation a provisioned coordinator uses, pointed at `127.0.0.1`'s stratum port. The appliance's
own CLI runs it against the baseline stack directory. Baseline setup, candidate upgrade and
rollback use the same DIY test override inside the Podman guest; mixing appliance setup with
DIY rollback changes derived control units and Caddy configuration.
Both the forward worker-set wait and the rollback worker-set/proxy-count wait use
`BOUND_RECONNECT` (default 480 seconds). Rollback re-reads the dashboard state every five seconds
and compares both worker readings from the same response; a persistent wrong worker set or
insufficient proxy count still fails restoration after the bound. An informational row records
whether the host miner MainPID changed and whether the miner recovery agent logged a restart
during rollback from the appliance unit's journal only; unavailable observations do not establish recovery. The guest's own
`/data/pithead` layout is absent, so the shipped `pithead-miner-recovery.timer` skips its checks
there. The guest script therefore runs the shipped `pithead-miner-recovery` agent every 30 seconds
against the install directory (`current`) and its version-directory lock from the start of the gate until it ends and prints the number of
miner restarts it made, so a miner left on a connection the recreated proxy never consumes (the
shape of #3375, seen in job 5107, #4783) is restarted the way the appliance restarts it. When the forward
worker-set wait still times out, the gate logs the miner's MainPID, the stratum connections with
their largest receive queue and the last xmrig journal lines. The pure
`selftest-restore-baseline-workers.sh` covers delayed convergence, timeout, wrong names and an
earlier healthy reading followed by disconnection, and runs in the tier-1 selftest glob.
The phase reports the seconds the miner took to reach the four states the gate reads, and bounds
that wait so a miner that never mines fails the gate instead of hanging it. The baseline uses `pithead-v2.0.0-baseline` so a candidate whose `VERSION` is still `2.0.0`
gets a fresh version directory. The candidate's
`pithead upgrade` and every baseline restoration start under the strict Tor-egress check.
It does not prove that a local chain directory survives without a resync; that larger
copy-on-write gate is tracked by [#2176](https://github.com/p2pool-starter-stack/pithead/issues/2176).

Upgrade provenance is written to `image-upgrade-provenance.txt`, including candidate version,
bundle, signature and both trust-root digests, before/after chain anchors, revisions, and image refs;
the secret-continuity artifact contains only an unchanged/mismatch verdict, never credential-derived hashes. Apply logs and failure
captures pass through the existing redaction path before restoration. The gate retains the pre-upgrade release files
and safety archive until it has restored the old code, configuration, `.env`, onion material,
every durable dashboard table (retention-aware at the safety archive's fixed capture epoch), exact
stable row payloads, stable security `kv_store` values, and the presence of every volatile
XvB/snapshot key. A recreated dashboard rewrites those volatile values within seconds, so neither
their values nor their shape are compared across the upgrade or the restore (#2421); the gate does
not claim byte equality for values expected to advance while the stack runs. It also checks exact container mounts,
chain anchors, the worker set accepted by the post-upgrade readiness wait, mining, image refs,
revisions, and health. A failed verification retains both
recovery trees and private CoW snapshots until verification; any mismatch makes the gate red.

Run the #2603 acceptance checker from the repository root with downloaded current-head
hardening evidence: `python3 tests/integration/selftest/hardening_onion.py --results DIR`.
For a PR targeting another lane, add `--base-ref origin/<target-branch>`; the default
is `origin/develop`. The named ref must exist, and scope checks still reject unrelated paths
outside `tests/integration/`, `docs/`, `CHANGELOG.md` and `tests/proof-manifest.json`, which
registers the checker's selftests.
`DIR` must contain `evidence.json`, `e2e-harness.log` and `results/manifest.txt`.
Its `--selftest` mode runs only the stubbed phase checks, needs no Git history and is registered in tier 1;
it does not establish live Tor acceptance. The direct-private-key prohibition applies
to hardening; rotation recovery retains its saved-identity credential readers.

---

## One-command branch e2e (`e2e.sh`)

`run.sh` assumes a stack is already deployed on the box. [`tests/integration/e2e.sh`](../../tests/integration/e2e.sh)
is the wrapper that does the whole thing for a branch against the live test bench in one command:
deploy, borrow a real miner, run the matrix, and put everything back.

```bash
tests/integration/e2e.sh <branch> [--mode targeted|check|matrix] [--workers N] [--miner HOST]
tests/integration/e2e.sh claude/my-feature                 # default: LEAN — dashboard + sync logic
tests/integration/e2e.sh claude/my-feature --mode check    # non-destructive smoke (pure reads)
tests/integration/e2e.sh claude/my-feature --mode matrix   # unbounded sweep + destructive phases
```

For bench-ci, use the [split matrix proof](#split-matrix-proof-on-bench-ci) instead of the
unbounded `--mode matrix` preset.

`--mode check` is the exception to that mutation workflow: it provisions only the disposable branch
checkout so its harness code is available, then runs those reads against the currently active install
directory. It does not take a stack backup, borrow a miner, deploy the branch, or run a restore.
`--workers` defaults to `1` and accepts `0` in check mode or with `--no-miner`.
Deploying modes that borrow a miner require a positive integer; other runs accept nonnegative integers.
`selftest-e2e-boundary.sh` checks these worker-count rules before SSH, including
zero-worker runs and malformed counts.

Pre-flight, before anything is locked or borrowed: the wrapper waits up to 120 seconds for both
chains to read `done` on the bench dashboard's sync panels. This allows a brief `loading` state
while the dashboard polls an already-synced node. If the wait expires, it prints each
chain's current/target height and aborts. A bench that starts hours behind tip fails the
required-sync assertions as environment noise and avoids spending the borrowed-rig hour finding out
([#914](https://github.com/p2pool-starter-stack/pithead/issues/914)). `--skip-preflight`
overrides.

After a branch deploy recreates the nodes, the wrapper uses the same `done/done` panel predicate
with a bounded 25-minute deadline before the binding readiness gate. A timeout refuses destructive
phases and exits through the normal restore trap; it never asks the harness to grade a reconnecting Tari.

Where a run stops because of the bench rather than the branch, the harness says so on one stdout
line of its own, `e2e-env: <key>`, at most once per run. bench-ci's `tier4-e2e` reads that line to
conclude the job `error: environment` instead of `failure`
(bench-ci#613). The line may be
indented but carries nothing else: no `[ITEST]`, `!` or colour codes. Any other shape or key excuses
nothing. The heartbeat tail of the detached harness drops the line, so the full-log replay is its
only copy. The five keys:

| Key | Printed when |
|---|---|
| `chains-behind` | the pre-flight above finds a chain not `done` |
| `tari-not-done` | the post-deploy wait gives up with Tari still `loading` or `syncing`, or the readiness phase fails on its `Tari is synced` row alone. bench-ci retries this job once |
| `readiness` | the readiness phase refuses the destructive phases for any other reason, such as a busy rig lock or a lost SSH connection. Not when its `stack is healthy` row failed, on stdout or in the stderr summary: the branch's deploy may have broken the stack |
| `tari-sync-timeout` | `local-pruned-main-secure-tari`'s Tari wait times out and its required Tari check then finds Tari still `loading` or `syncing` |
| `workers-offline` | a `--check` run finds no worker online at all |

A refusal by the pregate's current-state check phase adds no `readiness` line, because that phase
reads the deployed branch. A dashboard that does not answer the post-deploy wait or the Tari timeout prints no Tari key, because the branch may have broken it.
The pregate records both of each phase's output streams and classifies only what it recorded. If a
recording or a read of it fails, the pregate refuses the destructive phases and adds no marker.
A phase marker already forwarded to stdout may remain; a failed recording does not guarantee
that its output reached stdout. The selftest injects capture failures that either discard or
forward the stream before returning nonzero, independently of file-size limits and `tee` write
ordering. Each forwarding control fails one capture stream while the other records normally.
It checks refusal in both cases and preserves a Tari marker only when it was forwarded.
Any `--check` run can print `workers-offline`, the pregate's check phase included; bench-ci accepts
it only in its `check` mode. Within one process only the first line prints, and the pregate prints
`readiness` only when its readiness phase printed no line itself. [`tests/integration/lib/e2e-env.sh`](../../tests/integration/lib/e2e-env.sh) holds the
printer and the key list, and `selftest-e2e-env.sh` drives each of these paths and fails on a
call site it does not list.

The required Tari check of the `tari_required` scenarios
([#746](https://github.com/p2pool-starter-stack/pithead/issues/746)) passes on `done` and records
it. Every per-scenario restart sends Tari back through target-height discovery (`loading`), which
over Tor can outlast the Tari wait, so a later `loading` or `syncing` only warns. The tolerance is
earned: an in-progress state before Tari has read `done` in this run, or any other state, fails the
check.

For `targeted` and `matrix`, it does the following and reverses it on exit (even on failure / Ctrl-C,
via an `EXIT` trap):

1. Dedicated checkout. Provisions `/srv/code/pithead-e2e` (clone-once, then `git fetch`) and checks
   out `<branch>` there. The checkout is disposable, so provisioning forces a pristine tree
   (`checkout -f` + `reset --hard` + `clean -fdx`) — a leftover untracked file from an earlier run
   can't abort the checkout. `clean` keeps the harness's `results/`, shared `data/`, rollback
   `backups/` (including protected `.hardening-onion-*` recovery directories) and any legacy
   root-level `.hardening-onion-*` recovery directories. It removes `config.json`
   and `.env` before reseeding them; it never deletes recovery copies retained after a failed
   hardening restore. The canonical `/srv/code/pithead` is the baseline and
   is never git-touched. With the same Compose project name (`pithead` by default), the two checkouts
   drive the same containers and the same shared chains. They're two code copies of one stack, run one
   at a time, so borrow→test→restore is a fast code/image swap, never a re-sync.
2. Seeds the e2e checkout's `config.json`/`.env` from the live release bundle when one exists —
   the `current ->` symlink next to `CANONICAL_DIR` (e.g. `/srv/code/current`), resolved with
   `readlink -f` — falling back to the canonical checkout's copies otherwise
   ([#880](https://github.com/p2pool-starter-stack/pithead/issues/880); a release bumps the
   bundle's config, not canonical's, so canonical can lag for months). When both configs exist it
   always prints a key-level diff summary (full dotted paths via `jq`, nested keys included), so
   drift is loud instead of a stale config being deployed silently. Either way the seed carries
   the same wallet, secrets, onion keys, and shared `monero/tari/p2pool` data dirs — only the
   branch's code differs.
3. Safety backup (`pithead backup`) as the rollback anchor.
4. Borrows a miner (default the configured miner): backs up its xmrig config into
   `/opt/rigforge/data/e2e-backups/` (created mode 700, owned by the SSH login user — never inside
   the RigForge worker build directory, which a worker upgrade archives away) and repoints it at the
   bench so the matrix has a real worker mining through this stack (1 worker → run with `--workers 1`).
   Scenarios with a stratum password hand the rendered credential to the borrowed test pool
   before mining waits. The controller uses its runner-owned recovery hold and exact config backup,
   then restores the borrowed config before the next scenario. Without that controller transport
   or recovery hold, the authenticated scenario fails before changing configuration.
   A failed handoff or restore stops
   the harness and leaves final recovery to the controller. The rig continues using cleartext on
   the dual-mode stratum port; the TLS handshake and fingerprint are checked separately.
   With `--no-miner` nothing is borrowed, and the harness runs with `--no-mining-asserts`: the
   workers-online and stratum-hashes assertions skip with a logged notice while every other
   assertion stays binding ([#905](https://github.com/p2pool-starter-stack/pithead/issues/905)).

   Before it takes that backup, the borrow undoes a previous run that died without restoring —
   SIGKILL, an OOM kill, `--keep`, a failed teardown. Such a run leaves the rig pointed at the bench
   and leaves its `.e2e-orig.*` backup on disk, because the restore prunes that backup only once it
   has compared the bytes back into place. So a surviving backup means an un-restored borrow, and the
   oldest one holds the true pre-borrow config. Restoring from it first is what stops this run's
   backup from recording the borrowed state as "the original" and every later restore returning to it
   ([#1178](https://github.com/p2pool-starter-stack/pithead/issues/1178)). The scan reads both the
   backup directory and the old location beside the live config, because backups were minted there
   until a RigForge-control upgrade archived that build directory out from under the restore
   ([#3955](https://github.com/p2pool-starter-stack/pithead/issues/3955)); "oldest" is taken across
   both, ordered by the timestamp suffix.

   A rig that keeps a permanent bench pool of its own is the case that makes this necessary. There the
   repoint finds the bench already named, so it only reorders the pool list and tags nothing — the
   contamination leaves no marker, and a tag-based check cannot see it. Two other outcomes are worth
   knowing: when the rig does not look borrowed, leftover backups are cleared as stale, because
   RigForge regenerates the xmrig config from its own source on every apply (`rigforge.sh:3979` at the
   baked pin — though a fast-path control-apply of `watchdog_interval_min` or `max_temp_c` deliberately
   skips that path, `rigforge.sh:4203` and `:4228`); and when the config cannot be read at all, nothing
   is cleared and nothing is restored, since a config half-written by a run that died mid-restore looks
   exactly like that and must not cost the only copy of the original.

   One outcome cannot be resolved from the rig alone. When it looks borrowed and no backup survives,
   the pre-borrow state is gone: a surviving untagged bench pool is then either the rig's own permanent
   one or an un-undoable reorder, and nothing on the rig separates them. The run says so and asks for a
   hand repair, rather than reporting the reassuring reading of the two.
5. Deploys the branch (`pithead upgrade` — re-renders the generated configs and rebuilds the
   first-party images from `build/`, so a Dockerfile or entrypoint change is actually under test;
   `apply` never builds and would reuse whatever images were last built on the box,
   [#272](https://github.com/p2pool-starter-stack/pithead/issues/272)) and runs
   `run.sh` detached on the box (survives an SSH drop on a long matrix), streaming a heartbeat and
   the full log at the end. Bench-ci supplies `IT_SCRATCH_DIR` pointing to its
   per-job `data_dir/jobs/<id>/scratch`. The wrapper exports `IT_SCRATCH_DIR` and
   `TMPDIR` for target commands and pins the path in the detached runner, whose children (including
   local `rx` shells) inherit it. Before the harness runs, the detached runner
   requires a real directory on its parent's filesystem and proves it can create
   a temporary file there. Failed device queries, empty device results, filesystem
   mismatches and unavailable scratch fail explicitly; no system-temp
   fallback is used for runner-managed jobs. Every runner-managed harness also
   records a required `runner scratch usable in target rx shell` row, proving a
   created file resides on that filesystem. The bench-ci runner owns scratch cleanup after
   collection and restoration. Standalone e2e callers may set `IT_SCRATCH_DIR`
   to an existing target directory; it is a target path, not the caller's temp path.
   The deploy leaves monerod and tari running when the branch leaves them unchanged
   ([#2639](https://github.com/p2pool-starter-stack/pithead/issues/2639)). Both bind-mount paths
   inside the checkout (`build/monero/bitmonero.conf.template`, `build/tari`,
   `data/clearnet-state`), and Compose hashes the resolved absolute paths into each service's config.
   A plain `up` from the e2e checkout would therefore recreate both nodes on every run. The upgrade
   runs with `PITHEAD_KEEP_RUNNING` set, a harness-only knob that names every other service in the
   `up` with `--no-deps`. `tests/integration/lib/chain-keep.sh` then compares each node between the
   two checkouts. If the LAN guard has to stop a named node for safety, the scoped `up` fails instead
   of recreating a node the harness promised to keep running. The rendered `docker compose config`
   is compared with the image and build dropped and the checkout path normalized. The content,
   mode and symlink targets of those mounted files
   are compared too, and so is the image **ID**, never the tag. Two more conditions apply:
   - The running node must be what the baseline renders: its Compose `config-hash` label must equal
     `docker compose config --hash` in the restore directory.
   - tor must have kept its container through the deploy. monerod's `restart: true` on tor exists to
     re-dial after a tor restart ([#972](https://github.com/p2pool-starter-stack/pithead/issues/972)),
     and tari holds tor's control and SOCKS sessions.

   A node that fails any of these is recreated from the branch by a second `pithead up`. What that
   means in practice:
   - On a release-bundle baseline nothing is kept. The baseline runs `:vX.Y.Z` images and the branch
     builds `:dev`, so tor is always recreated, and the tor condition then recreates both nodes.
   - A source-checkout baseline keeps a node only when the branch leaves it, and tor, identical:
     the same pins and build files, and chain and tor data dirs that `config.json` sets to shared
     absolute paths rather than defaults under each checkout.
   - A clearnet-sync marker in the baseline's `data/clearnet-state` that the e2e checkout lacks
     also counts as a difference.
   - Harness phases that run `pithead` from the e2e checkout recreate or restart the nodes on
     purpose. That covers `--lifecycle`'s restart, pool-flip `apply` and backup round trip,
     `--subnet`, and a scenario's `apply`. Both deploying modes, `targeted` and `matrix`, run
     `--lifecycle`. So until that phase leaves unchanged nodes alone, every deploying job still
     needs bench-ci's node guard
     ([#2676](https://github.com/p2pool-starter-stack/pithead/issues/2676)).
   Before deploying, the wrapper also captures the prepared view-only Monero wallet cache and
   its exact helper image in owner-only private scratch. The wallet must stop gracefully and
   have no scan marker; an unprepared fixture refuses deployment. The snapshot binds the baseline
   wallet identity and archive contents. It is separate from the normal safety backup and public
   artifacts: product backup does not include named wallet volumes, and uninstall must still
   prove those volumes are removed.
   Bench CI stores the snapshot on the job filesystem and the wrapper durably arms an owner-only
   restoration receipt before deployment. Failed restoration preserves the receipt and private
   scratch; a lost job refuses another forward run. Standalone snapshots use `/var/tmp`.
6. Restores the miner's original pool config and the baseline stack. Restore targets the directory
   the live stack actually ran from — read at preflight off the running container's
   `com.docker.compose.project.working_dir` label — which on a release box is the per-version bundle
   dir, not `CANONICAL_DIR`. That keeps the restore from handing the `pithead` project locally-built
   `:dev` images. If the label can't be read (stack down), it falls back to `CANONICAL_DIR`; override
   with `CANONICAL_DIR=<dir>`. The synced chains are never touched (asserted post-restore).
   The restore runs no `pithead down`. It removes the containers of any service the baseline does not
   define, then converges the baseline over the branch, so Compose recreates only what differs. A
   node the deploy kept is the baseline's own container and is left running. Networks the baseline
   does not define are removed too. The one exception is a
   `mining_net` left on another subnet by an interrupted `--subnet` phase. Compose cannot move an
   attached bridge, so the restore then runs the baseline's own `pithead down` first. Preflight
   reads the live install's directory from the dashboard's label, never from the e2e checkout's,
   because containers the restore left alone can still carry an older directory.
   Before starting the baseline wallet, the wrapper imports the saved cache through an isolated,
   unprivileged container with only the local wallet volume writable, then proves exact file
   contents. After baseline restoration it repeats the original 1200-second Monero catch-up and
   420-second authenticated dashboard/address gates. Before removing private archives it durably
   records readiness; cleanup keeps the identity/content receipt so an interrupted cleanup can be
   replayed. Only completed cleanup marks restoration verified. Failed or interrupted preservation
   leaves the reservation held; generic stack health
   cannot replace that proof. `--keep` does not capture or restore this fixture.
   Superseded snapshots use the separate [wrapper supersession interface](wallet-supersession.md).
   That operation proves archived/live wallet identity, retains the original restoration receipt
   and archives, and refuses restoration replay. It does not establish original restoration.
   A snapshot whose job ended before this restore completed is restored by the
   [wrapper recovery interface](wallet-recovery.md), which runs the same import, baseline start and
   readiness gates and ends with the `VERIFIED` receipt.
   Lifecycle runs prove the operation on a separate private snapshot, including real offline
   opening of isolated copies, idempotence and evidence preservation. They prove recovery the same
   way, on a second private snapshot of the prepared wallet: the real entry point imports it,
   starts the baseline and passes the payout-wallet gate, and the leg then requires the `VERIFIED`
   receipt, removed archives and a refused replay.
   How the baseline comes back depends on what it is. A release bundle gets `pithead apply` then
   `pithead up`: its images are versioned tags the branch never touched, so rebuilding them would be
   waste. A **source checkout** gets `pithead upgrade` instead, and the difference is not an
   optimisation. `pithead` exports `STACK_VERSION=dev` for any source checkout, so a source-checkout
   baseline and the branch under test resolve to the same `:dev` tag — which deploying the branch has
   already overwritten, with a pull policy of `never` to correct it. The upgrade compares each live
   container image ID with the rebuilt Compose image and recreates any mismatch before restore proof.
   `apply` + `up` would bring the branch back up under the baseline's name. A failed upgrade fails
   the restore and leaves its command output in the job log. After the baseline command, the restore
   recreates any container still labelled with the test checkout as its Compose working directory,
   leaving baseline-owned chain
   nodes running. It removes test-checkout containers for services absent from the baseline.
   A recreated node can report healthy before the dashboard's sync gate stops p2pool and
   xmrig-proxy while its chains reload. Restore waits up to 1500 seconds for the dashboard's
   Monero and Tari sync panels to read `done`, then waits for service health, then up to 1500
   seconds for P2Pool and xmrig-proxy to be running in two consecutive samples
   ([#3152](https://github.com/p2pool-starter-stack/pithead/issues/3152)): synced and healthy
   can read true before the dashboard's next poll starts them again. Only then does the final
   census run. A timeout leaves the restore unproved and prints the stage (`mining-services`),
   the gate marker and each service's state; the per-service identity check still runs and
   still fails any service that is not running.
   The dashboard's mining guard can stop xmrig-proxy about 90 seconds after a guarded service
   turns unhealthy, after those samples passed, and `restart: unless-stopped` never undoes that
   stop ([#4167](https://github.com/p2pool-starter-stack/pithead/issues/4167)). So "baseline stack
   healthy again" is logged only after a last re-check, after the proof steps and the control
   checks and just before "restore complete", finds P2Pool and xmrig-proxy running and healthy. If either is stopped, the
   harness waits up to 600 seconds for the dashboard to readmit it, logging the start and the
   elapsed time, and never starts it itself. A service still down at the bound fails the restore
   with a message naming xmrig-proxy, the seconds waited and the dashboard's rejection reason —
   the last `Mining work is not valid (…)` line of the baseline dashboard container log (the
   monero-down or tari-down reason sits inside its parentheses) — or the message says explicitly
   that no reason line was found, or that the dashboard log could not be read
   ([#4168](https://github.com/p2pool-starter-stack/pithead/issues/4168)).
   The re-check first clears the two evidence files, so a green run cannot collect a previous
   run's; at both capture moments — when the wait starts and at expiry — the harness saves the
   evidence the next stack recreate would destroy: the dashboard log tail (last 400 lines, capped
   at 64 KiB) to `results/restore-mining-dashboard-log.txt` and each service's state, health
   status and failing streak to `results/restore-mining-services.txt`, both under the e2e results
   dir the job collects as artifacts. The dashboard tail goes through the harness's `redact()`,
   the same redaction the other saved container logs use: KEY=value and JSON-key masking over the
   shared key vocabulary, credential `--flags`, wallet and merge-mine addresses, long base64/hex
   blobs, the generated dashboard password by literal, onion hostnames and private IPv4/IPv6
   addresses; the service lines are kept to a fixed grammar that can carry no free text.
   The re-check is skipped when an earlier restore or control proof has already failed,
   so "baseline stack healthy again" never precedes a "RESTORE NOT PROVEN" verdict.
   `selftest-restore-mining-ready.sh` pins the reason capture, the explicit no-reason wording,
   both artifact files and the redaction.
7. Proves the restored stack matches the on-disk config
   ([#971](https://github.com/p2pool-starter-stack/pithead/issues/971)): the credential marker
   baked into the running dashboard container (`docker inspect`) must equal the on-disk `.env`
   line — compared as verdict words, values never printed — and monerod must answer a host-side
   `get_info` authed with the on-disk creds. A separate read-only daemon proof waits up to
   600 seconds for Monero authenticated through a direct, bounded Digest exchange on the
   same connection. An unauthenticated response, redirect or closed challenge connection refuses
   proof; ambient proxies are ignored. It requires `status == OK` and `synchronized == true`, plus direct
   Tari `GetTipInfo.initial_sync_achieved == true`. It records both predicates without endpoints
   or credentials; unavailable RPC, missing credentials, missing fields and timeouts refuse
   restoration proof. A timeout records only the fixed environment, Monero RPC, Monero sync,
   Tari command or Tari sync stage; exception details and unexpected output are discarded.
   The source-side probe is streamed to the restored install, so its older
   CLI cannot omit the assertions. An e2e run once left the containers on
   harness-rendered creds while the on-disk `.env` kept the real ones: internally consistent, so
   the stack mined and looked healthy for a day while every host-side RPC probe 401ed. A failed
   proof exits non-zero and names the recovery (`docker compose up -d` from the install dir
   re-bakes everything from disk). The same proof asks the restored install's own `doctor` whether
   the box-global control-runner units still name it
   ([#1085](https://github.com/p2pool-starter-stack/pithead/issues/1085)): deploying the branch
   repoints those units at the e2e checkout, and the hardening phase's teardown removes them when it
   owns them, so a run can end with the live dashboard's config edits and one-click upgrades queueing
   into a spool nothing watches — enabled, active and silent. The verdict is read from the install's
   own `pithead`, run from its own directory, because `pithead` works from the directory of the
   binary you invoke: the branch's copy would compare the units against the e2e checkout and report
   all-clear on exactly the stranded box. That needs the live install on v1.19.2 or newer, the
   release whose `doctor` gained the check; an older one is reported as unproven rather than as a
   pass.
   Last, the proof asks what code is actually running. The three checks above are all green on a
   stack running the branch's images under the baseline's name: the credentials are read from the
   on-disk `.env` at runtime, monerod answers with them, and the control units name the install
   either way. So the run records each service's image **ID** before it touches anything and again
   after the restore. Image IDs, not tags: a tag that moved is the defect, so the tag cannot be the
   instrument. Per service, the proof compares the running image ID with the image resolved from
   the baseline checkout's Compose declaration and rejects a live Compose working-directory label
   naming the test checkout. A changed image ID by itself proves no origin: a scenario may recreate
   a branch container after the deploy. Duplicate containers and test-only services are
   checked too. The census includes stopped containers, so a stopped baseline service is named with
   its state. A failed `docker ps` or `docker inspect` is reported as a command failure, not as an
   absent service. A missing preflight census, unreadable declaration or owner fails the proof.
   Finally the proof records each chain node against the container that ran before the deploy:
   untouched, restarted during the run (`--lifecycle` restarts the stack), recreated during the
   run, or gone. It fails when the restore itself recreated or restarted a node that the deploy
   kept and the harness left as the baseline's container.

`--mode`: `targeted` (default, lean) validates the dashboard and the sync logic against the
already-synced node: `check` + `--lifecycle` (one controlled restart exercises the sync gate /
node-down failover) + `--auth-fail-closed` + `--svc-restart`, plus `--rigforge` and `--rigforge-control` when a rig is
borrowed. No full config sweep, and never a re-sync. Container restarts reload the existing chain;
monerod re-confirms the tip in seconds, but a recreated tari also has to rebuild its Tor circuits
first, which can take upward of 20 minutes ([#2455](https://github.com/p2pool-starter-stack/pithead/issues/2455)) —
`deploy_branch` waits on that before running the harness, since the harness reads the Tari panel
once. `check` is pure reads only. `matrix` is the unbounded config sweep plus destructive
phases (lifecycle + fault-injection + auth-fail-closed + svc-restart + hardening + `--subnet`, plus the same
two rig phases, all under `--safety-backup` auto-rollback). Use the
[split matrix proof](#split-matrix-proof-on-bench-ci) for full coverage on bench-ci.
The harness runs `--subnet` before lifecycle: lifecycle's uninstall removes `wallet_data` by design, so a later
subnet phase would assert the Monero payout wallet mid-rescan ([#3026](https://github.com/p2pool-starter-stack/pithead/issues/3026)).
The rig phases are gated on a borrowed miner rather than on the mode: the release runbook mandates
`targeted`, so keeping the write paths matrix-only left them out of the gate that decides whether a
release ships ([#1364](https://github.com/p2pool-starter-stack/pithead/issues/1364)). `--keep` leaves it deployed for
inspection (skips the restore). Requires SSH access to the test bench and the miner; see the
[testbench README](../../tests/integration/tools/testbench-README.md).

`--harness-arg <flag>` (repeatable) passes an allowlisted `run.sh` phase or modifier, in the order given.
This is how bench-ci's `phases` selection
runs only the named phases against a commit without a dedicated `--mode`. Hand-picked phases
replace the mode's own phases and the borrowed rig's `--rigforge --rigforge-control`, so a phase
you did not ask for cannot fail and skip one you did. The mode's scenario,
the rig identity, the pregate and the restore still run, except that `backup-only`
excludes scenarios and borrowing a rig. `--scenario <name>` alone only changes
the scenario; it keeps the mode's and borrowed rig's phases.
The canonical accepted-flag list

is the allowlist in [`validate_harness_args`](../../tests/integration/lib/harness-args.sh).
Pass `--scenario <name>` as two `--harness-arg` arguments (the flag, then the name).
Anything else is refused before any bench work, never built into a shell string from the raw value.
Not supported with `--mode check`, which runs nothing but `--check` by design. `--rotate-secrets`
requires `--safety-backup` alongside it (also selectable via `--harness-arg`).

For focused backup validation, select `backup-only` with no rig. In bench-ci, submit
`tier4-e2e` with `options.phases: ["backup-only"]` and `options.no_rig: true`.
Omit `options.mode`: bench-ci makes it mutually exclusive with `phases` or `scenario`.
The equivalent wrapper selection is
`--mode targeted --no-miner --harness-arg --backup-only`.
The wrapper still takes its canonical rollback backup,
deploys the candidate, checks readiness and restores the baseline. The candidate harness
runs only its safety backup, archive-content checks and a bounded health check.
If the stack does not recover, the existing safety recovery restores the archive
(down, restore, up). An interrupt during that recovery keeps the archive, fails the run and
can leave the stack stopped or partly restored. Recover it with `pithead down`, then
`pithead restore <archive>` using the path the run reports, then `pithead up`. It does not
apply scenarios, run lifecycle, uninstall, set up or inject faults.
The selection refuses other harness arguments, a scenario, a rig name or host, or `--keep`.
The harness uses the archive path the CLI reports, never the newest file, so a concurrent
run's archive is never used. It removes only a regular file named
`pithead-backup-YYYYmmdd-HHMMSS.tar.gz` directly in the stack's `backups/` directory. If the reported path is anything else, the run fails and removes
nothing, so check `backups/` for a leftover plaintext archive. Every failure fails the run.
An archive that fails the content checks is removed, and so is a validated archive when the
run is interrupted. An interrupt before validation completes leaves the file in `backups/` for
manual removal. An interrupt while `pithead backup` runs can also leave the stack stopped,
because the CLI stops services while it writes the archive; run `pithead up` afterwards. The archive is kept when the backup's own restart failed or the recovery
restore did not verify.

`--safety-backup` is a prerequisite modifier, not a selectable bench-ci phase or a
backup-only invocation. It adds a rollback archive before the chosen scenarios and phases;
without a scenario selection, `run.sh` still runs the scenario matrix.

`--harness-arg --sweep` runs every scenario of the sweep, the way `--mode matrix` does, without the
destructive phases: it drops the mode's single scenario, adds `--safety-backup`, and launches no
other phase unless you hand-pick one (the sweep runs first). It is the only allowlisted token
`run.sh` never sees, because the sweep is what `run.sh` does when no scenario is pinned. A single
scenario contradicts it and is refused. `--mode matrix` is unchanged: the sweep plus the
destructive phases. The sweep alone takes a little over 3 hours: the develop nightly ran its
scenarios first to last in about 3 h 10 min, and a sweep-only run capped at 180 minutes stopped inside
its last scenario, so a sweep-only run needs a cap of at least 240 minutes. bench-ci lists a commit's selectable
phases from the allowlist arm in `tests/integration/lib/harness-args.sh`, so `sweep` is a `phases` value at any
commit that carries it.

---

## Split matrix proof on bench-ci

The unbounded `mode: matrix` preset is not a supported single-job proof within bench-ci's
240-minute cap: the scenario sweep can consume the budget before the destructive phases start.
Submit two `tier4-e2e` jobs at the same full 40-hex Pithead commit SHA, using the request fields
below. For release evidence, use the frozen SHA. Each job needs `timeout_minutes: 240`; a
180-minute sweep has timed out inside its last scenario. The timeout is a budget, not a
guaranteed duration.

Run the sweep alone. It supplies its safety backup and runs every scenario without the
destructive phases:

```json
{
  "repo": "pithead",
  "commit": "<full-40-hex-sha>",
  "tier": "tier4-e2e",
  "timeout_minutes": 240,
  "options": {"phases": ["sweep"]}
}
```

Run the destructive phases separately, using the same phase list as
[bench-ci's tier description](https://github.com/p2pool-starter-stack/bench-ci/blob/main/docs/tiers.md#split-pithead-matrix-proof):

```json
{
  "repo": "pithead",
  "commit": "<full-40-hex-sha>",
  "tier": "tier4-e2e",
  "timeout_minutes": 240,
  "options": {"phases": ["safety-backup", "lifecycle", "fault-injection", "auth-fail-closed", "hardening", "subnet", "rigforge", "rigforge-control"]}
}
```

Explicit phases replace the preset's phase list, including its automatic rig phases. Select
both `rigforge` and `rigforge-control` for that coverage. Borrow a real miner and omit `no_rig`:
the mining-continuity trials in `lifecycle` and `hardening` require one. The destructive-phase
job retains the wrapper's targeted scenario instead of repeating the sweep. For a narrower PR,
select only its affected phases.

Do not combine `mode` with `phases` or `scenario`; bench-ci refuses that combination. The
candidate must advertise `sweep` and every selected phase in
[`harness-args.sh`](../../tests/integration/lib/harness-args.sh).

Neither job alone proves the full matrix. Retain both evidence blocks on the same SHA: job IDs,
conclusions, assertion rows, phase headers, skips with reasons, artifacts and restoration
evidence for the stack and borrowed miner. Require both jobs to succeed and inspect their
coverage; a timeout, failed restoration or missing phase is not a completed matrix proof.

## The config matrix

Every axis below changes a real runtime path. The matrix covers the realistic combinations and
guarantees every value of every axis is exercised at least once (the `selftest` enforces this,
and `--list` prints it).

| Axis | Values | What it exercises |
|---|---|---|
| `monero.mode` | `local` / `remote` | profile gating, RPC wiring, `status` ignoring monerod in remote mode |
| `monero.prune` | `true` (pruned) / `false` (full) | pruned vs. full display ([#32](https://github.com/p2pool-starter-stack/pithead/issues/32)), DB size |
| `monero.rpc_lan_access` | `false` (127.0.0.1) / `true` (LAN) | RPC bind address, security posture |
| `p2pool.pool` | `main` / `mini` / `nano` | `P2POOL_FLAGS`, sidechain selection |
| `xvb.enabled` | `true` / `false` | XvB tunnel/donor wiring |
| `dashboard.secure` | `true` (Caddy TLS) / `false` | Caddy config / scheme |
| `dashboard.tari_required` | `true` (blocking) / `false` | sync-gate behavior ([#35](https://github.com/p2pool-starter-stack/pithead/issues/35)/[#51](https://github.com/p2pool-starter-stack/pithead/issues/51)) |
| `network.subnet` | default `172.28.0.0/24` / a moved `/24` | the docker bridge prefix every static IP, Tor's rendered torrc, monerod's proxy IP, and the SSRF CIDR key off ([#180](https://github.com/p2pool-starter-stack/pithead/issues/180)/[#201](https://github.com/p2pool-starter-stack/pithead/issues/201)) — runs via `--subnet` (a move needs a full down/up, not a hot apply) |
| `tari.mode` | `local` / `remote` / `off` | profile gating, onion gating, the sync gate against a remote target — the [#103](https://github.com/p2pool-starter-stack/pithead/issues/103) GO verdict's operating mode; `remote` needs `--remote-tari-host`, while `off` ([#1855](https://github.com/p2pool-starter-stack/pithead/issues/1855)) needs nothing to point at and proves a machine that declined Tari still mines Monero |
| `p2pool.stratum_tls` | `false` / `true` | a live TLS handshake on the published stratum port, and that the served certificate matches the fingerprint rigs are told to pin ([#261](https://github.com/p2pool-starter-stack/pithead/issues/261)) |
| `network.tor_egress_firewall` | `true` (default) / `false` | the kernel actually acts on the rules, both directions: on the default a direct clearnet dial from a `mining_net` container is DROPPED while the same container still reaches clearnet through Tor's SOCKS; on the opt-out that dial SUCCEEDS and no rule is installed. Neither is inferable from the rendered or installed ruleset ([#270](https://github.com/p2pool-starter-stack/pithead/issues/270)/[#2059](https://github.com/p2pool-starter-stack/pithead/issues/2059)) |
| `monero.view_key` / `tari.view_key` | unset (default) / a real key | payout-confirmation wallet-rpc / tari-wallet wiring ([#381](https://github.com/p2pool-starter-stack/pithead/issues/381)/[#462](https://github.com/p2pool-starter-stack/pithead/issues/462)) — needs `IT_MONERO_VIEW_KEY` (env; the box's own real Monero view key), `IT_TARI_VIEW_KEY` + `IT_TARI_SPEND_PUBLIC_KEY`, or both; the Tari pair also sets `tari.payout_scan_birthday` to `IT_TARI_BIRTHDAY` (default 1425, the bench wallet's first known payout day) and makes the row wait up to 5400 s (a cold wallet volume replays the chain from the birthday) for the dashboard to report past Tari payouts, each precondition of that wait reported on its own terms: a Tari node that has not reached chain tip in 900 s skips the past-payout check by design with the node's reading, and a Tari wallet that never answers a gRPC scan within 1800 s fails naming that precondition, so a run that cannot reach the wait never reports it as a payout timeout ([#4031](https://github.com/p2pool-starter-stack/pithead/issues/4031)); a payout timeout itself carries the wallet reachability and node height readings — all with the wallet on the local node only ([#2731](https://github.com/p2pool-starter-stack/pithead/issues/2731)). `e2e.sh` reads all three from its own environment and passes them to the detached harness on stdin, never on the remote command line ([#2675](https://github.com/p2pool-starter-stack/pithead/issues/2675)); `remote-main-payout-confirm` runs the Monero key against a remote node (needs `--remote-monero-host`), keeps Tari off, and asserts the wallet scans the configured host with no local `monerod`, reports reachable and matching, and the dashboard marks tracking complete — a fixture payout and its alert are not bench-reachable and stay in the tier-1 and tier-3 fakes ([#2866](https://github.com/p2pool-starter-stack/pithead/issues/2866)) |

The `local-pruned-main-payout-pairs` scenario additionally runs an isolated confirmation fixture
using synthetic matching address/key pairs, separate wallet volumes and the candidate apply,
wallet services and dashboard. Its initial environment carries only the synced nodes’ provisioning
identities; apply renders the fixture’s bindings, data paths and fresh wallet passwords from its
private configuration. It checks near-tip creation, caught-up card recovery and reopening
the retained wallet after reverting the pair. It leaves the mining stack’s payout configuration
unchanged and needs no private view-key input. Select that scenario with the `lifecycle` phase
and `no_rig: true` for its bench-ci proof; the required safety backup runs automatically.

### What each scenario asserts

- Expected containers up, unexpected absent. Every service for that config is running and
  healthy; in `remote` mode there is no `monerod` (and, independently, no `tari` whenever
  `tari.mode` is anything but `local` — `remote` OR `off`, since the bundled node is gated on
  `local`, not on the absence of `remote`); `wallet-rpc`/`tari-wallet` appear only when their
  view key is set.
  Presence is decided by `service_present`, which matches a compose service name as a whole
  line and never as a substring ([#1478](https://github.com/p2pool-starter-stack/pithead/issues/1478)).
  That distinction is load-bearing: `tari` is a prefix of `tari-wallet`, so a substring match
  would report a stopped `tari` as running whenever the payout-confirm container is up.
- `pithead status` exit code: `0` for a healthy config.
- p2pool actually reached the Tari node over gRPC ([#1397](https://github.com/p2pool-starter-stack/pithead/issues/1397)). p2pool's merge-mining
  client emits three lines at startup and only one of them says anything about Tari:
  `MergeMiningClientTari tari://<host:port> uses chain_id <id>`, because p2pool cannot know the
  chain id without a successful call to the node. The other two, `event loop started` and
  `worker thread ready`, are local — they prove the object was constructed and its threads spun.
  On the live stack they landed about 175 milliseconds before the chain-id read, so a row keyed on
  either would pass with Tari unreachable. That case is its own verdict, `local-only`, and with
  complete startup evidence it fails: the client is up and Tari is not answering. Nothing
  else at any tier watches this leg — `fakes/test_contract.py` looks like it does and does not,
  since it drives the dashboard's Tari client while merge-mining is a third-party binary's own
  gRPC. Two properties of the signal shape the read. It is startup-only: the three lines landed
  within about 17.5 seconds of the container starting, at positions 68, 69 and 71 of a log that
  had reached 83,070 lines after 30 hours (one sample), so a `--tail` read cannot contain them.
  The probe waits up to 120 seconds, polling every 2 seconds, for the current container's
  chain-id signal. Reads start at that container epoch, without a first-lines cap that could
  hide delayed client creation after Monero RPC retries. The epoch is checked across the
  capture and again before a pass; a restart discards the stale observation without extending
  the deadline. Log-read errors fail separately from an exhausted readiness window.
  If no round-trip is found, the oldest retained timestamp is compared with the same container's
  start time. A gap greater than 60 seconds is a conservative heuristic for lost startup evidence,
  not proof of rotation; a delayed first log line beyond 60 seconds is treated the same way, while
  the exact 60-second boundary and a rotation that leaves a gap of 60 seconds or less still fail.
  When evidence may be lost, a fresh chain-id line from the last 60 seconds can pass the row.
  Without that proof, including when the fresh read fails or contains only local client lines,
  the row counts as `missing` with the evidence-loss reason. Both fallback observations are
  checked against the original container epoch. Log retention is unchanged. The log is
  ANSI-coloured with the escapes mid-line, between the client name and the endpoint, so a pattern
  written against the rendered text matches nothing at all, silently — a probe that always reports
  an absence looks exactly like a working one until the day it matters. The escapes are stripped
  before matching, and the self-test carries that control fired in both directions: zero matches on
  the captured bytes, one after stripping. The capture is read before the caught-up predicate, and
  that order is itself an assertion ([#1597](https://github.com/p2pool-starter-stack/pithead/issues/1597)). `monero_caught_up` answered, at the time, with one bit that could
  not separate a node that is behind from an RPC that could not be answered at all: its `curl`
  discards stderr, so an unreachable host, a refused connection and a 401 alike leave the empty
  body that `jq` reads as not caught up.
  ([#1605](https://github.com/p2pool-starter-stack/pithead/issues/1605) has since given the
  predicate three answers — `0` caught up, `1` answered and behind, any other rc could-not-ask,
  the open top end so that `rx`'s own ssh failure at `255` cannot be reported as a node that is
  behind. The merge-mining leg still treats both nonzero doors alike, deliberately, and the
  ordering below is what makes that honest rather than the predicate's precision.)
  Asked first, that bit decided the whole leg, and a stack
  whose merge-mining client was up and reading chain_ids would have been booked as an accepted
  hole for as long as a credential stayed broken — a state this repo has recorded lasting a day.
  Any `MergeMiningClientTari` line is itself proof that monerod caught up, since p2pool builds no
  client until the header download succeeds, so the log settles what the RPC could not. The leg
  takes the prerequisite skip only when startup evidence is not classified as lost and the
  window was read and held no such line: p2pool then built no client, the
  download did not complete, and no input to this harness would create the signal, which is what
  earns the counted `by-design` class rather than the predicate's bit. Reading the capture first moves a case
  out of the skip ledger into a pass or a fail. The one exception is the evidence-loss fallback
  above, which can turn a would-be fail or a `by-design` skip into a counted `missing` skip when
  startup evidence may be lost. Only the matching
  lines cross the wire: at most 200 recent matching lines plus the latest chain-id line,
  each clipped to 2048 characters. Each log read has a 15-second timeout. The container's argv
  line — carrying both wallet addresses, the RPC credential and the onion — stays out of the capture.
  This whole leg only runs when `tari.mode` is `local` or `remote`: `off`
  ([#1855](https://github.com/p2pool-starter-stack/pithead/issues/1855)) renders no merge-mine
  arguments to p2pool at all, so no client is ever built and there is nothing to round-trip — a
  counted `by-design` skip, not a failure ([#2323](https://github.com/p2pool-starter-stack/pithead/issues/2323)).
- Dashboard reads live state. Each required-Tari verdict polls fresh `/api/state` observations
  for up to 300 seconds at 10-second intervals and passes the successful `done` observation to
  the sync assertion. A deadline without `done` fails, including when another scenario saw
  Tari synced earlier; an earlier cached dashboard sample cannot decide this row.
  `/api/state` is reachable; Monero is synced (`done`); pruned/full
  display matches `monero.prune` ([#32](https://github.com/p2pool-starter-stack/pithead/issues/32)); the sidechain `pool.type` matches `p2pool.pool`.
- The Monero node's ZMQ endpoint is a live ZMTP publisher. A ZMTP handshake against the node's ZMQ
  port succeeds and the peer advertises a publisher socket type ([#1497](https://github.com/p2pool-starter-stack/pithead/issues/1497)). The row is
  named for what the handshake proves, which is narrower than "publishes block notifications": a
  node whose publisher is bound but permanently silent answers it exactly as a live one does. A
  second row closes that case: it subscribes and waits for the peer to actually send something,
  which a silent publisher never does. Its loopback fixture sends a bounded data frame or stays
  silent, proving the real probe accepts the former and rejects the latter without a transaction,
  payout, chain event, or bench configuration change. That fixture proves protocol sampling only;
  the tier-4 row separately proves the configured node answers the same probe. The budget is
  90 seconds, and the sample behind that figure is part of it — time-to-first-message against the
  live node over eight samples ran 0.3, 1.5, 1.8, 3.3, 4.5, 5.6, 16.0 and 26.5 seconds, and the
  first three would have justified a 30-second budget that the tail turns into a flaky red. It is
  a ceiling rather than a cost: the read returns on the first byte. The 90-second budget still is
  not proof against a quiet chain: monerod's ZMQ pub fires only on a new block, a new mempool tx,
  or a template update, never on a timer, so a fully healthy publisher on a chain with none of
  those inside the window has nothing to send ([#2705](https://github.com/p2pool-starter-stack/pithead/issues/2705)).
  A bare "silent" verdict there cannot tell that node apart from a genuinely dead one. The row
  corroborates with a witness the probe itself cannot see: monerod's own `get_info` height and
  mempool size, sampled once before the probe starts and once after it returns. Only when a
  "silent" verdict comes back next to two IDENTICAL, successfully-read fingerprints does it
  downgrade to a warn — the chain provably did not move either, so the silence proves nothing about
  the publisher — and the row stays a **warn**, not a pass or a fail, the same non-counted verdict
  class `pool.type`'s Unknown reading uses for "known ambiguous, not a defect". A fingerprint that
  moved while ZMQ stayed silent is left exactly as
  red as before: that combination is the real defect #1497 exists to catch, and an unreadable
  fingerprint (RPC itself unreachable) cannot corroborate anything, so the original verdict passes
  through unchanged rather than being waved through on missing evidence.
  The block-notification row separately subscribes to `json-minimal-chain_main` and waits up to
  900 seconds for a complete ZMTP message. It validates the exact topic and JSON payload:
  a nonnegative integer `first_height`, a 64-digit hexadecimal `first_prev_id`, and a nonempty
  `ids` array of 64-digit hexadecimal block hashes, matching
  [Monero's publisher](https://github.com/monero-project/monero/blob/v0.18.4.3/src/rpc/zmq_pub.cpp).
  Short and long frames are bounded to 64 KiB. Partial, multipart, malformed and unrelated
  messages cannot pass; silence and failed observations fail the row rather than skip it.
  The 900-second ceiling allows time for a new block; a healthy node can still fail this
  observation if no block arrives within the window. Each invocation observes the configured
  endpoint anew and returns as soon as it receives a valid notification. This is a separate
  assertion from "Monero is synced" because the sync check cannot fail for a node that can never
  publish: an `--offline` monerod reports `status: OK` with `target_height: 0`, which satisfies
  both halves of the caught-up predicate. Nothing downstream covered the gap either — p2pool's
  healthcheck is a TCP connect to its own stratum port — so a ZMQ-dead node brought the stack up
  green and starved p2pool with nothing able to notice. A bare TCP dial does not close it: a
  docker-published port with nothing behind it accepts the connection in `docker-proxy` itself and
  answers a dial with rc 0. Measured on one host, four targets: the live node and the
  published-but-dead port were indistinguishable to a dial (both rc 0) and separated by the
  handshake; the live node and a permanently silent publisher were indistinguishable to the
  handshake as well, both answering `ok … XPUB`, which is the pair the subscribe row separates.
  Real nodes advertise `XPUB` rather than `PUB`; both are accepted.
  The probe bounds its own connect ([#1500](https://github.com/p2pool-starter-stack/pithead/issues/1500)). `timeout` cannot wrap a shell
  redirection, so the opening `exec` inherited only the kernel's SYN-retry deadline. A closed port
  answers with RST in about 2 ms, which is why this stayed hidden; a filtered or black-holed host
  produced no verdict at all until the kernel gave up, far past the probe's budget. Measured
  against a black-holed address on a 3-second budget: 15 s and empty output before, 3 s and a
  named verdict after. A filtered host is reported as `connect-timeout`, kept apart from
  `connect-refused` on purpose — a refusal is an answer and points at the port, a timeout is the
  absence of one and points at a firewall, a partition or the wrong address.
- End-to-end mining. Workers are online (`proxy_workers >= --workers`), stratum has connections,
  and total hashes are accumulating ([#28](https://github.com/p2pool-starter-stack/pithead/issues/28)).
  With a reserved rig, mining assertions on and the runner's recovery hold, the borrowed rig's
  credential follows the live stack ([#4371](https://github.com/p2pool-starter-stack/pithead/issues/4371)).
  After a scenario that sets `p2pool.stratum_password` is applied, the controller writes the stack's
  password into the rig's pool entries whose address is exactly the bench host and the `STRATUM_PORT`
  in the stack's `.env`. When no entry has that address, it writes nothing and the run stops. When
  the stack serves stratum TLS, it also turns TLS on in those entries and pins the fingerprint from
  `.env`. It refuses to send the credential when that fingerprint is not a 64-character hex
  SHA-256. Other pools, including a fallback whose hostname only contains the bench's, keep their
  own settings. When the rig already holds the same credential, nothing is rewritten or restarted.
  The controller acknowledges once the config is written, read back and the miner service is active.
  The scenario's own worker and hash rows then judge mining. The rig keeps the credential through
  consecutive password scenarios. The first scenario applied without a password has the controller
  restore the rig's pre-rotation config. If the scenarios end with the rig still rotated, the
  harness re-applies the baseline config and restores the rig, so RigForge control, lifecycle and
  later phases start with a matching proxy and miner. If the baseline write, its apply or the
  return to status OK fails, the harness records a failed row, still restores the rig, and skips
  those phases with the reason. The same skip applies when the rig's restore is not verified. A restore is
  requested even when the rotation was not acknowledged, and a restore with nothing to undo is a
  verified no-op.
- Posture propagated. `MONERO_RPC_BIND`, `DASHBOARD_SECURE`, `XVB_ENABLED`, and `TARI_REQUIRED`
  in `.env` match the config; the Caddyfile uses the right scheme.
- Deploying scenarios exercise LAN guard recovery; `--check` does not run this battery.
  LAN ports take LAN sources only (`local-pruned-main-rpclan` row, which turns on all three
  `*_lan_access` switches). Each published node port is dialled from a network namespace on a veth
  to the host: from `198.51.100.2` the dial must fail, from `10.254.254.2` it must connect
  ([#2616](https://github.com/p2pool-starter-stack/pithead/issues/2616)). With the boot marker
  still present, the row stops `pithead-lan.timer` (waiting until the check service is inactive or failed, never while it is activating) so the flush
  cannot race a legitimate marker removal, flushes the live rule, proves the marker is intact and
  the non-private dial opens, then restarts the timer and waits, from that start, for it to
  invalidate the marker and close each port within its check interval
  ([#2846](https://github.com/p2pool-starter-stack/pithead/issues/2846),
  [#3034](https://github.com/p2pool-starter-stack/pithead/issues/3034)). `up` restores the nodes.
  Before testing boot recovery, the crash leg sends SIGSEGV (SIGKILL fallback), retains
  the nonzero-exit assertions and polls for a running node within the same 180-second
  deadline. `lan-crash-<node>.*/observations.log` records UTC samples before injection, after the
  exit observation and during recovery polls. The node selected for the missing-rule
  control receives a `before-negative` sample in its own observation file. Samples
  retain only node running/exit/OOM state, Docker start/finish timestamps and restart
  counts, plus the LAN timer/check service states, results and numeric service execution
  timestamps. Timer trigger and next-elapse timestamps are not retained. The marker
  observation is separate from the existing live-rule assertion.
  Each diagnostic command has a three-second bound (one-second hard-kill grace), reduced
  to the remaining recovery time, and at most 8 KiB of input and 32 allowlisted lines
  per sample are retained. Failed or oversized captures report unavailable; discarded
  fields mark a capture as filtered. Raw errors,
  environment values and journal messages are excluded. These are sampled observations,
  not a complete event trace; a later PASS does not explain an earlier failed window.
  A diagnostic storage failure records a failed row and continues the existing controls.
  The missing-rule negative control and subsequent `up` recovery remain required.
  The row then strips the
  rule as a reboot does, checks that the non-private dial now connects, runs
  `pithead-lan-guard.service` before `pithead-egress.service` on the bench, verifies the live
  Tor-egress verdict, and dials again: non-private refused, private through
  ([#2749](https://github.com/p2pool-starter-stack/pithead/issues/2749)). Then it stops the nodes,
  strips the rule, makes the guard's iptables step fail with a runtime drop-in, and applies
  dockerd's boot restore by each node's restart policy: the nodes stay stopped, every non-private
  dial is refused, and doctor names the hold. Then `docker compose start`, `docker compose up
  --no-deps` and `docker start` are run on the nodes: each node exits 78 and every non-private dial
  is still refused. `./pithead up` recovers, and the dials are checked again. Last, with the nodes
  running, `remove_lan_guard` refuses and the rule stays live.

  Private-source LAN probes wait for the actual wire-level connection, since `up` and the crash
  timer start containers before Tari opens gRPC. After an initial closed dial, save a snapshot
  and poll the same source/port every five seconds with a 240-second deadline, matching the
  existing onion listener readiness budget. A port that stays closed still fails its original
  row. Before the boot-rule flush, require the private listener while the guard is still live.
  Unguarded controls and negative-source isolation probes remain immediate, so readiness
  cannot race the timer stopping an unguarded node. No failed row becomes a skip.
  The transcript records readiness elapsed seconds and the final result.
  Initial and timeout samples are saved before the next recovery action under
  `results/lan-guard/probe-<port>-<sample>.*` and mirrored with the `lan-guard diagnostic:` prefix.
  Each records the node's running state, exit code, restart count, network-namespace listener
  presence, guard verdict and the LAN check unit's load state, last result, exit code and
  monotonic start/exit timestamps. Each read has a three-second bound; each capture has a
  25-second bound and an 8192-byte cap, separate from the readiness deadline. Only fixed
  labels, booleans, numbers and unit-state values are retained; raw socket output, logs,
  identities and command errors are omitted. Unavailable reads and failed artifact writes
  are explicit. `selftest-lan-guard-evidence.sh` checks delayed readiness, the closed-port

  deadline, capture ordering, privacy and failed reads/writes without a stack.

  Before a deploying run takes a backup, captures wallets or deploys, the wrapper records the pre-run existence of the egress

  boot unit and timer, both LAN boot units and the LAN timer. Each `systemctl` read has a
  three-second timeout and one-second termination grace. Only a readable unit establishes
  presence; only a successful `LoadState=not-found` read establishes absence. Unknown state
  refuses deployment without running the restore mutation. Restoration stays disarmed during
  capture, so interruption also leaves the baseline untouched. Read-only `check` still assesses
  the live stack. Fixed diagnostic classes distinguish transport failure, failed systemd reads,
  unsupported load states and unavailable probe output; raw unit text and stderr are discarded.
  The restore proof checks each saved variable against its capture record before any unit
  removal, distinguishing missing capture evidence from state changed after capture. It restores
  `pithead-lan-guard.service` and `pithead-lan-hold.service` plus `pithead-lan.timer` and its check
  service as it does the egress units: a unit the run added is removed and checked absent,
  including from the wants of `docker.service` and `multi-user.target`;
a pre-existing one is kept.
  `tests/integration/selftest/selftest-restore-unit-capture.sh` covers failed reads, record loss,
  diagnostic privacy, interrupted capture, pre-mutation refusal and read-only assessment through
  the wrapper's real functions. Its isolated preflight fixture stubs both check and pregate
  evidence cleanup helpers so each path reaches the unit-state capture boundary.
  Its scratch directory uses `mktemp`'s platform default when `TMPDIR` is unset; a failed
  directory allocation stops the selftest before it writes fixtures.
  Historical unknown state remains unknown; current unit metadata cannot reconstruct it.
- Node onions follow the node. The Monero and Tari hidden services are each published only when
  their own mode is `local` ([#103](https://github.com/p2pool-starter-stack/pithead/issues/103)).
- Stratum password and TLS client controls run in the two `*-stratum-tls` scenarios (#3078).
  The Connect-a-miner card supplies the password, port and fingerprint. Fixture setup logs in
  without submitting shares and disconnects, retaining a proxy-owned worker row with numeric
  zero connections and accepted shares. Wrong and omitted passwords must receive explicit
  refusals for 120 seconds with no job or active connection and no accepted-counter change.
  A fingerprint with one nibble changed must fail before login; the correct pin and cleartext
  must both receive jobs on the same port. On the appliance, the shipped XMRig additionally
  proves explicit password and fingerprint errors and a new accepted share in each positive
  arm. Authenticated scenarios require the runner-owned credential handoff and exact restore
  for borrowed miners. The appliance's own miner needs no borrowed-rig transport: before
  applying configuration, the harness requires `local_miner.enabled=true`, no borrowed-rig
  name or host, and successful appliance identification. Mining assertions remain enabled.
  Missing miner configuration or failed identification retains the credential transport guard.
  Channel selection requires a successful, explicit appliance or DIY result; CLI source,
  transport and unknown-result failures fail the control before either probe runs.
  An unconfigured XMRig password defaults to `x`; the raw probe separately omits the
  password member. Test credentials and miner logs stay in a private temporary directory,
  using XMRig's `log-file` setting: its console logger emits nothing when stdout is a regular
  file. The test terminates and reaps its miner before removing that directory.
- The Tor-egress firewall is enforced, both directions
  ([#270](https://github.com/p2pool-starter-stack/pithead/issues/270)/[#2059](https://github.com/p2pool-starter-stack/pithead/issues/2059)).
  Each row dials a real clearnet IP directly from a `mining_net` container, bypassing the app's own
  SOCKS config, and asserts the outcome its config calls for. With the firewall **on** (the default)
  the dial must be DROPPED, and the same container must still reach clearnet *through* Tor's SOCKS —
  that second dial is the within-row control, without which a DROP and a bench with no route to the
  internet are the same observation. The control gets up to three attempts, with retries isolated by SOCKS username,
  because one stream through a random exit fails now and then; the DROP dial stays single-shot,
  because a timeout is its expected result ([#2619](https://github.com/p2pool-starter-stack/pithead/issues/2619)). On the `network.tor_egress_firewall=false` row the dial must
  SUCCEED and no `pithead-tor-egress`-tagged rule may be installed. Every other firewall leg here
  checks state, not effect: `assert_egress_posture` samples the public connections the apps *chose*
  to make, excluding the firewall's four accepted non-public ranges. A failure retains each remote
  address and its poll count in the harness output; a clean sample still reads clean on a fail-open
  box whose apps are all correctly Tor-configured. `verify_tor_egress_firewall` compares the
  installed ruleset to the applier's own render. Rules can
  be installed, canonical, and in a chain no forwarded packet traverses — which is exactly how the
  appliance shipped fail-open. This suite covers the Docker/`DOCKER-USER` backend; the
  podman/netavark backend's live coverage is `tests/os/appliance-egress-leg.sh` in the KVM battery.
- Per-purpose SOCKS credentials isolate Tor circuits
  ([#4209](https://github.com/p2pool-starter-stack/pithead/issues/4209)/[#4324](https://github.com/p2pool-starter-stack/pithead/issues/4324)).
  Right after the dial pair, `assert_purpose_circuits` runs `tests/integration/lib/purpose-circuit-probe.py` inside the
  dashboard image on `mining_net`. For the `health` and `notify` purposes it builds each proxy with
  `purpose_proxy` and reads the exit address from `https://1.1.1.1/cdn-cgi/trace`. The row passes only when
  both purposes answer, the addresses differ and the probe prints its own verdict line. It proves the
  helper-built credentials get separate circuits on a live Tor; each product caller's wiring is
  covered by its own unit tests. Two circuits can share an exit relay by chance, and a Tor that was
  just restarted can take longer than one 30-second fetch to build the first circuit for a new
  credential, so on a collision or a purpose that gets no answer the probe retries with fresh
  `-2` and `-3` purpose labels (three attempts in all) before failing. The probe prints only the
  label and address family, never an address or a credential.
- Payout confirmation is live (the view-key row only). `PAYOUT_CONFIRM_ENABLED`/
  `TARI_PAYOUT_CONFIRM_ENABLED` in `.env` match the config, and the dashboard's own
  `earnings.confirmed.enabled`/`earnings.tari_confirmed.enabled` flags read `true`
  ([#381](https://github.com/p2pool-starter-stack/pithead/issues/381)/[#462](https://github.com/p2pool-starter-stack/pithead/issues/462)). Both real
  wallet summaries must report `reachable=true` and `address_match=true`; the Tari wallet's
  gRPC healthcheck must succeed with scan grace disabled and clear its first-scan marker. A real
  confirmed payout needs days of chain time no e2e run has, so that total staying `0` is expected
  and not asserted otherwise — only that the feature is genuinely ON, not just configured.
- Idempotency. A second `apply -y` with no change is a clean no-op.
- Secrets preserved. The proxy token and onion addresses are unchanged across every apply.

### Lifecycle + failover (`--lifecycle`)

For one representative config:

- The wizard-defaults probe saves the configuration active on entry and restores it after both successful and failed trials. Restore push, apply, or health failure fails the probe. Malformed payout retries must preserve the valid addresses; mismatch diagnostics report only boolean results and omit both expected and generated payout values. A non-zero `pithead setup` exit keeps the command's redacted output as `cli-defaults/setup.log` in the results directory and prints its last 60 lines. This preserves the preceding scenario's selected pool for the sidechain-change assertion. The outer lifecycle still restores and verifies the original pre-run baseline and secrets exactly.
- Encrypted reset recovery saves the original configuration bytes in owner-only scratch storage before making a separate candidate-schema fixture. It copies only supported keys already present in the baseline, leaves missing keys absent, and refuses to drop any wallet or payout field, including a field set to null or false. Candidate apply stamps the synthetic configuration before its new encrypted backup is created; no original backup is relabelled. Interruptions continue through the existing destructive-phase safety backup and runner restoration. Every normal return, including a failed recovery, applies the saved baseline, reinstalls its exact bytes after apply has stamped any legacy configuration, then starts the stack and requires matching bytes and secret fingerprints plus consecutive healthy status reads within 240 seconds. Unverified cleanup fails the row and retains the private recovery copy outside artifacts. `reset-restore.fixture.json` records validated numeric candidate and applied fixture version stamps, plus the original baseline stamp or null when it is absent or invalid, and refuses an unstamped fixture before backup. Fixture apply and cleanup output are retained in `reset-restore.fixture-apply.log` and `reset-restore.cleanup.log`; restore and startup keep their separate logs. The newer-backup refusal remains covered by `tests/stack/config/version.sh` and the retained failing lifecycle job 2889.
- On an appliance with local mining enabled, reset recovery binds the nonempty online worker set
  before backup, including the host miner identity read from its deployed configuration. After
  encrypted restore and `up`, it requires that set to reconnect within 480 seconds and each worker
  to advance its accepted-share counter within another 600 seconds after reconnection. Bounded unit-state snapshots before reset,
  before `up` and after recovery are retained before any later cleanup. Disabled local mining,
  DIY and explicit mining opt-outs retain counted by-design skips for this appliance assertion.
- Reset recovery checks its captured reset output for both failed-shutdown warnings and polls an all-state project census for up to 60 seconds until it is empty, before the configless `down`.
Engine or log-read errors fail these guards on both DIY and appliance channels. A census timeout includes the last remaining container IDs in the failure detail, or `unreadable` when the last census returned no output after an engine error.
- `restart` brings the stack back healthy (two consecutive `status` → `0` reads with unchanged
  container StartedAt and RestartCount), and backup → restore must do the same before a later fault-injection phase can run. One exception keeps coverage: when the reset-restore refusal row fails with a non-zero restore exit and no configuration file written, the stack is untouched, so the lifecycle phase still fails but fault-injection runs (#3342).
  On the appliance, reset recovery first waits up to 300 seconds for a running wizard and
  a setup page served to the harness host. After restore/up, auth recovery and setup after
  uninstall, web ownership rows require the wizard container to disappear within 60 seconds,
  Caddy to become healthy within 60 seconds and keep the same Id, RestartCount and StartedAt
  for another 60 seconds, and the configured web route to return 401 with auth or 200 without
  auth. Appliances always require 401. A setup page or failed request fails the row; failures
  print listener state and the last 40 Caddy log lines.
  `lifecycle-gate.log` samples the reset marker, persisted `miner_released` boolean and running
  mining services before the wizard-defaults workload, after its startup and around its entry-config
  restore apply, before/after restart, around setup/up/apply connection probes, around the
  missing-image down/up and before the source-image fixture. Each target command has a
  10-second TERM deadline plus a 2-second forced-kill grace; unreadable state is explicitly
  unavailable. The snapshot query is read-only and retains no other database values. These samples diagnose re-holds; healthy status alone
  does not establish a released sync gate or prove running miners.
  Source-image initialization failures report a fixed stage in `source-image-reconcile.log`,
  including failures before the cleanup trap can be armed. The real image mutation, guarded
  recreation, immutable image/Compose-owner assertions and cleanup remain binding.
  The restore must also return every wallet, proxy, dashboard, RPC, and onion secret category
  exactly, the same per-category comparison a safety rollback makes. The existing-install
  restore fixture backs up energy cost 0.123, applies 0.789, then runs `down`, `restore`,
  and `up`. Both `/api/config` and `/api/state` must return 0.123 within 120 seconds,
  without a post-restore `apply` or restart. The fixture runs before the Tari enable trial,
  restores its original configuration on exit, and also runs in the KVM reset phase.
  Before Tari can run, the lifecycle wrapper checks the original config hash, secret
  fingerprints and Tari mode, then requires the stack to become healthy within 240 seconds.
  A failed probe or restoration stops lifecycle; Tari retains its own fail-fast return.
  The later config-reset recovery sequence runs unchanged after a successful Tari trial.
- Before the missing-image and source-image fixtures, an `apply` changes the sidechain,
  recreates only the affected containers and preserves every wallet, proxy, dashboard, RPC,
  and onion secret category; unreadable or changed fingerprints fail the transition. The dashboard reflects the new pool; then it's reverted. The starting pool
  comes from the deployed config after the preceding scenario and lifecycle probes,
  checked against its rendered flags. An omitted `p2pool.pool` means mini, so the
  alternate is main. Active main and nano pools switch to mini; active mini switches
  to main. The apply must return healthy and render the alternate flags before the
  transition passes; dashboard classification retains its bounded peer-lag verdict.
  The local-node fault and bounded recovery run next. A failed recovery stops the phase before
  either image fixture can mutate the stack; remote-node scenarios retain their by-design skip.
- Node-down failover ([#31](https://github.com/p2pool-starter-stack/pithead/issues/31)):
  stop `monerod` → `status` returns non-zero (node down) and the dashboard rejects workers
  (stops `xmrig-proxy`) → start `monerod` → workers readmitted → `status` → `0`.
- Uninstall → setup round trip ([#2379](https://github.com/p2pool-starter-stack/pithead/issues/2379)):
  the stack is stopped, every kept path (each `*_DATA_DIR`, `config.json`, `backups/`) is
  snapshotted, and `uninstall -y` must leave that snapshot identical, with no allowed writes. Files
  up to 64 MiB are compared by sha256. Larger files (the chains' LMDB) are compared by inode, size,
  mtime and ctime, because any write moves the last two. Uninstall must also remove the three
  named volumes, the derived state dirs and `.env`. The wallet-volume fixture reports the last 15
  redacted Compose lines as at most 2000 printable characters in one failure-detail line. Terminal
  sequences are removed before redaction; lines with other non-printable bytes are dropped. It creates
  that volume only with a local Tari node; remote Tari mode records a `by-design` skip because
  `tari-wallet` depends on the absent local `tari` service. A `setup`
  with the `missing` pull policy must
  then return healthy on the same chain files and the same Monero onion address.

After the pool-change and node-recovery proof, the missing pinned-image fixture requires the
socket-proxy declaration and existing image before stopping the stack. Its `up`, fetched image,
proxy state and bounded healthy status assertions remain binding. The following source-image
fixture reuses `assert_mining_probe_ready`: both P2Pool and xmrig-proxy
must be running for two consecutive samples, five seconds apart, with a 1500-second
readiness deadline. Each Docker probe has a 10-second TERM deadline and two-second
forced-kill grace.
The wizard-defaults entry-config restore apply can legitimately reset the gate when it changes the
required Tari mode; healthy status alone does not establish mining-service readiness.
A failed prerequisite records a binding failure and still executes every image assertion.
The fixture retains the original image under a temporary tag, builds a label-only
`xmrig-proxy` image while the old container stays running, then calls the upgrade image
reconciler. The regression requires guarded recreation,
the declared immutable image ID and checkout Compose owner, and restoration of the original
image before later phases. Cleanup removes the fixture image and temporary tag after restoration.
Redacted output is saved in `source-image-reconcile.log`. The outer
restore still verifies every baseline image and Compose owner. The full `upgrade` command
(which rebuilds all images) remains part of the [release](releasing.md) staging smoke test.

### RigForge control (`--rigforge-control`)

The dashboard↔RigForge WRITE surfaces that only a real rig with its `:8082` control API opted in
can prove — the tier-2 fake covers the `:8081` read only. It derives the temporary control config
from the just-proven scenario. A failed read or non-object configuration stops the phase before
any configuration write or control leg. It then enables `dashboard.control` and pins the borrowed rig in
`workers.list[]` (#506; its token seen inside the container only as the
`{"__secret__": true}` sentinel, [#440](https://github.com/p2pool-starter-stack/pithead/issues/440);
the deprecated `dashboard.workers[]` fallback was removed in 2.0.0 (#1832), so a baseline still
carrying that key is migrated to `workers.list[]` before the legs run). Missing inputs are recorded
as `[missing]` rows, while permanent safety refusals are recorded as `[by-design]` rows. If the
selected rig's enriched feed does not appear within the existing 120-second wait, the phase retains
the final poll's selected-worker presence, status, API/adoption verdicts and report freshness in
`rigforge-control.selected-rig.json` before restoration. It also retains fixed failure-class counts
from the selected rig's dashboard probe warnings in `rigforge-control.probe-classes.json` (at most
200 log lines, 64 KiB and a five-second read, covering the last ten minutes). These records omit
worker names, addresses, credentials, raw response bodies and raw log text; an empty class list means
no matching warning was observed, not that the probe succeeded. An HTTP 200 summary with a
non-object body is classified as `invalid-body`, rather than a generic HTTP response. Selection
matches the dashboard’s Python representation of the worker name, including apostrophes and
escaped backslashes, without restricting accepted names. Ordinary warnings use the full name.
The two credential warnings use the producer’s normalized name and resolved probe endpoint
(normalized-name descriptor first, then connecting-address fallback). Credential counts require
the actual selected worker to be present in the final poll and to be the unique match for its
normalized identity and endpoint. An absent selection, ambiguous shared identities or unavailable
state omit credential counts; ordinary full-name warnings still match. Identity correlation has
a five-second bound; raw correlation state stays in memory
and is never written to an artifact. Classification follows the producer’s failure or exception
prefix. Worker identity, host, URL, embedded exception text and remedy hints
(including periods) do not supply failure-class keywords.

The control legs cover:

- Read with a populated masked descriptor ([#514](https://github.com/p2pool-starter-stack/pithead/issues/514)):
  `api_ok` and the enriched feed still resolve — the guard for the v1.5.2 regression, where the
  masked sentinel was stringified into the `Bearer` header and every `:8081` probe returned 401.
- Editable + reversible edit ([#508](https://github.com/p2pool-starter-stack/pithead/issues/508)/[#513](https://github.com/p2pool-starter-stack/pithead/issues/513)):
  Worker Inspect reports the rig `editable`, and a `max_temp_c` nudge applied via
  `/api/control/worker-apply` lands on the rig's `/status` and is recorded in the per-worker
  history, then reverted.
- The remaining driven writable key, `watchdog_interval_min`
  ([#1236](https://github.com/p2pool-starter-stack/pithead/issues/1236)): RigForge v1.10.0 serves
  the rig's own effective writable config on the enriched feed, and the dashboard re-exposes it at
  `GET /api/worker`'s `.rig_config` — the same values the Worker Inspect editor prefills from. So
  the leg reads the original off the rig itself, derives a probe one minute away from wherever it
  sits (inside RigForge's 1–1440 range), asserts the **rig** reports the new value, and restores.
  No new environment variable or port is needed. The restore runs whatever the assertions said, so
  a mid-leg failure cannot strand a borrowed rig on a probe value.
- **Three writable keys are deliberately never driven, and this is a decision rather than a gap.**
  `autotune` would start a real tuning run — it moves hashrate and thermals and may not settle
  inside the leg. `watchdog` would remove thermal protection from a rig mining at its temperature
  ceiling. `DONATION` cannot be probed at all without donating: every fleet rig runs `DONATION` 0,
  so the only probe left from the rig's own value points upward, and any nonzero `DONATION` sends
  the borrowed rig's dev fee to XMRig's wallet instead of the owner's — test hash goes only to
  owner wallets ([#4184](https://github.com/p2pool-starter-stack/pithead/issues/4184)). The
  `DONATION` write path stays covered against the fake worker (`tests/integration/fakes`) and by
  the no-control-header refusal the `rigforge` read legs drive.
  Each refusal has its own `[by-design]` leg row. `pools` cannot be round-tripped from the
  rig's own reading at all: RigForge serves a
  stored `pass` or `tls-fingerprint` as the `{"__secret__": true}` marker and never the value, and
  the dashboard drops the marker again on the way back, so the value that comes back is lossy — and
  `pass` is the stack's stratum password
  ([#113](https://github.com/p2pool-starter-stack/pithead/issues/113)), which the proxy rejects a
  login without. The marker does let the harness tell "this rig has no password" (no `pass` key)
  from "a password is stored here", but RigForge restores a stored password only for an entry whose
  `url` and `user` still match what the rig holds, and a probe moves the URL. Writing the rig's own
  reading back under a probe would silently strand a borrowed miner on password `x`.
- `pools`, the operator-supplied route (the repoint-your-hashrate key): the harness has no
  credential-bearing reading of a rig's pools to restore. The rig's own reading is lossy (above),
  and the dashboard's record of what it last pushed (`GET /api/worker`'s `.last_applied.pools`)
  goes through the same credential strip, so it carries no `pass` either
  ([#113](https://github.com/p2pool-starter-stack/pithead/issues/113)). The leg therefore never
  reads either one: it applies `IT_RIG_POOLS_PROBE` and treats that probe as the value to restore
  ([#2470](https://github.com/p2pool-starter-stack/pithead/issues/2470)). By contract the probe
  is the `pools` value the operator has attested this rig is to keep running, carrying a `pass`.
  pithead treats `pools` as opaque passthrough, so a guessed value risks a real `rejected` instead
  of proving the round trip. The rig is left on the probe: one confirmed apply is the round
  trip. The rig answers `accepted` and applies asynchronously, so the leg settles the apply instead
  of reading the dial-time status
  ([#2407](https://github.com/p2pool-starter-stack/pithead/issues/2407)): it waits for the rig's
  own `.rig_config.pools` to carry the probe's pool URLs (the URLs, because the credentials never
  reach that surface), then for the change's per-worker history row to turn `applied`. The row is
  the verdict that counts once an earlier run has left the rig on the probe, because the URLs then
  match before this apply has done anything. The restore ledger keeps the probe until the rig
  reports it is on the probe (`applied`, on the readback and the row) or on its previous config
  (`rejected`, `rolled_back`, at the dial or on the row, which the unwind does not overwrite).
  `failed`, whose resulting config varies, `accepted`, or no answer leaves the probe for the unwind
  to re-apply. The probe must be exactly one JSON value and is checked for a non-empty `pass` on
  every entry before it is applied ([#1546](https://github.com/p2pool-starter-stack/pithead/issues/1546)). An absent probe, or a
  probe with no usable credential, is a `[missing]` row, never a pass or an unexplained gate
  failure.
- Rig-side edit reflects ([#516](https://github.com/p2pool-starter-stack/pithead/issues/516)):
  a change made straight on the rig's control API shows up in the dashboard's enriched feed, and a
  `config.json` hand-edit shows up in the masked prefill (with the token still masked).
  The shared direct POST helper returns only a change ID of 16 lowercase hex digits. On failure,
  it writes `direct rig control apply diagnostic:` to the harness transcript on stderr, with
  `request_utc` (UTC immediately before curl), `http_status`, `curl_exit`, `classification`, and
  `response_status`. A nonzero curl exit is `transport-failure`; otherwise a non-2xx response is
  `http-refusal`, followed by `empty-body`, `invalid-json`, or `missing-valid-id` for a successful
  HTTP response without exactly one JSON object containing a valid ID. Whitespace-only bodies
  count as empty. If the execution transport fails before capture returns, the diagnostic uses
  the caller's request timestamp, HTTP `000` and curl exit `unknown`.
  Response status is restricted to `accepted`, `applied`, `rejected`, `failed`, `rolled_back`,
  or `noop`; any other value is `absent`. No arbitrary body field, raw curl stderr, credential,
  request config or endpoint is printed. Capture uses an owner-only temporary directory, a
  16 KiB response-file limit and a 15 s curl timeout, and removes the files on exit. Curl's user
  config is disabled; the POST is never retried because a failed response may follow a staged
  change. The existing acceptance failure remains `the rig's /apply did not return a change_id`,
  which the runner uses to collect the receiver journal before restore. Diagnostics use the
  existing harness log artifact, with no separate response artifact.
  The feed half needs a *usable* read-only credential: with the descriptor's token masked, the dashboard
  container never holds the real `ACCESS_TOKEN`, only a read-only credential the host derives from
  it (`render_worker_read_tokens`, `rigforge:api-read:v1`) and RigForge verifies the same way
  (`derive_read_token`, `util/api-server.py`) — both sides refuse to derive one from a control
  token under 32 printable ASCII characters ([#2313](https://github.com/p2pool-starter-stack/pithead/issues/2313)).
  A rig configured with a shorter `ACCESS_TOKEN` never gets a usable enriched feed while adopted —
  this leg (and the `max_temp_c` ceiling read that feeds it) times out or self-skips rather than
  passing; `render_masked_config` now warns naming the worker when it drops a too-weak token, and
  the dashboard container logs the same reason (rate-limited to once per five minutes per host).
- Auto-rollback ([#517](https://github.com/p2pool-starter-stack/pithead/issues/517), rigforge#236):
  a change the rig rolls back is recorded as `rolled_back` in the worker-apply result and history.
  An absent `IT_RIG_ROLLBACK_CHANGES` is a `[missing]` row with the required input named.

### Settling an apply that comes back `accepted`

RigForge answers a worker-apply immediately and applies asynchronously (rigforge#344), so the dial
result is often `accepted` rather than a terminal `applied`. The harness settles that itself: it
polls the rig's own reported value until the requested change shows up, then treats the change as
applied, and leaves a genuine `rejected` / `failed` / timeout exactly as it found it. The `#513`
`max_temp_c` leg and both `#1236` legs share one settle for this
([#1309](https://github.com/p2pool-starter-stack/pithead/issues/1309)).

That settle hands its result back on stdout, which makes its output discipline load-bearing rather
than cosmetic. The wait's progress line goes to stderr for that reason; on stdout it would be read
back as the result itself, and every assertion downstream would fail whatever the rig had done. The
first hardware run to exercise the wait hit precisely that
([#1454](https://github.com/p2pool-starter-stack/pithead/issues/1454)): the rig recorded both
`DONATION` changes applied, eighteen seconds apart, while the gate reported four failures. The
self-test that covers the settle now runs the real wait rather than a silent stub, because a stub
that prints nothing cannot see this class at all.
The progress line names the accepted request's `change_id`, so a timed-out readback can be matched
to that request's rig-side status and journal rather than a nearby change. The host CLI rejects a
rig response whose change ID is not 16 lowercase hex digits before returning it to the dashboard.
For a DONATION revert — harness machinery the harness retains for any DONATION write, though no
e2e leg drives one against a real rig since #4184 — each readback poll also logs one bounded JSON sample: the dashboard's
`/api/worker` DONATION, matching history status, dashboard snapshot time and worker state,
and RigForge generation stamp and stale verdict, and the rig's direct `/1/summary` DONATION and generation stamp plus exact-ID
`/status`. Status and history fields accept only their documented enums; other values and failed
reads are `poll_failed`. The sample contains no raw response, credential or host.
Compare the stamps and values before changing the 90-second bound (#2894).
After a DONATION worker-apply returns `accepted` or `applied`, the dashboard also refreshes that
worker's enriched report out of cycle. It publishes the new config and reconciles the exact
history ID only after the fresh report confirms the requested DONATION value and `applied` status;
the read is bounded and uses the same worker probe as the normal collection loop. Both normal
collection and targeted reads retain the report with the newer RigForge generation stamp when an
older read finishes last. Equal stamps retain the current snapshot because they do not establish
generation order. Confirming an earlier apply still reconciles its history ID even when its
snapshot is not published.

The same leg then asserts that the change reached the dashboard's `#185` per-worker history, and
that readback needed a settle of its own
([#1471](https://github.com/p2pool-starter-stack/pithead/issues/1471)). The two surfaces converge
at different moments, and the harness used to argue that they did not. The argument's first half
holds: the reconcile step does run before the enriched-feed merge, on the same poll. Its second
half does not, because both of those read a rig file that RigForge writes at the *start* of a
control-apply, before it has decided the outcome at all. The terminal status goes to a second file
at the end, after the apply, an xmrig restart and a bounded wait for the miner to come back, and
the reconciler cannot move the row off `accepted` until it has read that one. Settling on the
config therefore ends at the start of that window rather than after it, and reading the row there
raced it by up to ninety seconds. The claim survived because two of the four keys that reach that
assertion, `max_temp_c` and `watchdog_interval_min`, are on RigForge's restart-free fast path, where
the window is too small to see. `DONATION` and `pools` take the full path; their config readback
does not prove the rig has published a terminal outcome or that the dashboard has consumed it.

For scalar round trips, both the forward change and the revert retain their exact change ID and
wait for that history row to become terminal, each with the existing ninety-second bound. A
terminal refusal without a change ID returns immediately; a missing ID cannot confirm success.
Config convergence alone never confirms a successful revert. The unwind entry is cleared only when both
config readback and the revert history report `applied`; `failed` or `rolled_back` stays red and
keeps the original value on the cleanup ledger. If the revert row is still `accepted` or absent
at the deadline, the control phase captures artifacts, restores the stack baseline and stops
before sending another key or control edit. The abort-safe unwind retains the rig cleanup duty.

The row is polled to a terminal status within a ninety-second observation budget, except the
`pools` leg, which waits up to 300 seconds: its full-path apply restarts the miner and waits up to
60 seconds for it to go live, and a rollback repeats that before the rig publishes `rolled_back`
and the dashboard's next poll consumes it
([#3819](https://github.com/p2pool-starter-stack/pithead/issues/3819)). A change that rolls back
therefore fails as `expected [applied], got [rolled_back]` instead of timing out on `accepted`.
Job 3290 showed the rest of the lag is ordinary: the rig reported `rolled_back` about 96 seconds
after the dial, its feed carried it about eight seconds later, and the dashboard row followed on its
next poll. Each `history_handoff` sample's `outcome.cause` classes the rig's reason as
`miner_not_live` (the miner never returned to a live hashrate on the new config),
`rollback_not_live` or `other`; the reason text itself is never logged, because pools carry
credentials.
The result is the last history status whose transport and JSON decoding succeeded within that
budget; reads or decoding finishing later cannot pass. A nonzero transport exit discards even valid JSON
and records `dashboard.poll=failed`. Decoding must succeed with one JSON object; trailing junk
or multiple documents produce `dashboard.poll=invalid_or_failed`. Partial decoder output is
discarded, preserving the last successfully decoded status. Diagnostics may finish after the
deadline, but cannot change the cached verdict. There is no fresh history read after timeout.
Each history wait retains at most twenty `history_handoff` JSON samples in the harness log:
the exact change ID, UTC sample time, dashboard history status, snapshot time, feed generation
time and stale verdict; direct `/1/summary` generation time and exact-ID current/history
statuses; direct `/status` for that ID; and the matching worker's collector `api_ok` verdict
and feed generation time from `/api/state` (`false` means the configured probe failed;
`unavailable` means no verdict). Direct probes require the existing rig host and token
inputs, run sequentially with three-second HTTP limits, and report unavailable or failed reads.
The sample time is the end of that checkpoint, not a simultaneous cross-host measurement.
Only allowlisted scalars are emitted; pool config, credentials, reasons and topology are excluded.
Read these samples with the phase's dashboard logs for collector warnings and the
runner's exact-ID apply diagnostic before assigning a stale handoff. A rig terminal record alone
does not prove its enriched feed published that record during the wait, and a passing rerun does
not resolve an earlier propagation failure.

Waiting for terminal rather than `applied` keeps the assertion honest in both directions: a rig that genuinely rejected a change publishes its terminal row at once, so the leg
reds on the real status instead of spending the whole bound on a verdict already known, and a row
that never settles stays `accepted` and reds as well. The one answer the wait must never invent is
`applied` for a row nobody has confirmed. Terminal is written as the complement of `accepted` and
"no row yet", not as a list of the six outcomes the rig can report today, so a status added
upstream reads as terminal and gets named by the assertion rather than timing out and being
reported as a row that never settled.

### The abort-safe unwind

Every leg above restores what it changed when it finishes, except `pools`, which leaves the rig
on the operator's probe. That covers a leg that *fails*; it does not cover a run that never reaches
its own restore. Ctrl-C, a `set -u` abort, an SSH drop or a
cancelled CI job used to leave a borrowed production miner on a probe value, while `e2e.sh`'s
`restore_all` reported a clean restore of the *pool* config and said nothing about the writable keys
([#1379](https://github.com/p2pool-starter-stack/pithead/issues/1379)).

The wrapper runs the inline readiness/check pregate and its output redactors in a separate
process group. Before restoration, its EXIT handler terminates that group, allows up to five
seconds to stop, then kills any remaining processes and verifies that none are running. It reaps
the pregate child before restoring, so candidate assertions cannot continue against the baseline.
For SSH transport, each remote pregate also records its process group and start time under
`results/`. A fresh connection drains those groups before restoration; a locked stop record
prevents a delayed SSH launch from starting afterward. An unverified local or remote drain
refuses restoration. Cancellation remains nonzero; readiness and check
failures still refuse the destructive phases. The wrapper then explicitly ends and reaps its own
loaner SSH child. This also runs after post-deploy readiness refusal, restore failure and
`--keep`. Restoration retains the reservation until it finishes or refuses. Sending an exit
command before closing the lease pipe prevents inherited writers from keeping the child alive;
cleanup neither removes a remote holder nor signals another borrower's process. Parent-owned
reservations remain the parent's responsibility. The original run or restore failure stays nonzero.
The local `selftest-loaner-exit.sh` fixture waits for each unrelated borrower to acknowledge
its kernel reservation before exercising the wrapper exit. Each trial uses separate lock files
and reaps its borrower after the assertions. A retained previous reservation makes accidental
reuse fail deterministically instead of depending on cleanup scheduling.

`rig-key-ledger.sh` closes that window. A key goes on a ledger when its write is sent — before, not
after, so the apply itself is covered — and comes off only when its revert is **confirmed applied**
(for `pools`, whose restore value is the probe itself, when the rig answers `applied`, `rejected`
or `rolled_back`; see the `pools` entry above).
An `EXIT` trap restores whatever is still on the ledger, by the same route that changed it: the
dashboard's `/api/control/worker-apply` for the #513, #1236 and #1002b legs, a direct dial at the
rig's control API for #516's rig-side edit. Each restore names its key, rig and route on stderr,
never the value: for `pools` the value carries the stratum `pass`. The value reaches `jq` on
stdin, both when it is recorded and when it is restored, and is never passed as a command-line
argument, because any local user can read a process's
arguments ([#2663](https://github.com/p2pool-starter-stack/pithead/issues/2663)).

Four properties are worth knowing rather than rediscovering:

- **It is a no-op by construction, not by a guard.** A run that writes no writable key never marks
  anything, so no trap is ever installed. `--mode targeted` runs that borrow no rig are unaffected.
- **The trap is composed, not stacked.** `trap … EXIT` replaces rather than stacks, and `rig_lock`
  already installs one to clear the shared-bench holder breadcrumb. The ledger's handler folds that
  removal into its own body — which is what `lib.sh` prescribed for whatever trap came second — so
  arming it cannot silently strand the breadcrumb or silently skip the restore.
- **`#517` is deliberately outside the ledger.** Its leg induces a change the *rig* rolls back on
  its own. Unwinding it from here would race that rollback and could re-apply a value the rig had
  already reverted, so the rig stays the authority for it.
- **An original goes on the ledger as compact JSON.** The ledger is one tab-separated line per key,
  so the value is compacted with `jq -c` when it is recorded; a pretty-printed `IT_RIG_POOLS_PROBE`
  is still one entry and is restored intact
  ([#2668](https://github.com/p2pool-starter-stack/pithead/issues/2668)). A value that is not exactly
  one JSON value is not recorded: the harness warns, by key and without the value, that an abort will
  not restore it, and the caller skips that leg rather than send a write it cannot undo.

What it cannot do: the restore dials the dashboard or the rig while the run is already dying, so it
is best-effort, and it cannot run at all if the shell never exits — `kill -9`, an OOM kill, or the
box losing power. After an end like that, read the rig's values in Worker Inspect and put a stray
one back by hand.

Prerequisites: a real RigForge rig connected (self-skips otherwise); `--rig-host` + `IT_RIG_TOKEN`
to inject a descriptor when the baseline lacks one, and to dial the rig directly for the #516 feed
leg; `IT_RIG_POOLS_PROBE` (the `pass`-bearing JSON `pools` value the borrowed rig is to keep
running) for the pools leg; `IT_RIG_ROLLBACK_CHANGES` (a writable-key `changes` object the rig's
fault-injection reverts) for the #517 leg.

Under `e2e.sh` the first two are supplied for you
([#1378](https://github.com/p2pool-starter-stack/pithead/issues/1378)): `RIG_HOST` defaults to the
borrowed `MINER_HOST`, and the token is read off the rig's own `/opt/rigforge/config.json` over the
SSH the borrow already holds. Neither needs the operator to handle a secret, which matters because a
supply step done by hand is one the mandated pre-cut run would skip. `e2e.sh` then dials the rig's
control API **from the bench** before reporting the phase as supplied, and says which case it took —
an unreachable rig is named rather than left to surface later as a leg that quietly skips. Override
either with `RIG_HOST` or `IT_RIG_TOKEN` in the environment; `RIG_CONTROL_PORT` (default `8082`) is
passed through to `run.sh` so the two can never dial different ports.

### RigForge upgrade (part of `--rigforge-control`)

Drives the one-click RigForge upgrade the Worker Inspect button submits, and which branch it takes
is decided by the dashboard's own `rigforge_update` verdict for that rig — the same `{available,
latest, url}` the button renders, so the leg selects the way a click would.

**When the dashboard offers the rig a newer release**, the leg starts the upgrade through update-all
(#3823): it POSTs only that release to `/api/control/worker-upgrade-all`, which runs the single-rig
upgrade for the rig on the host, and asserts a real upgrade in four steps that are four separate
claims rather than one restated:

1. The answer is a `202` carrying a pollable `id`. Because the rig is behind the proposed version,
   the dashboard plan lists it, so a pending answer is itself the evidence that the intent left the
   dashboard process for the host runner.
2. The newest run from `GET /api/control/worker-upgrade-all`, matched on that `id`, settles and the
   rig's own outcome in it is `applied`. A run with another `id` is never read as this run's
   outcome. A rig-side `throttled` (its own 6h anti-beacon window) is a classified skip rather than
   a failure: it is rig state, and no input to the harness changes it. An `accepted` is the host's
   90s poll cap expiring with the upgrade still running, so the leg settles it against the rig's
   own report instead of reading the cap as red.
3. The rig comes back reporting the new version, read from its summary poll: what the rig now
   *is*, not what the host said it did.
4. Only then, on a precondition this run established rather than assumed, the repeat-click `noop`
   is asserted: a synchronous `noop` carrying **no** `id`, which is what says the dashboard's
   shortcut answered it without dialing the rig and spending its throttle.
5. Last, update-all (#3823) is asked about the same rig: `GET /api/control/worker-upgrade-all`
   lists no eligible rig, and a `POST` of the same version is refused with `409`. This checks the
   plan against the rig's real feed. The host's rolling loop over several rigs is proved at tier 1
   with stub rigs (`tests/stack/control/test-control-worker-upgrade-all.sh`) and at tier 3 over two
   fake rigs on a veth+netns seam (`tests/integration/mini-stack/upgrade-all-roundtrip.sh`, #3834),
   because the harness has one borrowed rig and the rig's six-hour throttle allows one real upgrade
   per run.
   The single-rig `/api/control/worker-upgrade` path is still the one `--rigforge-bootstrap-version`
   drives. The leg runs update-all only when the borrowed rig is behind the latest release; a rig
   already on it gets the classified skip below, and no update-all run happens.

**Otherwise the leg skips, loudly and classified.** `compute_update` returns `None` for "already on
latest", "ahead of latest" and "no release cached over Tor" alike, and nothing else in `/api/state`
tells those apart — `rigforge_release` is consumed by `build_workers` and never re-exposed. The
skip reason names both branches rather than picking one.

#### Why this replaced the old leg, and what it cannot cover

The previous leg POSTed the rig's **own** reported version and asserted `noop`. It could not fail.
`/api/state` serves `app["latest_data"]` with the rig's version copied through verbatim, and
`handle_worker_upgrade` reads `running` from that same dict — the poll loop mutates it in place and
never rebinds it — then short-circuits when the two match. The harness set the proposed version
*from* the reported one, so the comparison was true by construction and the request returned `noop`
without reaching the host runner or the rig. Its documentation here claimed a stale-cache path that
also dialed the rig for real; that path was unreachable by the leg's own construction. Combined
with an opt-in flag no caller set, the gate's only upgrade coverage was a check that never ran and
could not have gone red if it had.

The leg still cannot exercise the rig's **rebuild** path, and that is a limit rather than a gap to
close here: `XMRIG_VERSION` and `XMRIG_COMMIT` are identical at every published RigForge tag, so
`rigforge.sh upgrade` takes its early return on any published release pair and the one-click path
checks out the new tree without recompiling, regenerating config or reinstalling units
(rigforge#413). No choice of tags would cover it.

### Moved subnet (`--subnet`)

A `network.subnet` move can't be hot-applied — Compose won't recreate the bridge's IPAM subnet while
containers are attached — so this phase does a full down → up on `10.84.0.0/24` (the chains are
bind-mounted by path, never on the docker network, so they are untouched), asserts the moved prefix
reached the live `.env`, the docker bridge, Tor's rendered torrc, monerod's envsubst'd proxy IP, the
dashboard's SSRF CIDR + Tor SOCKS, `P2POOL_URL`, and the [#344](https://github.com/p2pool-starter-stack/pithead/issues/344)
onion vhost gateway, waits up to 1500 seconds for the sync gate to release p2pool and xmrig-proxy,
runs the standard running-state battery including live UID and TLS checks, then brings the box back
to its baseline subnet. A release timeout leaves those checks binding and records the wait timeout.
The matrix carries a `local-pruned-main-subnet` row for axis bookkeeping; the
hot-apply loop skips it (a subnet move isn't a hot apply) and this phase runs it for real.

---

## Artifacts & triage

Each run writes a manifest (`results/manifest.txt`) recording exactly what was under test: the
stack `VERSION`, git revision, and `docker compose images`. A run is reproducible.

The onion-rotation phase retains `results/tor-lifecycle/rotation.jsonl` and
`results/tor-lifecycle/healer.jsonl` on successful and failed calls. Each receipt contains
only a UTC timestamp, caller, operation ID, opaque engine container ID (or `unavailable`),
requested action and result. Rotation records each Compose stop/up exit status, including
staged LAN-bind retries and restoration calls. The healer resolves container identity and
issues each Docker action under the same shared mutation lock, so a replacement while
waiting is identified after the lock is acquired. Identity lookup failure records
`unavailable` without preventing the action. The healer records
`confirmed` or `unconfirmed`, since a lost engine response does not prove the action failed.
`requested` records precede the call. Receipt collection keeps at most 128 records per
command, accepts only the fixed schema and consumes lines in 1025-byte chunks. It discards
oversized lines, credentials, onion addresses, keys and ordinary command output.
Receipt failures do not replace lifecycle command results or prevent recovery.
The healer also records host-gated `recover` submissions and their terminal host result or
unconfirmed timeout; these identify the control request, not individual host engine calls.

After restoring the original onion identity, the phase invokes the deployed healer with a
controlled probe failure and an expired cooldown to exercise its real Tor stop/start branch.
It also makes a start request for a deliberately absent container to retain an unconfirmed
call. Monero is not restarted by this fixture. The phase verifies both callers' receipts and
waits for stack health. These per-job artifacts pass through ordinary artifact redaction;
they add no persistent runtime audit history and cannot identify a historical caller.
The Tari-enable lifecycle trial retains its exact numeric `height_before` diagnostic baseline
and pre-apply `enable_started` freshness threshold in `tari-enable/snapshots.log`. The before-off
snapshot is a separate API observation and may have a different height. Snapshots, per-poll `samples.jsonl`, and
apply logs remain in the result directory on pass and failure. The normal bench collector
collects this directory recursively; retain the files with the actual job id and full tested
commit. Before the required status-gated release e2e, verify the capture on the actual release
head, then record that job reference for the release investigation.

On a scenario failure, the harness captures fresh diagnostic snapshots (redacted) to `results/<scenario>/`:
`compose-ps.txt`, `status.txt`, `doctor.txt`, `config.json`, `env.redacted.txt`,
`api-state.json`, `logs.txt` (last 200 lines per service), `tor-health.json` (recent
probe results), and `tor.log` (last 200 lines). Lifecycle saves these at the first
failed missing-image `up` or dashboard data-dir carry, before cleanup can replace
Tor's failing state. Failed missing-image `up` and setup-after-uninstall commands
save their complete redacted output to `results/lifecycle-up/up.log` and
`results/lifecycle-setup/setup.log`, respectively, and print it in the harness transcript,
including early pull errors. The redactor also masks the stratum-password announcement
and rig connection instructions before writing either destination.
The Tor-probe fault saves redacted dashboard logs since fault injection
(up to 2000 lines, with a 30-second read deadline) to
`results/tor-probe-fault/dashboard.log` before baseline re-apply can replace the dashboard.
A failed read leaves an explicit marker and preserves the original test verdict.
The lifecycle backup, round-trip and carry-cleanup steps and the
safety-rollback and baseline-restore controls additionally name the failed step and its
exit status on the failure row, and keep that step's own output in
`results/lifecycle-restore/<step>.log`, `results/safety-restore/<step>.log` or
`results/baseline-restore/<step>.log` (#3641) — including the cleanup steps that fail after
an earlier failure. A failed step's last 15 redacted lines are also printed the moment the
step fails. Every such
log passes through `redact()` before it is written, and the redacted file is the only one
that survives: the raw capture is removed even when the step itself failed.
`selftest-baseline-restore-reason.sh` and the `#3641` rows of
`selftest-lifecycle-restore-health.sh` pin the naming, the retention and the redaction.
A failed Worker Inspect read or enriched-telemetry assertion saves
`results/worker-detail.failure.json` before the write guards or restoration. It projects the
selected worker from the judged `/api/state` read and the judged `/api/worker` response:
presence, typed `found`, online/offline status, API availability and RigForge presence,
version presence, stale verdict and validated UTC generation time. A stale detail without a
version records `version_withheld_as_stale`; unavailable staleness stays unknown. The fixed
projection omits names, addresses, credentials, configs and free text, stays below 2048 bytes,
and has a five-second computation bound. Invalid JSON and capture failures are explicit.
No request, retry or wait is added; the original assertion and failure count are unchanged.
A failed `rotate-onion` external baseline probe saves `results/onion-baseline-probe.failure.json`
before the row fails and the phase returns. It holds a fixed stage (`input`, `build`,
`authorization`, `client-bootstrap`, `http-reachability`, `http-status` or `error`), the probe
exit status, the numeric HTTP status (0 for no response) and elapsed seconds; unknown numbers are
`null` and an unknown stage is `error`. A client that does not bootstrap is started once more: the
transcript has a line for the second start, and the elapsed seconds cover both. The record omits
onion addresses, authorization keys, topology and probe output. The harness collects `results/`, so a worker reads the file from the job's bench-ci
artifacts (`bench-ci artifacts <id>@<sha>`). `selftest-onion-baseline-diagnostics.sh` covers each stage.
The shared Tor-egress control also records each SOCKS request in
`results/tor-egress-probes/probe-<sequence>.txt` and the harness transcript, before the
caller reports its verdict or restores the stack. Each record contains the per-run
sequence, target/SSH exit status, harness-observed elapsed seconds and an exit-code class.
Attempt 1 is the original request: the same curl command and 30-second limit, recorded as
`original-socks-probe`. One stream through a random exit fails now and then
([#2619](https://github.com/p2pool-starter-stack/pithead/issues/2619)), so only after a
non-zero exit does the control make up to two more attempts (`TOR_CONTROL_DIAL_ATTEMPTS`
in `tests/integration/lib/tor-control-dial.sh`, shared with the appliance leg). Each retry
uses `-m 45` and its own `--proxy-user`, so Tor builds a fresh circuit, and is recorded
as `retry-socks-probe` with its own sequence and `attempt=`. The row passes if any attempt
connects. A pass after a retry names the attempt that connected and the failures before
it; a final failure names all three. A later success never replaces an earlier failure's
record. Silent curl exposes no error text or request
stage, so a timeout remains `timeout-stage-unknown`; exit 255 remains ambiguous between
target and SSH failure. Healthy Tor or a later successful request does not diagnose the
failed request. Records contain only numbers and fixed labels, without endpoints, raw
stderr or response bodies. An unavailable artifact is reported in the transcript and
never replaces the original status. The end-of-run summary lists each failed assertion
and points at the scenario artifacts.

The `doctor.txt` snapshot runs doctor again; it does not describe an earlier
asserted invocation. Before each doctor assertion, the check phase emits its exact exit code as
`doctor-asserted exit-code:` and its redacted stdout/stderr as `doctor-asserted output:` lines.
These prefixes keep doctor diagnostics separate from harness verdict rows. The wrapper retains
this transcript across phase cleanup. The same invocation is also saved under
`results/check/doctor-asserted.*/output.txt` with `exit-code.txt`, in a separate directory per
invocation. The e2e wrapper sends readiness and check pregates to collected
`results/pregate-readiness/` and `results/pregate-check/` directories, separate from the
destructive harness's results. Both manifests and all pregate captures, including
`check/doctor-asserted.*/output.txt` and `exit-code.txt`, survive subsequent preflights.
The wrapper clears both pregate directories at preflight in every mode and again before
readiness, so a refused job or a read-only check cannot collect prior-job evidence.
Later diagnostic snapshots cannot replace an asserted invocation. Capture
failures add a failed evidence row; the original doctor exit code is still asserted. This adds
no retry or readiness wait and does not establish the cause of a transient failure. The pure regressions are
`tests/integration/selftest/selftest-doctor-evidence.sh` and
`tests/integration/selftest/selftest-doctor-pregate-retention.sh`.

Every destructive run also samples the HugePages that monerod and p2pool hold
([#2685](https://github.com/p2pool-starter-stack/pithead/issues/2685)), every 10 s from the end of
the safety backup to the end of the restore, into `results/hugepages-samples.tsv` (epoch, daemon,
pid, starttime, hugetlb kB, threads). Each reading comes from the daemon's own
`/proc/<pid>/smaps_rollup`, `Private_Hugetlb` plus `Shared_Hugetlb`, because the pool is shared
with anything else on the box that maps large pages and a `HugePages_Free` delta would count
theirs too. `results/hugepages-peak.json` carries each daemon's peak in kB and in 2 MiB pages, its
peak thread count and the box's. Per daemon, the row fails when:

- it was running but its rollup could never be read;
- it held no hugetlb page at any reading;
- one instance of it (pid plus starttime) ran 300 s without one — the modern failure mode: since
  #2562 raised p2pool's container cap to 4g, a shortfall no longer restart-loops it (the #78
  finding this tier exists to avoid) but leaves it silently running on ordinary memory instead;
- three or more instances never held one, in case a smaller cap ever restart-loops it again.

A daemon the sampler never found running skips its leg; a box with `HugePages_Total` at 0 skips
the phase as `missing`. A daemon that keeps part of its memory in the pool while the rest falls
back is not zero, and this row does not catch it.

The row also carries the check the appliance's reduced HugePages tier is sized and re-sized by
(`hugepage_assert_reduced_tier_bound`): this run's combined peak (both daemons summed, since they
draw on one shared pool), plus 256 pages for the two processes' second-seed caches — a seed
switch is roughly every 2.8 days, so a normal run does not exercise them — must fit inside
`REDUCED_PAGES` as `os/overlay/pithead-hugepages` on the checked-out branch declares it. The
constant is read from that file, not duplicated here, so the two cannot drift silently.

The safety-backup recovery gate runs before scenarios, so if its health wait fails it writes
redacted `compose-ps.txt` and `health-check.txt` to `results/safety-backup-recovery/` before
starting restoration. Diagnostic capture is best-effort: it never changes the failed verdict or
the recovery sequence. Capture also writes `wallet-health.json` and
`wallet-memory-events.txt`. During the existing 1200-second Monero scan wait, each
15-second poll records container identity, start time, current exit/OOM/restart
state, cgroup memory usage/peak/limit/events (v2 or v1), PID 1 RSS/peak/thread count
and read counters, numeric wallet cache/key file sizes, and the last 60 seconds of wallet OOM, exit, start and restart events in the harness
transcript. Each Docker diagnostic command has a 5-second bound. Samples survive
automatic restart in the transcript; a final current-state snapshot alone cannot
establish whether an earlier process was OOM-killed. Docker retains only a recent
event buffer, so missing events do not prove that no OOM occurred. Health output
separates answering RPC and numeric scan heights from silent-RPC scan grace;
grace still does not prove catch-up or payout readiness. The 1200-second scan bound is a binding marker-retirement assertion. With a
readable daemon height, answering RPC behind the tip keeps the marker and cannot
satisfy it. The existing healthcheck also retires the marker when daemon height is
unreadable, switching to strict RPC health; that fallback does not prove numeric
catch-up. Use the retained wallet/daemon heights to establish catch-up during
recovery validation. Reachability and configured-address assertions remain binding.

`config.json` and `env.redacted.txt` are the two artifacts that are not streamed straight through
the generic redactor. Both are documents with an enumerable shape, and the stack classifies each on
its own terms rather than by a suffix or substring guess over field names.

`config.json` is classified by PATH: `render_masked_config` walks `CONTROL_SECRET_PATHS` plus the
two variable-length array cases a fixed-path walk cannot reach (`workers.list[].token` /
`workers.list[].api_token` and
`notifications.webhooks[]`, where the whole URL is the bearer secret). The capture SOURCES the
box's own `./pithead` and calls that function rather than restating the list or the jq program
here: sourcing is the shipped contract, since the prelude sets `_STACK_SOURCED` and skips the `cd`,
the traps and `main`. One classification, one place to change it. The masked document then passes
through the redactor as before, so the shape, position and IP rules keep their reach over
everything the path list does not name — the pass is additive and cannot narrow coverage. It
renders from the LIVE config at capture time rather than copying the box's pre-rendered
`$CONTROL_DIR/masked/config.json`, which is refreshed on setup/apply/upgrade/CLI restore and is documented
as degrading to a stale copy on a render hiccup: an artifact presenting stale state as the state
under test is the failure this harness exists to catch. If the program cannot be sourced the
capture writes no config rather than falling back to the raw file, and says so in the artifact.

`env.redacted.txt` is classified by an explicit ALLOWLIST of survivor key NAMES
([#1631](https://github.com/p2pool-starter-stack/pithead/issues/1631), ruled on #1630): a key
absent from `PITHEAD_ENV_SURVIVOR_KEYS` (`lib/pithead/07-support-bundle.sh`) is redacted, never
printed, so a `render_env` key nobody has classified yet fails closed instead of leaking. The
rule covers every line that assigns a key, not only the live ones
([#2414](https://github.com/p2pool-starter-stack/pithead/issues/2414)): a commented-out,
indented or `export`-prefixed assignment keeps its prefix and key and loses its value. Every
ambiguity fails closed: a survivor keeps its value up to the first unquoted `#` and is redacted
if the value holds any `=` (a second `KEY=`, whatever joins it) or an unclosed quote, a `KEY=`
inside comment prose loses the rest of the line unless it is a survivor with an `=`-free value, and any other line is redacted whole. A
suffix/substring denylist over the same population had failed four times, each time in the unsafe
direction, and the harness's own vocabulary disagreed with `support-bundle`'s on 17 of 127 keys —
`NTFY_URL` among them, a capability URL the bundle left in the clear. The capture sources
`./pithead` and calls the shipped `bundle_redact_env`, the same function `support-bundle` runs on
the box, so the two consumers cannot drift back apart: there is one classification, not two lists
kept in step by hand. `redact()`'s generic stream rules do not run over `.env` at all any more —
this document gets the allowlist instead, on its own terms, the same way `config.json` gets the
path walk instead.

### Reading the verdict — what did not run

The summary counts three kinds of skip separately and names every one:

```
passed:  312
skipped: 2 scenarios, 1 phases, 4 legs
  of which: 5 missing (an input would have run it), 1 by-design (this run's mode excludes it), 1 covered elsewhere
did NOT run:
    - [missing]   scenario prune-remote — no pruned chain supplied
    - [by-design] PHASE    hardening — remote mode: no local containers/systemd to exercise
    - [covered]   leg      Worker Inspect read/write (#185) — dashboard.control off (covered by the hardening phase + tier-2 contract)
    - [missing]   leg      pools write (#1002b) — no IT_RIG_POOLS_PROBE
```

A scenario skip drops one matrix row; a phase skip drops every leg under it with one line; a leg
skip drops one assertion group. They stay in separate buckets because they are not the same size
of hole, and a phase drop announces itself more loudly in the live output.

Until [#1365](https://github.com/p2pool-starter-stack/pithead/issues/1365) only the scenario
skips were counted. A run that dropped the whole rigforge-control phase and a run that exercised
it produced summaries differing by nothing but the pass count, and the pass count moves for a
dozen unrelated reasons. The output had no way to say a surface had not run, which leaves the
reader unable to tell "checked and clean" from "never ran" — the distinction the gate exists to
make.

Every skip leaves through `it_skip_scenario`, `it_skip_phase` or `it_skip_leg`
(`tests/integration/lib/skip-accounting.sh`). Plain `it_warn` stays for warnings that are not a
dropped check.

### Only one of the three classes is a gap

Counting and naming the drops still left the reader unable to answer the question they actually
have: is this hole one we accepted, or one we could have filled today? That is
[#1083](https://github.com/p2pool-starter-stack/pithead/issues/1083) — five scenario skips read as
"known and fine" for months precisely because the number never moved. So every skip carries a
class, and the classes are not decoration:

| class | means | is it a gap? |
|---|---|---|
| `missing` | An input would have run it — an env var, a flag, a data dir. | **Yes. This is the number worth reading.** |
| `by-design` | Structurally inapplicable to this run's configuration. Remote mode has no local monerod to stop; no flag changes that. | No. Covering it means running a different scenario. |
| `covered` | Exercised elsewhere, and the reason says where. | No. It is an absence of duplicate evidence. |

The test applied at each call site: could a different invocation of this same harness against this
same box have covered it? Yes means `missing`; no means `by-design`.

The class is the optional third argument and it defaults to `missing`. The default is the
pessimistic one on purpose — an unclassified skip is an unexplained absence, so it lands in the
bucket that counts. Defaulting the other way would let a real hole disappear by omission,
which is #1083's own failure mode one level up. An unrecognised class is reported loudly and
still counted as `missing`, so the class totals always reconcile with the bucket totals; a
summary whose own arithmetic does not add up misleads more than a wrong label does.

`selftest-skip-accounting.sh` holds both halves: the helpers behave, and a static census refuses
any call site that invents a class. The census is static because most of these legs fire only on a
bench with a rig attached — a typo on a leg that skips once a quarter would otherwise sit in the
tree unnoticed.

---

## The self-test (CI)

`tests/integration/selftest/selftest.sh` exercises the harness's pure logic with no server: config
rendering and value typing, expectation derivation (profile gating), secret redaction, the
SSH/local exec wrapper, JSON parsing, and matrix axis coverage. It runs in CI on every PR (the
`integration-selftest` and `os-selftest` legs of the `shell-standalone-shard` matrix in
`.github/workflows/shell.yml`, aggregated by the required `shell-standalone` job and the `shell` job) and
via `make test-integration-selftest`, which runs `test-integration-harness-selftest` and
`test-os-selftest` in series,
so the harness itself is held to the same lint/test standard as the rest of the stack.
The target executes every integration and appliance selftest before returning failure.
Each file receives a fresh `env -i` environment with only
`PATH=/usr/local/bin:/usr/bin:/bin`; fixtures create their own scratch directories
instead of requiring the caller's `TMPDIR` or `RUNNER_TEMP`.
`tests/integration/test_selftest_runner.py`, registered in `make test-tools`,
executes the Makefile recipe against passing and failing fixtures. It checks both
globs, later-file execution, each reported exit code and environment isolation.

Use `fake_eventual COUNTER MODE DELAY PENDING READY` from
`tests/integration/lib/selftest/fake-eventual.sh` for changing command responses.
`after` returns `PENDING` for `DELAY` reads, then `READY`; `never` always returns
`PENDING`; `flapping` returns pending on odd reads and ready on even reads, so it
refuses waits that need two consecutive ready samples but does not model a
ready-then-pending regression for first-success waits. The counter is a
file so reads inside command substitutions advance the same sequence. Each test
owns and removes its counter. The fake returns response text; the real predicate
and wait decide whether it is ready.

`selftest-eventual-waits.sh` drives the actual integration wait wrappers with a
fake clock through delayed, never-ready and flapping responses. The status wait
still requires two consecutive matching container censuses; single-observation
waits retain their existing first-success contract. The rollback worker selftest
uses the same fake while executing the complete rollback function.
`selftest-eventual-lifecycle-waits.sh` extracts the onion-retirement, worker-apply settle,
history-row, borrowed-pool re-arm, control-result, wallet-recovery, upgrade-result, egress-state,
reset-restore and rig-control waits from their modules and runs each once with a late response
and once with a response that never arrives. Boolean waits must pass late and fail after their
bound; the result-status polls (`_wait_control_status`, `_poll_upgrade_result`) must also skip
the in-flight statuses and print the last status they read when they time out.
`selftest-eventual-predicates.sh` runs the dashboard-feed, worker-set, rig-pool, Tari-readiness
and Caddy-stability predicates through the real `wait_for`, plus a Caddy restart inside the window.
Fixed-count retries (`_xvb_real_tor_fetch_retry`, `tari_live_config`) and polling loops written
inline in a leg or phase body are not separate waits and are not covered. `wait_db` is covered in `selftest-eventual-waits.sh`.

The `shell` and `shell-standalone` jobs are the required status contexts that branch protection names; each stays one job that is green only when every child it needs passed. A suite under `tests/stack/standalone/` is globbed by no CI job and `make test-stack` never runs in CI, so a new
suite must be added by name as a step of the `recovery-contracts` leg of `shell-standalone-shard`; the
guard `scripts/lint/test-shell-aggregate.py` (run by `make test-tools`) pins the legs, their step selectors and
the aggregates' needs sets.

Several self-tests sit beside it as standalone files, picked up by the same globbed target.
Each shell selftest prints a literal `== section ==` header for `tests/inventory.sh`.
`selftest-inventory-scenarios.sh` requires the real inventory to exit zero with empty stderr,
then checks that its scenario count and list include literal-tab rows and exclude plain `t`
and backslash-`t` decoys. The fixture retains the inventory's other suites and drift gates.
`selftest-e2e-forwarded-env.sh` waits for the fake detached writer's completion marker
after its payout-confirm record, using the launcher's bounded readiness loop. A delayed
writer must finish before assertions read the capture; an incomplete writer must fail
within the launch deadline.
`selftest-lan-crash-evidence.sh` exercises the real crash capture against fake commands,
including unavailable and oversized reads. It checks both nonzero-exit assertions,
the crash deadline, unknown-target refusal and the missing-rule controls. Its two-node
case verifies that the negative-control target receives the sample in its own file.
`selftest-check-lan-guard.sh` checks read-only and deploying dispatch with unrelated
assertions, including onion targets, explicitly stubbed. It retains the LAN probes,
timer flush and boot recovery assertions and rejects unexpected missing commands,
even when a subshell or command substitution hides their exit status.
`selftest-check-lan-guard-errors.sh` verifies a clean run and injects missing helpers
to require a nonzero exit without a PASS marker.
`selftest-skip-accounting.sh` is the one that keeps the skip accounting honest: besides checking
the counters and the real `summary()`, it censuses every harness file and fails if a skip leaves
through a bare `it_warn` — by wording, and by shape for the drops that never say "skipping".
`selftest-redact.sh` covers the shapes the redactor used to miss — a credential passed as a flag
value, an address given by POSITION in an argv line, secrets in JSON under a key of any case, and
the host's own public IP address — and asserts in each case that the *raw* value is gone rather
than that a `<redacted>` marker appeared, since a marker can come from some other field on the
same line. Its JSON population is derived from `config.reference.json` rather than
listed in the file, under a screen deliberately wider than the redactor's own list, so a sensitive
field added to the schema fails the test by name until someone classifies it as redacted or as a
stated survivor. Arrays are classified on their own account rather than by name
([#1723](https://github.com/p2pool-starter-stack/pithead/issues/1723)): an empty list yields no
element for the screen to read, and a list element's path ends in `[]`, which no suffix rule can
match, so all four of the schema's arrays sat outside that guarantee — three of them carrying
secrets the masked-config pass covers by path. Checking that pass's own path list against this
file's classification is what turned up `xvb.standby.source`, which the screen now reaches; the
check itself is not yet mechanical here. Two of those arrays hold objects, and the row for them
asserts nothing, because an empty reference gives no element to probe — so that emptiness is now
read from the schema rather than stated
([#1748](https://github.com/p2pool-starter-stack/pithead/issues/1748)). Populate one and the row
fails and asks for a reclassification; before, it went on reporting that the reference carried no
element, and an element under a name the screen does not carry reddened nothing at all. It also
guards the other direction: a sha256 digest, a non-secret flag value, the
reserved IP ranges and a HAProxy timestamp must survive, because an artifact with its image pins or
its port map stripped is useless for the triage it exists for. That timestamp is not a hypothetical
near-miss: HAProxy's `DD/Mon/YYYY:HH:MM:SS` reads as an IPv6 address, because a four-digit year
opening with a 2 supplies the first hextet and the clock supplies the colon groups. It accounted
for 278 of the 280 lines the first draft of the IP rule changed across two captured bundles, and
`lint-topology` makes the same reading of it. That file also holds the vocabulary invariant: both
of redact()'s suffix lists are read out of `lib.sh` and checked to agree with each other and to sit
inside the screen, so the drift #1611 found cannot reopen quietly. `selftest-redact-ip.sh` carries the IP shape,
including the sentinel cases: a `\x01` in the input must not reconstitute a quad, must not become a
dot, and must not disturb the protect/restore round trip that keeps the reserved ranges readable.
`selftest-redact-env.sh` carries
the `KEY=value` shape separately for `redact()`'s own generic stream rules — the ones that still
run over `status.txt`, `doctor.txt`, `compose-ps.txt`, `api-state.json` and `logs.txt` — including
the three Tari address forms as `.env` renders them and the survivors that make a bundle worth
keeping. It no longer governs the `.env` capture itself: that document now runs the allowlist
described above. `selftest-bundle-redact-env.sh` covers that allowlist directly, against the
shipped `bundle_redact_env`: it re-derives the full 127-key rendered population from `render_env`,
same as `selftest-redact-vocab.sh` does for the credential-shaped screen below, and fails BY NAME
on any key its own hand classification and `selftest-redact-vocab.sh`'s do not both account for.
It pins the four keys the pre-inversion audit found leaking in the bundle by name — `NTFY_URL`,
`NOTIFY_WEBHOOK_URLS`, `MONERO_NODE_USERNAME` and `XVB_DONOR_ID` — as their own regression rows.
`selftest-capture-env.sh` is the route test, proving `capture_artifacts` actually calls
`bundle_redact_env` rather than a paraphrase of it: it runs the real `capture_artifacts` against a
fake box in `IT_MODE=local`, with an attribution row showing `redact()` alone would have left
`TELEGRAM_CHAT_ID` and `HOST_IP` in the clear (neither carries a suffix its stream vocabulary
reaches), then asserts the actual captured artifact redacts both.
`selftest-redact-vocab.sh` asks the question one level out: not whether a given shape is covered,
but whether the vocabulary reaches every key that needs it. A suffix list is a denylist over a key
set that keeps growing, so it fails quietly and in the unsafe direction. The population is read out
of the single heredoc `render_env` writes, which is 129 keys, under a screen again wider than the
redactor's own list, and a credential-shaped key in neither the redacted nor the survivor list
fails by name. Measured before it shipped: four keys carried a credential and were reached by
nothing — the base64 caddy password hash, the sha256 password fingerprint, the webhook URLs, and
`DASHBOARD_AUTH_USER`, which was missed only because the list carries `USERNAME` while that key
ends in `USER`. Two more that look like the same gap are not: `XMRIG_API_AUTH` renders an enum of
`none`, `name` or `token`, and `DASHBOARD_ONION_CLIENT_AUTH` renders a boolean, so both are pinned
as survivors. A bare `AUTH` suffix would redact the pair and protect nothing, and a bare `URL`
would take every public endpoint while still missing the webhook key, which ends in `URLS`. Four
onion addresses are listed apart again, because a shape rule rather than the name rule covers them
and a name-shaped fixture would report them as leaking.
`selftest-redact-paths.sh` holds the other classification against this one. The stack masks
`config.json` by PATH, in `CONTROL_SECRET_PATHS` plus three jq stanzas for the variable-length
arrays, while `selftest-redact.sh` classifies the same document by a name screen. Two hand-kept
classifications of one document, and until [#1730](https://github.com/p2pool-starter-stack/pithead/issues/1730) nothing held them against each
other, so they drifted: `xvb.standby.source` is masked by the product and was in none of the
self-test's lists, because no suffix in either vocabulary carries the bare word `source`. It was
found by someone happening to look, which is the thing this file replaces. The check is one-way
by design — every path the product masks must be classified, never the reverse, because the
self-test classifies more than the product masks and should: the public endpoints and routing
ids are what a bundle exists to carry. The population is measured rather than parsed, since a
read of the `CONTROL_SECRET_PATHS` literal sees twelve fixed paths and misses all three array
stanzas; the file runs the real masker over a populated fixture and reads back the fifteen paths
that became `{"__secret__": true}`. A path inside an array is satisfied by its enclosing `[]`
path being classified, which is what both `workers.list[].token` and
`workers.list[].api_token` need. The arming control is the
load-bearing part: `render_masked_config` warns and returns 0 when its jq fails, so a test
reading its return code greens over a document that was never written and every containment row
then passes over an empty population. The file asserts the artifact exists and holds exactly
the set of paths the fixture populated, named entry for entry, before it reads a single
verdict. One more thing a populated fixture cannot tell you on its own: a jq assignment
creates an absent path, so the presence of each populated leaf is checked against the shipped
schema first — without that row, deleting `xvb.standby` from the reference leaves every other
row green over a path the product no longer carries.
`selftest-hugepage-probe.sh` drives the HugePages tally and gate from fixture sample files (a
daemon at zero throughout, a restarted instance that settles at zero under a good peak, a crash
loop after one healthy instance, a reused pid, an absent daemon, an unreadable one), checks the
artifact's page arithmetic and the row's place in `run.sh`, drives the reduced-tier pool bound
against fixture pin files (fitting exactly, missing by one page, unreadable, empty, absent, and
against the checked-out repo's own `os/overlay/pithead-hugepages`), and reads a live stand-in
Python 3 process through the sample snippet so the `/proc` parsing is exercised on the Linux
CI host. The stand-in writes its daemon name without a newline to `/proc/self/comm`, lives for at most
60 seconds, and is stopped and reaped by the EXIT-only cleanup trap on completion or
interruption, following the harness abort-trap contract. The selftest waits
up to five seconds for that identity, checks its exact bytes, then reads PID, start time, hugetlb usage and
thread count; absent-process and wrong-command controls remain binding.
`selftest-zmq-block.sh` exercises the block observer over loopback with complete short and long
frames, unrelated traffic, silence, malformed JSON, invalid block fields, truncated frames,
invalid flags and oversized lengths. Failed transport cannot turn valid-looking output into
positive coverage. The standalone selftest runs through the integration selftest glob in CI.

`selftest-zmq-probe.sh` drives the ZMTP verdicts from captured and hand-built wire fixtures,
so every failure class — a silent peer, a non-ZMQ listener, a ZMTP peer that is not a publisher, a
READY frame carrying a decoy `Socket-Type` value — is reachable with no socket and no stack. It
also covers the truncated and hostile frames that used to end the parser rather than be named by
it ([#1500](https://github.com/p2pool-starter-stack/pithead/issues/1500)): every length field is
read with `16#`, which is fatal on an empty string, so a peer that stalled part-way through a
header left an interpreter error on stderr and an empty verdict. Those cases assert the empty
stderr alongside the reason, because the return code was already 1 while the bug was live and a
case checking only the code would have passed against it. The same file runs the shipped probe
over loopback against `tests/integration/fakes/fake_zmq_publisher.py`, a one-shot XPUB that
publishes one frame or, with `--silent`, none; the probe must pass the first and fail the second.
The fixture's own checks are asserted by the message it exits with, not only its code, because a
peer that hangs up early also makes it exit 1.
`selftest-stack-sandbox.sh` reaches the other way, into the tier-1 suite's own plumbing.
`tests/stack/lib.sh` built its throwaway sandbox as `SANDBOX="$(cd "$(mktemp -d)" && pwd -P)"`, and
`mktemp -d` prints nothing on stdout when it fails, so the inner substitution collapsed to `cd ""`
— which returns 0 without moving — and the sandbox became the directory the suite was invoked
from, which `tests/stack/run.sh` documents as the repo root. The next line then armed `rm -rf` on
the working tree, through an EXIT trap that fires at the end of a run that otherwise looked normal
([#1661](https://github.com/p2pool-starter-stack/pithead/issues/1661)). Asserting that the sourcing
failed is green against that defect, because the defective form succeeds and hands back a real
path, so the cases assert the value instead: `SANDBOX` is never the caller's directory, and a
sentinel file in that directory is still on disk once the subshell's EXIT trap has run. A case with
a working `mktemp` holds the other side, so deleting the sandbox logic outright cannot pass. The
last case drives the pre-fix expression against the same fixture and requires it to destroy the
sentinel, so a row that is green because the fixture never armed fails rather than reads as proof.

A second block in that file holds the invariant that keeps the constructor honest. The
[#1705](https://github.com/p2pool-starter-stack/pithead/issues/1705) invariant reads
`tests/stack/lib.sh` and the `test-*.sh` domain files, and for a while it named `tests/stack/run.sh`
and the standalone `test_*.sh` out of itself, because those belonged to other lanes and the
conversion to the fail-closed constructor stopped at that boundary. A list of names rots in
silence: a fifth bare `mktemp -d` assignment added to `run.sh` would have sat outside the invariant
with nothing saying so, and that gap rather than the four known sites is what
[#1725](https://github.com/p2pool-starter-stack/pithead/issues/1725) was about. The four sites were
not inert: the hazard is any `"$VAR/sub"` expansion, not a recursive `rm`, and all four had one —
`run.sh` writes `"$XPTLS/cert.pem"` and `"$XPTLS/key.pem"` and then removes the second, both
`local d` helpers write `"$d/xmrig-proxy"`, and `test_data_reset.sh` runs `mkdir -p "$WORK/bin"`.
Under an empty value each is an absolute path at the filesystem root, and `set -u` does not catch
it because a failed `mktemp -d` leaves the variable set and empty. Those writes fail for an
unprivileged user and would land under `/` as root; only the trailing `rm -rf "$VAR"` is inert.
While that gap stood it was pinned to exactly those four, keyed on file and variable name rather
than line number, because the line numbers the issue cites had already drifted by three when the
pin was written. The pin reds in both directions: a new bare site fails it, and so does converting
the four. #1725 converted them, so the second red is the signal the pin was built to give, and the
by-name exclusion, the pin, and the split between the two halves are gone together. Both halves land
in one merge, because neither order keeps the branch green on its own: converting first empties the
pin, and widening first makes the invariant's own match set non-empty against sites that are still
bare. The glob now covers `lib.sh`, `run.sh` and both test-file spellings, which is every suite file
under `tests/stack`; the one file outside it, `fixtures/rauc-info/capture.sh`, is a capture helper
the suite does not source and is named in the code rather than left implied. What replaces the pin
is a file-set control: the invariant asserts that each of its four spellings — `lib.sh`, `run.sh`,
`test-*.sh` and `test_*.sh` — matches at least one file before it reads an absence of matches as
evidence, and refuses rather than records when one does not, because a glob that quietly stopped
matching would report the same clean result as a fully converted tree. Counting matches per spelling
rather than naming files is what lets the refusal say which spelling failed. The first form asserted
`test_data_reset.sh` by name, which put one lane's filename inside another lane's assertion and gave
the same red whether that file had been renamed or the whole spelling had drained away
([#1796](https://github.com/p2pool-starter-stack/pithead/issues/1796)).

`selftest-telemetry-schema-drift.sh` runs the real telemetry check — the python
`assert_telemetry_tables_present` executes inside the dashboard container — against a
synthesized SQLite file, with `rx` stubbed to swap the DB path. Its row failed fleet-wide during
the [#4659](https://github.com/p2pool-starter-stack/pithead/issues/4659) window reading
`schema drift in: worker_history` and nothing else: the same bench at the same commit produced
both verdicts, so the drift was bench-local DB state no code change explained, and the verdict
could not name what the check had actually seen. The one-liner now prints, per drifted table,
the expected columns against the columns it found (`want ... got ...`), and the self-test pins
all four verdict shapes: a fresh schema passes; an extra column fails by name carrying both
lists; a missing table fails with `got []`; an unreadable DB falls back to the `could not query`
wording. It holds two invariants mechanically as well: no sqlite3 CLI ships in the dashboard
image ([#282](https://github.com/p2pool-starter-stack/pithead/issues/282) keeps it to bash +
iproute2), so the check must query through the container's own python3, and the one-liner is
embedded in a bash single-quoted string, so it must carry no single quotes — the self-test
extracts the program between those quotes, so an embedded quote fails the test rather than the
box. Row presence stays unasserted: capture cadences are hourly/5-min, a single e2e run will not
fill the tables, and the write path is proven at tier 1 (`test_data_service.py`'s capture-hook
tests). `quick_check` still proves the file is not corrupt, and the exact column match is the
intended contract — the five #196 backbone tables take no additive migration, so any future
column must land in the expected list deliberately.

---

## Release gate (#44)

The live matrix is the required, blocking pre-release gate: a release is not promoted or
published unless it's green against the real Monero + Tari nodes. It's surfaced as `make
test-integration` and wired into the `make release` pipeline's test gate. See
[Releasing › Pre-release gate](releasing.md#pre-release-gate-54). The version tagged/published
is the exact bundle this run validated.
