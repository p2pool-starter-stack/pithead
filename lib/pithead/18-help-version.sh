show_help() {
    cat <<EOF
Usage: $0 <command> [options]

Manage the P2Pool / Monero + Tari merge-mining stack.

Setup & configuration:
  setup [--skip-optimize] [--skip-deps]
                            First-time setup: dependency check, interactive config, Tor
                            provisioning, kernel optimization, and start.
                              --skip-optimize  skip the kernel/GRUB HugePages tuning.
                              --skip-deps      skip dependency detection/install (for
                                               unsupported or custom setups).
  apply [-y|--yes] [--dry-run [--porcelain]]
                            Re-read config.json and propagate changes: previews what will
                            change, warns before anything disruptive, then recreates only
                            the containers that need it. Use this after you edit config.json.
                              -y, --yes        apply without the confirmation prompt.
                              --dry-run        print the change preview and stop; nothing is
                                               written or recreated.
                              --porcelain      with --dry-run: machine-readable preview lines
                                               (FLAG<TAB>KEY<TAB>MESSAGE), used by the
                                               dashboard control runner.

Lifecycle:
  render                    Regenerate every derived file (.env, Caddyfile, service
                            configs, host units) from config.json without touching
                            containers. The appliance runs this on every boot; run it by
                            hand after replacing the program under an existing config.
  up                        Start the stack.
  down                      Stop the stack.
  restart [tor|monerod]     Restart the stack — or one container: 'tor' rebuilds
                            circuits when Tor clearnet egress is stuck (drops and rebuilds
                            all Tor circuits; a local monerod restarts alongside);
                            'monerod' re-dials peers when the node reports not
                            synchronized after a Tor restart.
  upgrade                   Re-render generated config and rebuild/restart the stack after
                            an update — a 'git pull' on source installs, or an extracted
                            release bundle (the dashboard's one-click upgrade runs this).

Inspection:
  logs [service]            Follow logs for all containers, or a single service.
  status                    Show container status + health-check every expected service
                            (warns about anything down; non-zero exit if so).
  test-alert                Send one marked test message through every configured Telegram,
                            webhook, and ntfy sink. Reports each result without printing its
                            URL or token; Healthchecks is excluded because a ping moves its
                            dead-man switch.
  tor-recover check|apply   Check saturated Tor history with stalled Monero or bootstrap;
                            apply backs up only circuit state and restarts Tor after a
                            persistent cooldown. Requires explicit operator action.
  doctor [--json]           Read-only diagnostics: deps, Docker, AVX2, HugePages, RAM/disk,
                            .env/onion state, and container status — a paste-able health report.
                              --json           machine-readable report on stdout (the human
                                               report moves to stderr); same checks, same
                                               non-zero exit on critical failures.
  support-bundle            Collect a chmod-600 .zip for a bug report: host facts, doctor
                            (prose + JSON), masked config, redacted .env, every container's
                            log for the window and the DIY pithead units' journal, with a
                            manifest. [--since TIME] [--until TIME] (RFC 3339, UTC) or
                            [--hours N, default 72]. Read-only; nothing leaves the box.
  recovery-bundle           Appliance only: collect the same redacted bundle from the journal
                            alone — no dashboard, no container engine, no network — for a box
                            whose stack is down. Prints the archive path under /data.
                            [--hours N, default 72].
  version, -V, --version    Print the installed stack version (offline; no update check).

Maintenance:
  reset-dashboard [-y|--yes]
                            DESTRUCTIVE: wipe and recreate dashboard/p2pool data.
                              -y, --yes        skip the confirmation prompt.
  config-reset [-y|--yes]   DESTRUCTIVE: clear the configuration and reopen the setup wizard,
                            keeping every data directory — chains, wallets, Tor onion keys, and
                            dashboard history all stay, so reconfiguring costs no resync. Removes
                            config.json, the files rendered from it, and the machine-role marker
                            that holds the wizard shut, then (on the appliance) reboots into
                            first-boot setup. Type-to-confirm unless -y.
                              -y, --yes        skip the confirmation prompt.
  factory-reset [-y|--yes]  DESTRUCTIVE (appliance only): erase the whole data partition back to
                            a blank machine — chains, wallets, Tor keys, and settings all go — then
                            reboot into the setup wizard. The chain resync that follows costs days;
                            reach for config-reset first. On a normal install, 'uninstall' is the
                            clean exit instead. Type-to-confirm unless -y.
                              -y, --yes        skip the confirmation prompt.
  backup [--with-chains] [--no-encrypt] [-y|--yes]
                            Write a timestamped, chmod-600 archive under backups/ holding the
                            irreplaceable bits: config.json, .env, Caddyfile, the Tor data dir
                            (onion keys), and the dashboard's database (your hashrate history &
                            settings). Blockchains are excluded unless --with-chains.
                            Encrypted by default (openssl AES-256-CBC + PBKDF2, .tar.gz.enc):
                            prompts for a passphrase, or reads PITHEAD_BACKUP_PASSPHRASE for
                            unattended runs. With --yes and no passphrase set, falls back to a
                            plaintext tar.gz with a warning.
                            If the stack is running, backup stops it for a consistent copy and
                            starts it again when it's done.
                              --with-chains    also include the blockchain data (large).
                              --no-encrypt     write a plaintext tar.gz (the pre-v1.4 format).
                              -y, --yes        skip the confirmation prompts (low free space,
                                               and stopping a running stack).
  restore [-y|--yes] <archive>
                            Restore validated config, generated secrets, Tor identity, and
                            dashboard data; regenerate .env and Caddyfile from the config.
                            Prompts before overwriting and fixes Tor ownership. Detects
                            encrypted (.enc) vs plaintext archives by content.
                            Asks for the passphrase (or reads PITHEAD_BACKUP_PASSPHRASE) and
                            fails before touching anything if it's wrong.
                              -y, --yes        restore without the confirmation prompt.

  uninstall [-y|--yes]      DESTRUCTIVE: the clean exit. Removes everything pithead put on
                            this host — containers, images, the caddy_data/wallet_data/
                            tari_wallet_db volumes, this checkout's control-runner units, the
                            egress firewall rules, .env, Caddyfile, and every other pithead-
                            derived file and directory — and deletes NO data, on any flag.
                            Keeps what is yours: config.json, backups/, and the data dirs
                            (chains, Tor onion keys, dashboard DB). Prints all three columns
                            (removed / kept / left behind for the machine) and the exact
                            command to delete the rest, if you want it gone. Type-to-confirm
                            unless -y.
                            Refuses in a pithead-vX.Y.Z dir that 'current' does not point
                            at: it would stop the live stack. Run it in the live dir.
                              -y, --yes        skip the confirmation prompt.

  firstboot-wizard [--cli]  Browser-first setup for an unconfigured checkout: serves a
                            token-gated form on http://<this-host>/ (the dashboard image in
                            wizard mode), validates the answers host-side, then runs setup.
                            A pre-seeded config.json skips the form; --cli runs the terminal
                            wizard instead. The one-time token prints here. Five wrong tries
                            from one network peer pause new authentication for 60 seconds;
                            retry the same token. The wizard and authenticated sessions keep
                            running. See $DOCS_URL/docs/appliance.md.

  load-images               Load the baked container-image archives (/opt/pithead/images)
                            into the engine when their content changed since the last load.
                            The boot path runs this on every boot — a reinstall or update
                            that ships new images converges without any wizard involvement.

  local-miner               Converge this machine's RigForge worker to what the machine is.
                            On a coordinator that follows local_miner.enabled: RigForge's
                            setup in appliance mode when it is on (the miner points at this
                            machine's own stratum), the miner stopped when it is off. On a rig
                            it follows rig.json instead — that machine has no stack, and the
                            miner is the whole of it. The boot path runs this on every boot;
                            a no-op outside the appliance.

  os-update BUNDLE [-y|--yes] [--allow-downgrade] [--reboot]
                            Install an OS update bundle into the spare A/B slot (appliance
                            only — runs 'rauc install'). Refuses a bundle older than the
                            running OS (a signed downgrade re-opens fixed holes), and refuses
                            one below the /data migration floor outright. When this system is a
                            debug build (SSH baked in) and the bundle is not, it warns and asks
                            first: that install removes the SSH channel driving it. On success it
                            says the update is written to the spare slot, that this machine keeps
                            running the current version until it reboots, and the exact reboot
                            command.
                              -y, --yes          skip the confirmation prompt; with --reboot,
                                                 also skip the reboot confirmation. Refused
                                                 across a debug/release variant change and for
                                                 a bundle with no variant stamp: that install
                                                 must be confirmed at the prompt.
                              --allow-downgrade  install an older bundle on purpose (does not
                                                 override the /data migration floor).
                              --reboot           reboot to finish the update once it is
                                                 installed (asks first unless -y is given).

  rig-update check          Rig-side OS updater (rigs only). Starts Tor through the image's
                            on-demand client, reads the hardened release channel, prints the
                            running and available OS versions, stops Tor, installs nothing.

  rig-update install [--tag T] [--max-version V]
                            Downloads the signed bundle over Tor into /data (resumable,
                            refused up front when /data lacks the room), verifies it against
                            the baked release keyring with the same refusals as every other
                            door (signature, compatible, variant, no downgrade, equal
                            refused, /data migration floor), refuses while the other slot is
                            uncommitted or an update is pending, then writes the spare slot
                            and reboots. The intent and the post-boot verdict live in
                            rig-update.json on /data. --tag names an exact vX.Y.Z release;
                            --max-version is a semantic ceiling the target must not exceed.
                            Every refusal keeps the rig mining and names its reason in that
                            status file; the bundle and its partial are deleted on every
                            outcome.

  onion-client-key          Print the Tor client-auth line for the dashboard onion —
                            the client PRIVATE key, kept out of 'status'. Add it to your Tor
                            client's ClientOnionAuthDir to reach a client-auth'd onion.

  rotate-dashboard-onion [-y|--yes]
                            Mint a fresh dashboard .onion address and client-auth key;
                            the old address and any client keys you handed out stop working.
                              -y, --yes        skip the confirmation prompt.

  control-run-pending       Process queued dashboard control requests: validate each
                            intent and run 'apply --dry-run' (preview), 'apply -y' (commit),
                            or a release upgrade (target verified against the GitHub
                            release API host-side). Normally fired by the pithead-control
                            systemd path unit when dashboard control or tor.auto_heal is
                            enabled; with general control off, only Tor healing is allowed.

  egress-run-pending        Close completed clearnet-sync firewall exemptions when dashboard
                            control is off. Normally fired by pithead-egress-sync.path.
  egress-status             Check the Tor-only egress firewall and write the verdict to
                            the dashboard (control results dir). Read-only. Normally
                            fired every 2 minutes by the pithead-egress timer.
  lan-guard-check           Check the live LAN-only source rule. If it is missing,
                            invalidate the node start marker and stop nodes that
                            publish LAN ports. If it is live, start a node that
                            crashed (non-zero exit). Fired by pithead-lan.timer.

  render-quadlet [--env FILE] [--out DIR]
                            Render Podman Quadlet units (the appliance runtime) from a
                            rendered .env — the second render target beside docker-compose.
                            Defaults: --env .env, --out ./quadlet. Local-node units
                            are emitted when their profile is active. The os/quadlet/
                            fixtures pin this output byte-for-byte.

  rotate-secrets [-y|--yes]
                            Regenerate the stack's internal credentials: the local Monero
                            RPC password, the stratum access-password (only when
                            p2pool.stratum_password is "auto" — every rig must then update its
                            'pass'), and the xmrig-proxy control-API token. Recreates the
                            affected containers; old values stay in timestamped .bak-* copies.
                              -y, --yes        skip the confirmation prompt.

  help, -h, --help          Show this message.

Commands can be chained: '$0 apply upgrade' runs both in order, stopping at the
first failure. Chainable: apply, up, down, restart, upgrade, status, doctor, backup.
Contradictory chains (e.g. 'up down', duplicates, anything after 'down') are
rejected before anything runs.

Tab-completion: 'source pithead-completion.bash' (bash; zsh via bashcompinit) —
see $DOCS_URL/docs/operations.md.

Workflow: edit config.json, then run '$0 apply'.
EOF
}

show_version() {
    local ver="unknown"
    [ -n "$PITHEAD_VERSION" ] && ver="v$PITHEAD_VERSION"
    if is_source_checkout; then
        [ -n "${PITHEAD_GIT_COMMIT:-}${PITHEAD_GIT_BRANCH:-}" ] || export_git_provenance
        echo "pithead dev (${PITHEAD_GIT_BRANCH:-unknown} @ ${PITHEAD_GIT_COMMIT:-unknown}, VERSION ${PITHEAD_VERSION:-unknown})"
    else
        echo "pithead $ver (release images $STACK_VERSION)"
    fi
}
