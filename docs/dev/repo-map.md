# Repo map

Find the feature first, then its matching tests. The root holds the product's
published entry points and conventional project files; implementation details live
under the directories below.

```text
pithead/
├── lib/pithead/           ordered source slices for the generated CLI
├── dashboard/
│   ├── mining_dashboard/ Python application and browser assets
│   └── tests/            Python and frontend tests, grouped like the source
├── os/                   bootable appliance, installer, and host services
├── build/                container build contexts for stack daemons
├── tests/
│   ├── stack/            CLI unit suites, grouped by feature
│   ├── integration/      live harness, selftests, fakes, and tools
│   └── os/               appliance harness and phase modules
├── scripts/
│   ├── lint/             repository gates and their selftests
│   ├── release/          release preparation, publication, and verification
│   └── watch/            scheduled dependency and security checks
├── .config/              tool-discovered configs each linter is pointed at explicitly
├── docs/                 operator guides
│   ├── dev/              contributor guides and architecture contracts
│   ├── images/           documentation images
│   └── research/         historical studies and supporting records
└── .github/              CI, templates, and ownership
```

The [project donation planner](project-donation-planner.md) defines the pure
cycle planner, simulator and provisional policy for the dark feature.

## Product entry points

| Area | Start here | Change and verify |
|---|---|---|
| CLI | `lib/pithead/`, `scripts/build-pithead.sh` | Edit slices; `make` builds the ignored root `pithead`. `make test-stack` tests it. |
| Dashboard | `dashboard/mining_dashboard/main.py`, `dashboard/README.md` | Python services and HTTP routes; `make test-dashboard`. |
| Browser UI | `dashboard/mining_dashboard/web/static/dashboard.js` | Feature modules and styles below; `make test-frontend`. |
| Compose | `docker-compose.yml`, `config.reference.json` | Runtime service graph and configuration contract; `make test-compose`. |
| Egress map | `data/egress-map.tsv` | One row per outbound path, both roles; the single input the egress firewall generation, proof gate and docs are being built against. `tests/stack/test-egress-map.sh` checks shape and anchors. |
| Host egress audit | `lib/pithead/02f-host-egress-audit.sh` | Log-only `inet` output table rendered role-filtered from the egress map: counts and logs would-be-dropped host flows, drops nothing; loaded by apply, by `pithead-egress-audit.service` on the appliance image and by the boot unit on DIY hosts; counters via `pithead egress-status` and doctor. |
| Containers | `build/<daemon>/` | `build/cosign/Dockerfile` is the release verifier's single image pin; Dockerfiles, entrypoints, healthchecks, and Monero's bounded archive downloader; CI builds the images, and `make test-tools` checks download recovery. |
| Appliance | `os/README.md`, `os/build-image.sh` | Rootfs, RAUC slots, installer, and host services; `tests/os/run.sh`. The rig share leg (`tests/os/rig-share-leg.sh`) adds the M11 hashrate floor and calls the adopt leg (`tests/os/rig-adopt-leg.sh`, `selftest-rig-adopt.sh`), which pushes a reversible config change through the coordinator control routes; `tests/os/require-complete-verdict.sh` (`selftest-require-complete.sh`) fails a `--require-complete` run on any missing-input skip. `os/rootfs/fetch-archive.sh` bounds the baked RigForge archive fetch; `tests/os/selftest-archive-fetch.sh` runs its local transport regression. |
| Release | `scripts/release/release.sh`, [release guide](releasing.md) | Stage, verify, promote, and publish; `make release ARGS="--dry-run"` previews the plan. |
| Manual QA | [Start here](manual-qa/README.md), `docs/dev/manual-qa/` | DIY, appliance and release guides retain the checklist step IDs; the start page holds the run sheet, result rules and glossary. |

Raw config checks live in `lib/pithead/22a-config-document.sh` and
`dashboard/mining_dashboard/config/documents.py`; the browser JSON editor checks duplicates
in `dashboard/mining_dashboard/web/static/config/jsondocument.mjs`.
Both reject duplicate members before normalization and placeholders before staging or masking.

Release-note extraction is covered by `tests/stack/release/test-release-notes.sh`;
it selects the changelog section matching the release tag, including known issues.
The release-command and shipped-note guards in
`tests/stack/standalone/test_appliance_release_docs.py` run through `make test-tools`.

The CLI is concatenated in `LC_ALL=C` filename order, keeping the distributed
executable self-contained. Do not nest or reorder `lib/pithead/` slices without
checking that contract. `make lint-pithead-build` checks assembly and ordering
guards. Sources are excluded from release bundles.

Apply revision checks are covered by `tests/stack/lifecycle/apply-config-revision.sh`;
dashboard publication and child-apply locking by `tests/stack/control/commit-lock.sh`.

The hardware power-loss harness (`tests/os/hil/power-loss.sh`, `lib.sh`, `subcommands.sh`, [guide](hil-power-loss.md)) is operator-run on real test hardware; `tests/os/selftest-hil-power-loss.sh` runs it against a fake outlet and target.

Container restart observation is shared by status and doctor in
`lib/pithead/04a-container-restarts.sh`; its Docker and Podman fixtures are in
`tests/os/selftest-container-restarts.sh`, and the appliance Caddy crash-loop proof runs in the
KVM `stack` phase through `tests/os/container-restart-leg.sh`.

The xmrig-proxy `/1/workers` size proof (#1360) runs last in the KVM `stack` phase:
`tests/os/proxy-workers-leg.sh` drives `proxy-workers-probe.py` (the dashboard's bounded read, run
inside the dashboard container) and `proxy-workers-load.py` (synthetic stratum logins), and
`proxy-workers-verdict.sh` holds the pass rules. `tests/os/selftest-proxy-workers.sh` covers them
without a guest.

The migration startup regression is `tests/stack/lifecycle/migration-hold.sh`;
`tests/os/selftest-migration-hold.sh` checks slot ownership and same-version fallback.
The provision migration fixture is `tests/os/migration-recovery.sh`: it seeds the release through
the selected old dashboard writer in `migration-release-snapshot.py`, and measures post-commit
mining with `migration-readiness.py`. `selftest-migration-recovery.sh` and
`selftest-migration-snapshot.sh` check ancestry refusal, persistence and recovery contracts.
The runner input and acceptance contract is in `tests/os/migration-recovery.md`.

The services an upgrade waits for, and the states it accepts, are in
`lib/pithead/03a-upgrade-health-gate.sh`.

Appliance startup and source upgrades share `reconcile_compose_images` in
`lib/pithead/03-release-verify.sh`. `tests/os/selftest-image-convergence.sh` checks same-tag
archive replacement, recreation failures and migration holds through the real startup functions.
The crossupdate phase compares the running dashboard ID with the candidate slot archive.
The opt-in `realupgrade` phase (`tests/os/phases/realupgrade.sh`, helpers in
`tests/os/realupgrade-helpers.sh`, the soak and negative-control legs in
`tests/os/realupgrade-legs.sh`, selftest `tests/os/selftest-realupgrade.sh`) upgrades an aged,
published appliance image through the dashboard; it is not part of `--phase all`.
`tests/os/dashboard-markers.json` declares signed test-image variants;
`tests/os/selftest-marker-images.sh` checks the build-time manifest and shared archive reference.

Reset slot preservation is in `lib/pithead/16b-reset-slot.sh`; its fixture controls live in
`tests/stack/appliance/test-appliance-reset-slot.sh` and
`tests/stack/appliance/test-appliance-reset-slot-boot.sh`.
The fresh-spare negative control is in `tests/os/phases/update-spare-slot.sh`.
The shared existing-install restore regression is `tests/integration/lib/restore-dashboard-guest.sh`.
It builds a separate candidate-schema fixture from supported keys present in the baseline, preserving
wallet and payout fields without inserting reference placeholders or defaults. The original
configuration and its version stamp stay unchanged for cleanup. Lifecycle and KVM reset require
both dashboard APIs to return the archived energy cost after restore/up, before cleanup applies anything.
The retained probe output includes guest stderr and fixed failure-stage labels. Cleanup verifies exact
configuration and bounded health, retaining its private recovery copy if unverified.
Lifecycle also checks original secret fingerprints and Tari mode before its Tari trial, including after
a failed probe. `selftest-restore-dashboard-guest.sh` covers the synthetic fixture and cleanup;
`selftest-lifecycle-restore-health.sh` and `selftest-reset-restore.sh` cover ordering and state refusal.
The real A/B reset leg is `tests/os/phases/reset-slot.sh`; it checks wizard setup, CLI restore
and reboot with setup still open before the final provisioned reboot.
`tests/stack/test-cli-restore-sqlite.sh` checks administrative restore against real crashed
SQLite WALs, including archived WAL rows and a clean-sidecar control.

The DIY lifecycle support-bundle leg is `tests/integration/lib/run-support-bundle.sh`;
`check-support-bundle.py` in the same directory inspects the zip without extraction.
`tests/integration/selftest/selftest-support-bundle.sh` supplies archive and restoration
failure controls through the integration selftest target.
The leg's credential fixture rotates the stratum password, so borrowed rigs stay locked out
until the restore. The lifecycle caller therefore gates the whole step, not each apply.
The restore copies `config.json` and `.env` back, so `apply` finds no change. `pithead up`
then recreates the services still running on the fixture's environment.
A refused rig fails over to its next pool, and XMRig does not come back on its own. After a
verified restore, the controller re-arms it (`borrow-fixture.sh`, `rearm`). It restarts the rig
up to four times, 60 seconds apart, because a restart that meets a still-refusing proxy fails
over again.

Configless shutdown and the local reset destination record are in
`lib/pithead/01a-configless-recovery.sh`; restore's active-stack and destination guards stay in
`16a-restore-safety.sh`. Regression coverage is `tests/stack/test-restore-configless.sh` and the
lifecycle leg `tests/integration/lib/run-reset-restore.sh`, with failure controls in
`tests/integration/selftest/selftest-reset-restore.sh`. Shared web ownership checks are in
`tests/integration/lib/reset-restore-web.sh`. Host-miner startup and worker-return checks are in
`tests/integration/lib/reset-restore-miner.sh`, with lifecycle logic covered by
`tests/os/selftest-local-miner-up.sh`, which also executes normal and migration boot entry paths
to check post-commit miner ordering. Boot and setup pass `PITHEAD_DEFER_LOCAL_MINER=1` through
stack startup when they own the later miner step. The startup-window restore fixture is
`tests/integration/lib/reset-restore-startup.sh`, with the guest-only pause in
`tests/os/wizard-startup-guest.sh` and pure controls in `tests/os/selftest-wizard-startup.sh`.
Consecutive status censuses are in
`tests/integration/lib/readiness-churn.sh`.

Appliance reset leg 0 is `tests/os/phases/reset-config.sh`. Its guest-only
`tests/os/reset-config-probe.sh` records the real Compose shutdown status and output before
configuration removal, including suppressed RC4 diagnostics. `tests/os/selftest-reset-config-probe.sh`
checks that failed or unrecorded stops cannot pass from reset's final exit 0.
The probe retries `compose down` once on a storage-unmount error, and the selftest covers a failure that clears on the retry. The recovery phase sets
`PITHEAD_RESET_PROBE_RETRY=no`, so its first failed stop is the verdict.

The opt-in KVM `recovery` phase is `tests/os/phases/recovery.sh` (#3591), with
`tests/os/lib/recovery-invariants.sh` and `tests/os/recovery-wizard.sh`; `selftest-recovery.sh`
and `selftest-recovery-flows.sh` cover its verdicts.
`tests/os/appliance-recovery-bundle-leg.sh` stops the container units, then waits up to 30 s for `podman ps` to empty; `selftest-recovery-bundle.sh` covers a 6 s stop.
`tests/os/rig-failure-evidence.sh` is called from the rig share leg against the coordinator guest: it prints the guest journal from the backup apply, the xmrig-proxy and p2pool logs, the proxy summary and the container list when the leg's share or backup-recovery rows fail, and records a row that those sections came back when the backup trial passes (`selftest-rig-failure-evidence.sh`).

Coordinator setup-again runs before those resets in `tests/os/coordinator-setup-again-leg.sh`;
`tests/os/selftest-coordinator-setup-again.sh` drives safe-prefill and preservation failure controls.
`tests/os/selftest-confirmed-setup.sh` exercises installed browser resubmission and the direct setup guard.
The stratum port preflight is `lib/pithead/39a-stratum-port-preflight.sh`; preview and apply
probe changed ports before committing. `tests/stack/standalone/test_stratum_port.py` checks live
listener conflicts, and the hardening phase runs `tests/integration/lib/occupied-stratum.py`
through the dashboard control API against Caddy’s occupied port. It waits for workers and hash
progress before preview and after refusal, reporting bounded counters when either wait fails.
The initial configuration read retries connection refusal for 90 seconds while the dashboard
starts after the preceding apply; other errors and later request failures stop the probe.
Mining waits log numeric worker, hash and share counters and snapshot changes at most once
every 15 seconds, plus independent counters from the mounted P2Pool stratum file (reads capped
at 64 KiB). Missing or malformed source data reports unavailable without printing its contents.
Source counters help distinguish stale dashboard samples from a mining stall; the dashboard
progress requirements and deadlines still determine the verdict.
The pre-preview wait re-baselines a counter reset from the preceding apply, then requires growth;
the post-refusal check still requires growth beyond the established baseline.

The apply sync-gate marker helper is `lib/pithead/40a-sync-gate-reset.sh`; it remains
part of the generated CLI and is loaded before main dispatch.
The host-only configuration stamp and both restore version checks are in `27a-config-version.sh`;
its shell regressions are in `tests/stack/config/version.sh`. The Configuration newer-config warning card is
`web/static/config/configversion.mjs`, with response metadata in `service/config_operations.py`.
The host firewall installer is `02b-tor-egress-apply.sh`; the host-owned clearnet
sync transition and attestation are in `02c-tor-egress-sync.sh`, and live rule
readback helpers are in `02d-tor-egress-verify.sh`.
The LAN source rule and old-listener stop are in `02b-lan-guard.sh`; the staged Compose passes
and scoped node restarts are in `02b1-lan-guard-compose.sh`. Transition prearm and the periodic
live-rule check are in `02c-lan-guard-check.sh`.
Explicit saturated Tor circuit-history recovery is in `02e-tor-recovery.sh`, and the reset
reasons that need no saturated history (sustained outage, wedged control port, stalled bootstrap)
are in `02f-tor-recovery-reasons.sh`;
its read-only authenticated bootstrap probe is `build/tor/recovery-diagnose.sh`;
the dashboard's clearnet healer stays in `service/health/tor_heal.py`, with host
history observations and recovery results in `service/health/tor_heal_history.py`, the Tor
restart rung in `service/health/tor_heal_restart.py`, and the past-cap report in
`service/health/tor_heal_exhausted.py`.
The P2Pool zero-peer watchdog is `service/health/p2pool_heal.py`. The peerless-monerod watchdog and the re-dial after any Tor start are `service/health/monerod_redial.py`.
The automatic `tor-recover` control wrapper is `48b-control-tor-recover.sh`; it calls
the same host-gated recovery as the CLI.
The appliance `power-reboot` and `power-shutdown` control verbs are in `48b-control-power-verbs.sh`;
their host tests are `tests/stack/appliance/test-appliance-power-verbs.sh` and the KVM `power` phase
(`tests/os/phases/power.sh`). The dashboard half is `web/views/power_views.py` (the route and the
host boot id) and `web/static/system/power.mjs` (the buttons in the System update window).

## Dashboard feature folders

Python code is rooted at `dashboard/mining_dashboard/`; its tests are rooted at
`dashboard/tests/`.

| Source | Responsibility | Tests |
|---|---|---|
| `client/` | Daemon and external-service clients | `tests/client/` |
| `config/` | Configuration parsing and validation | `tests/config/` |
| `service/` | Polling, persistence, and shared application orchestration | `tests/service/` |
| `service/health/` | Service health and diagnostics | `tests/service/health/` |
| `service/network/` | Network routing and egress | `tests/service/network/` |
| `service/notify/` | Alerts and notification channels | `tests/service/notify/` |
| `service/workers/` | Worker state and control | `tests/service/workers/` |
| `service/xvb/` | XvB switching, calculations, and outcomes | `tests/service/xvb/` |
| `web/views/` | HTTP views and response construction | `tests/web/views/` |
| `web/server.py` | HTTP application setup and route registration | `tests/web/` |
| `web/state_cache.py` | `/api/state` storage-lock wait, per-query state cache and the data-loop stall badge | `tests/web/test_state_cache.py` |
| `wizard/server.py`, `wizard/form.py`, `wizard/defaults.py` | Appliance wizard server, disk-based defaults, form translation, and install handoff | `tests/web/test_wizard*.py` |
| `wizard_*.py` | Wizard config shaping, install validation, node probe, recovery, submission transaction and cleanup, plain-port redirect | `tests/web/test_wizard*.py` |

`service/access_log.py` bounds reads of Caddy's active and rotated access logs;
`service/audit_service.py` sanitizes and summarizes those records. Rotation tests
live in `tests/service/test_access_log.py`.

`tests/service/network/prove-clearnet-replay.sh` runs the marker replay cases through
`make test-clearnet-replay-proof`. The GitHub dashboard job retains the source commits,
Linux/ext4 identification and all 100 case verdicts in its output.

Keep polling order, database locks, and transaction scopes intact when extracting
helpers. The storage mixins share `StateManager`'s connection and lock; the
atomicity and annotation tests in `tests/service/` check those boundaries.

`tests/service/test_annotation_coverage.py` keeps a recorded floor for each pin structure in
`_FLOORS` (#1614). A floor is a minimum, not a count: adding a module leaves it true, and only a
deletion can fail it. Lower a floor only when a change intentionally takes `PINNED`, `_ANCHORS` or
`_UNJUDGED_AND_READ` below its recorded floor, and do it in that same diff so the narrowing is
visible in review. A removal that leaves the structure at or above its floor needs no edit. The
reporting test prints the slack between each floor and its structure.

`lib/pithead/31a-miner-connection.sh` resolves wizard connection credentials, carries the
installer's TLS identity to target data and computes the public fingerprint. The dashboard's
`web/miner_connection.py` exposes rendered connection values through a separate uncached route;
`web/static/workers/minerconnection.mjs` renders the block. Its API and frontend tests live in
`tests/web/test_miner_connection.py` and `tests/frontend/workers/minerconnection.test.mjs`.
`tests/os/selftest-miner-connection.sh` proves the host carry and hostile-target guards without a guest.
`tests/os/miner-connection-leg.sh` checks hand-off identity after setup and installation;
`tests/integration/lib/miner-connection.sh` checks the running dashboard against the installed
password and certificate. Both have mutation self-tests beside their harnesses.

`lib/pithead/12a-wizard-addresses.sh` supplies non-bridge host addresses for the
setup container and prints the journal and physical-console connection announcements.
It atomically publishes the same details to a private temporary getty issue file, so
login-prompt startup can repeat the current session. `tests/os/wizard-console-leg.sh`
checks journal minting, serial delivery and tty1 text on each setup-again session,
including a paused-writer getty restart and a publication-disabled negative control.
`tests/os/selftest-wizard-console.sh` covers publication, replacement, cleanup and failure verdicts.
`lib/pithead/12a-wizard-page.sh` starts each page container with those addresses,
its per-round token and certificate, then restores the reset slot and announces the page.
`tests/os/wizard-redirect-leg.sh` checks the plain-port
redirect from outside the guest during boot and provision, and Caddy after setup;
its fake-transport cases run through `selftest-wizard-redirect.sh`.

`python -m mining_dashboard.wizard` remains the appliance's wizard launch command;
the package's `__main__.py` delegates to its server.

Browser assets live in `web/static/`. JavaScript feature folders are `app/`,
`config/`, `network/`, `system/`, `workers/`, `xvb/`, and `wizard/`.
`tests/frontend/` mirrors those folders. Its `harness.mjs`, `helpers/`, and
`fixtures/` provide shared test inputs and rendering support. Node discovers the
nested tests through `make test-frontend`.
`dashboard/tests/browser/` holds Playwright user journeys, an isolated local fixture server,
and Chromium/Firefox/WebKit/mobile projects. `make test-browser` runs them after browser
installation; `browser.yml` runs the same suite and retains failure artifacts.
[Browser testing](browser-testing.md) maps coverage and live acceptance limits.
The same fixture serves the production setup page for restore-upload journeys; API responses,
archives, credentials and disk targets remain synthetic and confined to loopback.
The earnings regression serves the production calculator and supports pre-fix asset controls.
The separate HTTPS backup fixture verifies complete encrypted downloads in Chromium and pinned Chrome.

`dashboard.css` imports the ordered files in `styles/`; wizard styles stay in
`wizard/`. `vendor/` contains third-party browser libraries and their provenance.
Keep local code out of `vendor/`.

## Shell suites and tools

| Directory | How it runs |
|---|---|
| `tests/stack/` | `run.sh` loads the shared harness and an explicit ordered list of feature suites, cut into seven blocks that CI runs as parallel jobs. Missing or failed sources fail the run. The Tor section includes `test-tor-port-validation.sh` for entrypoint rejection before rendering or launch. Block 7 includes `test-backup-data-paths.sh` for backup refusal on desired/applied data-path mismatch, lock-time rebuilds, and real archive contents. |
| `tests/stack/{appliance,control,dashboard,doctor,lifecycle,release,secrets}/` | Feature assertions loaded by the stack runner; retain shared setup and cleanup order. Dashboard database-copy checks live in `control/test-dashboard-carry.sh`; apply recovery stays in `control/test-control-deploy.sh`, and interrupted apply retries in `control/test-apply-retry.sh`. |
| `tests/stack/lib/` | Shared harness modules and sandbox builders used by feature fragments; `control-fixtures.sh` and `backup-fixtures.sh` initialize independent prerequisite runs; `host-fence.sh` puts a `sudo` and a recording stub per tool first on PATH that no-op the host firewall and systemctl verbs. `config-document-parser.py` holds CLI decoder cases invoked by `test-config-document.sh`; dashboard decoder tests stay in the dashboard image context. |
| `tests/stack/standalone/` | Independent suites invoked by Make and CI, including Compose validation. `test_systemd_removal.py` checks runtime-state cleanup and ownership without systemd. `test_clearnet_attestation.py` exercises the CLI reader with host-claim and replay metadata; it needs the repository CLI sources and stays outside the dashboard image context. |
| `tests/integration/lib/` | Sourced helpers and phase functions for the live harness. `lan-crash-evidence.sh` retains allowlisted node and timer/service observations around the LAN crash-recovery poll. `parent-lock.sh` reaps the wrapper’s own loaner child after restore; `worker-detail-diagnostics.sh` projects judged Worker Inspect failure responses without identities or secrets; `onion-baseline-diagnostics.sh` records the failure stage of the rotate-onion external baseline probe. `fault-rules.sh` removes `pithead-e2e-fault-*` firewall rules from every running container's network namespace before a fault leg and when the harness exits. `run-rotate-secrets.sh` streams `tests/integration/rotate-auth-probe.py` to the dashboard for bounded HTTP and stratum authentication checks; `borrow-fixture.sh` owns the controller's rig credential and restoration handshakes. `run-pool-sync-fault.sh` injects bootstrap pool stats and checks the dashboard sync state and recovery, with trap-protected restoration; its selftest checks failures and cleanup without Docker. `run-failover-view.sh` moves the borrowed rig to a second pool served by `fakes/fake_stratum.py` and back, asserting the Workers row, aggregates and paused banner after each transition. `restore-chain-sync.sh` streams the read-only `restore-chain-sync.py` daemon proof to the restored baseline. The restoration transport uses libcurl Digest; `tests/integration/selftest/selftest-restore-curl-connection.sh` exercises its challenged connection against a bounded synthetic server in CI. `wallet-fixture.sh`, `wallet-fixture.py` and its adjacent `wallet_fixture_capture.py` preserve legacy and fingerprinted Monero caches through destructive tests and verify them before releasing the reservation. `wallet_fixture_supersession.py` owns retained snapshot retirement; `tools/prove-wallet-supersession.py` exercises it in lifecycle. `wallet_fixture_recovery.py` and its `wallet-fixture-recovery.sh` steps restore a retained snapshot after its job ended ([wallet-recovery.md](wallet-recovery.md)); `tools/prove-wallet-recovery.py` runs that operator entry point against a separate private snapshot in lifecycle. |
| `tests/integration/payout-pairs/` | Isolated live apply, wallet services and dashboard. The Docker API guard limits fixture apply to its private storage and Compose project. The initial env carries only the synced nodes’ provisioning identities, leaving runtime state and wallet passwords to the fixture’s actual apply. Image lookup loads all source profiles so the wallet’s node dependency is present, and refuses a failed Compose model before pulling. `test-payout-pair-preparation.py` covers preparation and env isolation without creating containers. The model transform accepts environment lists and mappings while preserving unexpanded values; `test-payout-pair-model.py` checks both forms and the isolation contract. Apply uses the caller’s uid/gid so its owner-only files remain readable; successful cleanup exposes only the private scratch tree to a restricted removal container. Wallet identity checks follow a bounded readiness poll that requires fresh direct health and height checks even when dashboard cards still show cached success; `test-payout-pair-runtime.py` covers startup retries, deadline failures and invocation ordering. The fixture carries no dashboard login and an inert `caddy` stub, so apply’s real Caddy restart has a target without a proxy; the guard prints the rule behind any denial (never the request body) into the apply log. |
| `tests/integration/selftest/` | Harness logic and bounded local transport fixtures; `selftest-wizard-defaults.sh` runs the real CLI wizard with the runner baseline contract and stubbed deployment I/O. `make test-integration-selftest` also checks appliance module loading. Systemd uninstall inventory and fixture failure paths run in `selftest-uninstall-systemd.sh`; `tests/integration/lib/run-uninstall-systemd.sh` arms and verifies the live lifecycle regression. |
| `tests/integration/tools/` | Explicitly invoked chain preparation and test-host inspection tools. `doctor-tip-time.sh` runs both doctor formats against the live stack with a zero-timestamp RPC response during the check phase. |
| `tests/integration/mergemine/` | Tari validator fixture and recording Tari node for the `--mergemine-submit` leg (#2586); LocalNet read-back probe for the `--mergemine-localnet` leg (#2589). Test-only, built on the bench. The `probe` target holds only Python and grpcio; the default target compiles the fixture as an extra member of Tari's otherwise unmodified workspace at the pinned commit. The Rust builder stays on 1.90.0, the toolchain Tari v6.0.0's own `tarilabs.Dockerfile` builds with, so Dependabot ignores `rust` in this directory. |
| `tests/integration/fakes/`, `mini-stack/` | Fake-daemon contracts and containerized end-to-end checks. `fakes/test_masked_config_read.py` exercises raw host config through the CLI renderer and dashboard reader. |
| `tests/os/lib/`, `phases/` | Shared appliance harness functions and ordered boot/install/update/fault phases. `rig-config-meta-wait.sh` waits for refreshed provenance before the rig reboot comparison; `selftest-rig-config-meta-wait.sh` covers stale, absent and invalid feeds without a guest. |
| `tests/os/appliance-*-leg.sh` | Self-contained assertion legs the phases call (hostname, diagnostics, config approval, Tor-egress enforcement, post-commit chain fault). Monero RPC visibility uses `monero-quadlet-proof.sh` during provision, with isolated fixture resource rewrites in `monero-quadlet-unit.awk` and wrapper regressions in `selftest-monero-rpc.sh`. The installer restore uses `restore-live-state-verdict.sh` for the configured-wallet comparison and bounded P2Pool startup window, with controller restoration and crash cases checked by `selftest-restore-p2pool-startup.sh`. The post-commit fault leg uses `chain-fault-timing.sh` to read the live dashboard debounce and prove the before/after window; `selftest-chain-fault-timing.sh` covers its deadlines and negative controls. The XvB stubbed polling fixtures share `tests/os/xvb-selftest-clock.sh`; `tests/os/selftest-xvb-poll-clock.sh` checks independence from host scheduling. Other legs carry a `--self-test` driven from tier 1 by `tests/stack/test-harness-tooling.sh` or `tests/os/selftest-row-payloads.sh`, so its logic is provable without a KVM. |
| `tests/runner/` | The pinned Linux image `make test-container` runs the other tiers inside, so a macOS or Windows host reaches CI's verdict. Built and CVE-scanned by `test-images.yml`; reaches no user. |
| `scripts/lint/` | Gates invoked by `make lint`; selftests live beside the gate they exercise. `proof-manifest.py` generates `tests/proof-manifest.json`, the gate-to-test contract described in [testing-strategy.md](testing-strategy.md#proof-manifest). |
| `scripts/watch/` | Scheduled checks invoked by `.github/workflows/`. |

`tests/os/install-keep-plant.sh` stages the reinstall dashboard image in the guest,
with sub-step failure diagnostics and cleanup; `tests/os/selftest-install-keep-plant.sh`
drives command failures without mounting a disk or starting Podman.

The daily soak reader is `tests/os/soak-probe.sh`. Its fixed remote collector is
`soak-read.sh`, local derivations and live-read verdict are in `soak-record.sh`, and
extended canned cases are in `soak-selftest.sh`, all under `tests/os/`. The workstation
helper `soak-local.py` supplies portable UTC, hashing, decoding and bounded SSH execution.
Its `--self-test` is run by `tests/stack/test-harness-tooling.sh` on Linux and by the
Shell workflow on macOS with system and Homebrew Bash; the provision phase exercises `--read`
on the guest without opening a soak window.

`os/overlay/pithead-boot-version` supplies the display-only menu version for boot, image
creation and disk installation. `tests/os/selftest-build-label.sh` checks all three
writers and the release refusal. `tests/os/build-label-fixture.sh` stamps only debug test
rootfs, and `tests/os/build-label-boot-leg.sh` checks first-menu serial titles.

`tests/os/phases/install-rig.sh` covers the RigForge installer-to-internal-disk path.
`tests/os/selftest-install-rig.sh` checks its lifecycle and verdict.
`tests/os/selftest-install-rig-dispatch.sh` exercises the host loop’s rig/keep dispatch and card-before-erase order.

The mini-stack's `test-boot-health-proxy.sh` renders Caddy against the real dashboard;
`boot-health-proxy.py` verifies boot-probe accounting and network forgery controls,
including the loopback upstream supplied by `boot-health-front-proxy.py`.
The provision reboot leg streams `tests/os/boot-probe-evidence.py` into the deployed
dashboard using the same retained-log reader as the summary to check the current boot
marker, header redaction and zero failures, then
one failure after an external wrong-password attempt;
The complete pre-boot log directory is archived before reboot to isolate the controlled window.
`selftest-boot-probe-evidence.sh` checks its negative controls, archive behavior,
diagnostic redaction and delayed current-boot commit.
The checks retain assertion errors and bounded counts in the battery output; raw request,
header and user values are omitted. Bounded current/rolled-log counts expose discarded
records; effective Caddy configuration is reported only as matcher/log-destination flags.

The reset-dashboard phase is `tests/integration/lib/run-reset-dashboard.sh`; its rollback-protected
live path checks directory targets, ownership, chain continuity, service health and resumed mining.
Harness help lives in `tests/integration/lib/run-usage.sh`; argument parsing stays in `run-cli.sh`.

The harness entry points retain their command-line interfaces. Live integration
and appliance runs require a reserved host; local selftests do not start a VM.
`tests/integration/lib/tari-readiness.sh` supplies the running-state battery's fresh
required-Tari observation. `mergemine-probe.sh` in the same directory binds the gRPC
proof to the current container epoch. Their pure controls live in
`tests/integration/selftest/selftest-run-state-tari-observation.sh` and
`tests/integration/selftest/selftest-mergemine-readiness.sh`; Make discovers both through
the existing selftest glob.
Coordinator connection announcements and unchanged-apply miner calls are covered by
`tests/stack/test-connection-announce.sh`; the lifecycle phase runs
`tests/integration/lib/run-connection-announcements.sh` against the deployed DIY CLI.
Its `tests/integration/tools/connection-setup-pty.py` driver answers the real setup prompts
and bounds the child process and captured output.
`tests/integration/lib/run-channel.sh` identifies appliances through the shipped CLI
and records counted `by-design` skips for the connection, wallet supersession and wallet
recovery checkout probes; failed identification leaves those probes binding.
`tests/integration/selftest/selftest-probe-channels.sh` covers the channel decision,
skip accounting and missing DIY tools without starting containers.
`tests/integration/lib/xvb-off-dwell.sh` supplies the live disabled-XvB dwell observation
for deploying scenarios and read-only checks; `selftest-xvb-off-dwell.sh` exercises
its log, clock, rejection and transport controls without a daemon.
The source-image module supplies shared read-only lifecycle latch/marker diagnostics to the
connection probe and lifecycle runner. The image fixture uses the shared
`assert_mining_probe_ready` in `run-matrix.sh` to settle a legitimate restore-induced hold.
Its diagnostic, readiness and image selftests use fake Docker I/O.
The provision phase streams `tests/os/appliance-local-miner-leg.sh` to the guest to prove
both local-miner toggles converge without rebooting.
The appliance-only `os/overlay/pithead-miner-recovery` timer recovers a disconnected active
local miner, restarting at once when the proxy container was recreated since its last reading. An unreadable
workers reading leaves its state untouched, and the backup restart defers local-miner provisioning so the timer
alone restarts the miner;
`tests/os/selftest-miner-recovery.sh` covers its decision window, recreation fast restart and refusals.
On a rig the same timer reads the rig's own XMRig `/2/summary` and restarts `xmrig.service` after 120 seconds
without a pool connection or with zero hashrate and no share progress, at most once per 300 seconds;
`tests/os/selftest-miner-recovery-rig.sh` covers it. The rig share leg's strand injection is also removed
90 seconds after the strand is witnessed, so a stranded rig cannot hold the coordinator's miner blocked.
`tests/os/appliance-miner-recovery{,-leg}.sh` proves per-worker accepted-share progress after
dashboard backup on the stack phase’s synced guest, using a reversible loopback strand.
Trial receipts distinguish backup completion, strand detection, unchanged proxy identity with
changed start time, local reconnection, the fast-restart journal line (required whenever the
installed watchdog carries that path) and accepted shares. They record the installed watchdog
checksum and unit states; an absent-watchdog control requires both units to be absent and inactive.
Failed guest verdicts print local worker counts and bounded watcher, recovery and miner journals
before cleanup. A recovery-failure receipt requires an observed strand, valid proxy checks,
readable workers and verified cleanup; injection, precondition and cleanup failures do not qualify.
`tests/os/selftest-miner-recovery-diagnostics.sh` exercises these distinctions and diagnostic order.
The watcher polls for the rig to reconnect before recording the strand; separate journal
budgets retain its early failures alongside mining activity. `selftest-miner-recovery-watcher.sh`
requires both a connected rig and a nonzero aggregate before the injection is removed.
The rig share leg repeats the backup trial while a real rig stays connected.
`tests/os/appliance-earnings-leg.sh` checks that the provisioned dashboard serves the checkout’s
parser and earnings modules through authenticated Caddy; `selftest-earnings-assets.sh` rejects
old, missing, redirected and unrelated responses without a guest.
The address-watch provision leg in `tests/os/appliance-address-watch-leg.sh` checks certificate
SAN coverage and the deployed dashboard recovery assets through TLS, then executes the served
fingerprint instruction over SSH. Its refusal controls are in `tests/os/selftest-dashboard-recovery.sh`.
The shared dashboard request poller uses `tests/os/control-request-evidence.sh` for allowlisted
transport metadata, failure snapshots and bounded control transport recovery; its selftest runs through
`tests/os/provision-browser-submit.sh --self-test`. `tests/os/selftest-control-admission.sh` covers
connection refusal before delivery, stale previews and single delivery after an ambiguous response.
The image-upgrade phase also runs `tests/os/image-upgrade-certificate-leg.sh`: a real
GUI update and reboot with a nonpersistent guest address present before and after boot.
`image-upgrade-browser-host.py` uses the host Python runtime to restore that address
only after observing a new boot,
its absence and Caddy running. `image-upgrade-browser.mjs` keeps the original browser
tab, accepts the initial certificate once, signs in through the sign-in page, and checks
the served fingerprint, key and canonical SANs plus automatic recovery. The browser runs in a container pinned by tag and
digest to the Playwright release matching the locked `@playwright/test`;
SSH credentials stay on the host; Node runs only inside the browser container.
`selftest-image-upgrade-browser.sh` exercises the
certificate comparison and bounded orchestration controls without Docker or a guest and
fails when the image pin drifts from the locked library version.

The image-upgrade phase ends with `tests/os/image-upgrade-local-chain-leg.sh` (#2225), the full local-chain
gate. `PITHEAD_OS_LOCAL_CHAIN_ROOT` names a bench directory on a reflink filesystem that holds `chain.img`, a raw
XFS image (reflink enabled) whose top level has a pruned `monero/` data directory synced to within the miner-share budget of the network tip, and an empty
writable `copies/` directory. The leg clones `chain.img` with `cp --reflink=always`, attaches the clone to a fresh
guest as the `pithead-chain` virtio disk, and runs `image-upgrade-guest.sh` in local-Monero mode with the clone as
the Monero data directory. `local-chain-continuity.sh` plants a sentinel and fingerprints the directory. Before the
baseline starts it proves the rollback net by corrupting the stopped directory and restoring it through
`capture_state_snapshots` and `restore_state_snapshots`. While the candidate runs, the gate's
`IMAGE_UPGRADE_CHAIN_PROBE` hook (read in `tests/integration/lib/live-gates.sh`) fingerprints the directory again, because the
gate restores the baseline when it ends. The leg emits one row each for the sentinel, the LMDB
directory, the absent resync (`data.mdb` never shrinks, beside the gate's own height-prefix assertions) and the restore,
and a row that the source image was not modified. With the key unset the phase records one counted `by-design` skip at its
start, so the proof exists only on a bench that carries the root. `selftest-local-chain-continuity.sh` injects each fault and
shows the matching check go red without a guest.

The lifecycle phase uses `tests/integration/lib/run-tari-background-sync.sh` to prove
continued Monero hashing through a Tari off-to-local apply and warm-chain catch-up.
The provision and setup-defaults phases check firstboot and system journals for bcrypt credentials with
`tests/os/credential-journals.sh`; `selftest-credential-journals.sh` covers leaks and unreadable journals.
The provision phase streams `tests/os/tor-recovery-refusal-guest.sh` after initial provisioning
settles to require a healthy Tor guard refusal without unexpected-abort advice;
`selftest-tor-recovery-refusal.sh` proves the assertion fails on pre-fix CLI dispatch.
Password fixture cleanup lives in `tests/os/appliance-password-fixture.sh`, sourced and selftested by the config-approval leg.
The Tari-mode unreadable-config branch streams `tests/os/caddy-failure-evidence.py`
through `caddy-failure-evidence.sh` for a bounded, allowlisted guest snapshot;
`tests/os/selftest-caddy-failure-evidence.sh` exercises collection and the failure branch.
The opt-in KVM `tor-heal` phase streams `tor-heal-guest.sh` into an isolated guest
to prove saturated-history recovery and the disabled control with production timers. The
opt-in KVM `tor-heal-exhausted` phase streams `tor-heal-exhausted-guest.sh` into its own guest
to prove a spent NEWNYM budget still reaches the state reset on an unsaturated history. The opt-in
KVM `tor-heal-dropcells` phase streams `tor-heal-dropcells-guest.sh` into its own guest to prove the
ladder's 60-minute disruptive spacing while circuit-create cells are dropped on an open channel.
The opt-in KVM `p2pool-heal` phase streams `pool-heal-guest.sh` into a guest to prove the dashboard's
zero-peer P2Pool restart through the appliance control path; `run-pool-peer-loss.sh` is the `fault-injection` leg that
cuts a live P2Pool's peers.
`tests/os/netwatch-window.sh` wraps the battery's passive netwatch capture windows (#4196) around first boot
and reboot, the update cycle, one hour of mining per role and both set-up-again legs; the recorder runs on
the KVM host at the virbr0 vantage and the `tests/netwatch/` classifier's verdict lands as a non-required
row, so a silent or dead capture reads as a failure without ever gating a phase. A window with an
unexpected flow also prints one line per flow that survives the bench log's address redaction, with
`dst-host: www.debian.org` on a flow to one of that name's IPv4 addresses as the KVM host resolves it,
and one line counting the guest setup journals' `htpdate` time sets, which attributes no flow. A failed name lookup or journal read is printed as such. A phase that returns
before its window closes leaves nothing running: the run's `cleanup` calls `netwatch_window_abort`, which
tears the recorder container down and prints a red row for the unclosed window.
The opt-in KVM `monerod-redial` phase streams `monerod-redial-guest.sh` into a guest to prove the dashboard's
monerod re-dial after a Tor restart, the peerless restart, its cooldown and daily cap through the appliance control path.
The opt-in KVM `api-poll` phase streams `api-poll-guest.sh` into a guest to compare one hour of Podman API
journal lines without and with the shared container snapshot, and to name the clients by stopping them (#4887).
The opt-in KVM `monerod-powercut` phase (`phases/monerod-powercut.sh`, verdicts in `monerod-powercut-verdict.sh`) cuts a
provisioned guest's power without a flush at timed offsets from monerod's start, to reproduce #2773.
The restrictive-checkout image probe is `tests/stack/standalone/test_image_permissions.sh`,
run by image CI and the lifecycle phase through `run-source-image.sh`.
The wrapper-entrypoint probe is `tests/stack/standalone/test_entrypoint_drain.sh`, run by the
P2Pool and XMRig Proxy image build jobs. It checks that the daemon's last lines, exit status and
`docker stop` shutdown reach the container log through the retry-line filter.
`tests/stack/test-xmrig-proxy-entrypoint.sh` runs both entrypoints on the host with stub daemons:
a `date` stub steps the filter's clock across the one-minute limit, and a second stop signal
arrives while the filter drains. `ENTRYPOINT_RUN_DIR` moves the entrypoint's fifo and `.proc`
link out of `/tmp`; `tests/stack/lib.sh` points it into the suite's sandbox, and the images and
Compose never set it. The e2e running-state
battery (`tests/integration/lib/run-state.sh`) reads the socket proxies' container
logs with `service_log_count`, whose control is
`tests/integration/selftest/selftest-service-log-count.sh`.
The offline image assertion is `tests/stack/standalone/test_tor_saturated_image.sh`,
run by the Tor image build job. It verifies either startup repair of all 1000 abandoned
observations and an empty persisted history, or the legacy warning and shutdown-write
behavior, then checks stop/move/start recovery. Failures print the phase, the last 80
offline daemon log lines and circuit-build state fields; authentication cookies stay private.
Retained circuit-build bins after automatic repair and retained saturation after final
recovery fail explicitly; neither can reach the completion marker.
Its Docker-free controls are in `tests/stack/standalone/test_tor_saturated_fixture.py`,
run by `make test-tools`.
Bundle staging into the guest is bounded and reports through `staging-failure-evidence.sh`; the
floor-fallback leg stages separately from `os-update` (`selftest-floor-staging.sh`, #3049).
The uplink network file in `os/rootfs/Dockerfile` takes DHCP over IPv4 only and sets `IPv6AcceptRA=no`;
`tests/os/selftest-uplink-network.sh` pins both (#4711). The appliance ships no interactive network
config, so the wired file stays DHCP on any `en*` or `eth*` link, without router-advertised or DHCPv6 addresses, DNS or NTP.
Use `scripts/sanitize-test-log.sh` for bounded build and serial-log excerpts, as
described in the [AI workflow](ai-workflow.md).

The hardening onion checks live in `tests/integration/lib/run-hardening.sh` and use
`run-onion-targets.sh` for independent clients. `hardening-onion-state.sh` and
`hardening_onion_state.py` protect recovery copies under `backups/` and restore the environment
and hidden-service identity, leaving the CLI's recreate marker so the restore apply recreates
diverged services. The safety EXIT hook also restores an interrupted phase, and finishes a
restore that was itself interrupted. The snapshot arms that hook unless the run already armed it.
`arm_safety_abort_restore` leaves an installed hook and the handler it displaced as they are, so a
hardening phase after a green `rotate-secrets` phase re-arms the safety restore and still runs one
hook at exit. `restore_run_baseline` in `run-safety.sh` finishes a failed phase restore before the
run-level restore.
`selftest-hardening-onion.sh` runs the Docker-free checker on the fake box in
`hardening_onion_fixture.py`, state failure controls, the checker's scope checks, the
interrupted-restore check and the EXIT hook arming checks;
`selftest-hardening-control-units.sh` covers isolated control-unit ownership.
`selftest-onion-probe-stage.sh` covers categorical external-probe diagnostics and stage reset.

The lifecycle phase uses `tests/integration/lib/run-lifecycle-tls.sh` to compare Caddy's
served leaf, canonical SANs, public key and a local digest of its stored private keys
across stopped-stack restore and dashboard password apply. Its pure failure controls
are in `tests/integration/selftest/selftest-lifecycle-tls.sh`;
`tests/os/selftest-tls-continuity.sh` exercises appliance minting with transient address
loss, canonical reordering, genuinely new SANs and unusable pairs.

The e2e hardening phase runs `tests/integration/lib/access_log_retention.py`
against real Caddy requests and the deployed access API. It verifies wrong-password
failures past the old tail limit and native gzip rotation;
`tests/integration/selftest/selftest-access-log-retention.sh` runs its Docker-free
undercount and failure controls.

## What stays at the root

- Runtime contracts: generated `pithead`, `pithead-completion.bash`,
  `docker-compose.yml`, `config.*.json`, `cosign.pub`, and `VERSION`.
- The public bootstrap script, `install.sh`, whose URL is a published interface.
- GitHub and contributor entry points: `README.md`, `CONTRIBUTING.md`, `LICENSE`,
  `SECURITY.md`, and `CODE_OF_CONDUCT.md`.
- Shared agent guidance: `AI_RULES.md`, with relative symlinks from `AGENTS.md`,
  `CLAUDE.md`, and `.cursorrules`.
- Tool-discovered configuration such as `.editorconfig`, `ruff.toml`,
  `biome.json`, and `.pre-commit-config.yaml`. A linter that takes an explicit config
  path instead — yamllint, markdownlint, hadolint, lychee, taplo, gitleaks, trivy — is
  pointed at `.config/` (the invocation is single-sourced in the Makefile or, for
  trivy and gitleaks, in the CI job that runs it).

Release bundles and appliance images use explicit file lists. Moving a source
file does not authorize adding development tools or private evidence to an image.

For test tiers and placement, read [testing strategy](testing-strategy.md) and
[testing guide](testing-guide.md). For configuration values, read
[configuration](../configuration.md). The wizard spool-file protocol is in
[appliance wizard](appliance-wizard.md#host-and-page-spool-files).

Dashboard receipt identities live in `dashboard/mining_dashboard/service/payout_identity.py`.
`dashboard/mining_dashboard/service/mining_store.py` scopes receipt reads, inserts and cursors;
`dashboard/mining_dashboard/service/payout_alert_store.py` queues failed payout alerts for retry, driven by `payout_sync.py`.
`dashboard/mining_dashboard/service/storage_schema.py` migrates legacy receipts to `unknown`.
The wallet-switch regressions are
`dashboard/tests/service/test_payout_wallet_identity.py` and
`dashboard/tests/web/views/test_payout_wallet_identity.py`.

Payout confirmation validates private view scalars in `lib/pithead/25b-payout-keys.sh`; the wallet
entrypoints select storage by address/key fingerprint. `tests/stack/test-payout-wallet-pairs.sh`
proves matching keys, derivation, selection and checked legacy adoption. The Tari entrypoint's
`build/tari-wallet/legacy-address.sh` reads the pinned wallet's address RPC from a private database
copy. The isolated `tests/integration/payout-pairs/run.sh` fixture exercises matching adoption and
an upgrade with a changed pair without changing the mining stack's payout configuration.
Code that expands a view key, including a loop over every `.env` value, turns xtrace off first so
that `bash -x` output does not contain view keys; other credentials can still appear in a trace.

The setup wizards share host disk budgets through `lib/pithead/11b-wizard-disk-budget.sh`;
the appliance publishes them beside the disk inventory for both submission paths.

`tests/os/phases/setup-defaults.sh` proves a fresh appliance with the wizard defaults,
without the explicit Tari opt-in used by the general provision phase.

Persistent DIY HugePages boot configuration lives in `lib/pithead/37a-grub-hugepages.sh`;
`lib/pithead/37-kernel-tuning-and-preflight.sh` calls it during setup.
`tests/stack/test-grub-hugepages.sh`, loaded alongside the wizard setup suite, covers cloud
drop-in precedence, ISO defaults, idempotency and generated-entry failures.

The e2e wrapper captures required pre-run systemd unit states through
`tests/integration/lib/restore-unit-state.sh`. Restoration checks their capture records before
unit removal; `tests/integration/selftest/selftest-restore-unit-capture.sh` covers failed reads
and state lost between preflight and restoration.
