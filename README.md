<div align="center">

<img src="./docs/images/pithead-mark.svg" alt="Pithead" width="120">

# Pithead

### Private Monero + Tari merge-mining stack

[![CI](https://github.com/p2pool-starter-stack/pithead/actions/workflows/ci.yml/badge.svg)](https://github.com/p2pool-starter-stack/pithead/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)
![Platform: appliance image or Ubuntu 24.04](https://img.shields.io/badge/Platform-appliance%20image%20%C2%B7%20Ubuntu%2024.04-E95420)
![Tor](https://img.shields.io/badge/Networking-Tor--first-7D4698?logo=torproject&logoColor=white)

Docker Compose stack for Monero + Tari merge-mining on [P2Pool](https://github.com/SChernykh/p2pool),
with a [Monero](https://www.getmonero.org/) full node, [Tari](https://www.tari.com/) base node, and
a Tor daemon. Tari merge-mining is an opt-in beta: both setup wizards leave it off unless you say yes,
leave XvB off, and generate a dashboard login. Networking is Tor-first by default; see the
[privacy guide](docs/privacy.md) for its scope and exceptions.
The `pithead` script renders config, provisions Tor, and drives docker-compose.
It ships two ways: **Pithead OS**, a bootable appliance image for a machine you dedicate to
mining, and the **Compose stack** you run on a host you manage.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/images/launch/hero.png">
  <img alt="Pithead — live mining dashboard" src="./docs/images/launch/hero-light.png">
</picture>

</div>

---

## What it does

- ⛏️ **P2Pool payouts, Tari merge-mined.** Mines Monero on [P2Pool](https://p2pool.io/): no pool
  operator, no pool fee, rewards paid to your own wallet; the optional project donation is off
  by default. Every hash can merge-mine Tari on the same work — the appliance's setup wizard
  asks, and a machine that declines mines Monero alone.
  P2Pool's PPLNS payouts are lumpy, and Tari's solo merge-mining payouts are lumpier still;
  see [payout expectations](docs/dashboard.md#earnings--expected-vs-actual).
- 🧠 **XvB switching engine.** Watches the XMRvsBeast raffle and shifts hashrate to hold your tier,
  donating the minimum needed and routing the rest to your P2Pool payouts.
- 🧅 **Tor-first networking.** A built-in Tor daemon gives P2Pool an onion address, and the Monero
  and Tari nodes one each while they run locally. Upstream runtime traffic uses Tor by default;
  the [privacy guide](docs/privacy.md) maps the firewall's scope, opt-in clearnet paths,
  directly dialled remote nodes, and one-time install downloads.
- 🔌 **One endpoint for every rig.** Point all workers at a single address on port `3333`. No wallet
  address in the miner config for [workers pointed at Pithead](docs/workers.md#already-have-miners-connect-them);
  the stack routes the hashrate.
- 📊 **Live dashboard, with history.** Hashrate, the P2Pool/XvB split, the PPLNS window, and
  per-worker stats over HTTPS on your LAN — and a time-series store keeps blocks found, XvB credit,
  network difficulty, disk growth, and per-rig hashrate as trends, not just the latest reading.
- 🎛️ **Configure and tune from the browser.** On by default once a dashboard login is set (opt out with `dashboard.control.enabled: false`); edit
  `config.json` from a guided form — or raw JSON, with file upload — upgrade to a new release, and
  read the access and config-change audit logs. Inspecting rig configuration, retuning, and tracking
  hashrate against config versions require an adopted RigForge rig with its control token and
  control API enabled; plain XMRig rigs are monitoring only. Every change is gated host-side behind
  a login. See [Worker Inspect](docs/dashboard.md#worker-inspect) and [The Dashboard](docs/dashboard.md).
- ⚙️ **One config, tuned to your setup.** A local or remote Monero node, pruned or full, and a local
  or remote Tari node; the P2Pool tier (`main`, `mini`, or `nano`); XvB donation strategy;
  per-worker power and API settings; four alert channels; timezone, memory limits, and every privacy
  toggle — around 90 keys across 14 sections, all in one `config.json` and validated on every
  `apply`. Most have defaults you'll never
  touch. See [Configuration](docs/configuration.md).
- 💡 **Energy-aware earnings.** Set your electricity cost and coin prices — typed in, or fetched
  live from CoinGecko over Tor with the opt-in price feed — and add each rig's watts; the earnings
  card shows fiat estimates per coin, fleet power draw, efficiency in hashes per watt, and estimated
  profit after power, always stating which price the figures use.
- 📟 **Telegram operator bot.** Opt-in alerts for a downed node, a worker that dropped off, sync
  finishing, low disk, a clearnet leak, or a sustained hashrate drop — plus a daily digest and
  read-only commands (`/status`, `/hashrate`, `/workers`, `/earnings`). Routed over Tor. The same
  alerts also push to a generic JSON webhook or an [ntfy](https://ntfy.sh) topic. See the
  [Telegram guide](docs/telegram.md).
- 🔔 **Dead-man's switch.** An optional [Healthchecks.io](https://healthchecks.io/) ping tells you
  when the whole box goes dark — the one failure a monitor running *on* that box can never report.
- 💾 **Encrypted backups.** `./pithead backup` writes config, secrets, and onion keys to a single
  AES-256 archive (the blockchains too, with `--with-chains`); `restore` brings a box back on new
  hardware with the same onion address.
- 🚀 **Interactive setup.** `./pithead setup` checks dependencies, writes config, provisions Tor, and
  (on Linux) tunes HugePages for RandomX. It prompts before any GRUB change, then offers to start.
- 🔒 **Hardened defaults.** Non-root containers, SHA256-verified binaries, digest-pinned base and
  third-party images, localhost-only RPC, and two scoped Docker socket proxies: a read-only one for
  stats and a separate start/stop-only one for node-down worker failover.

---

## 📀 Two ways to run it

| | What you get | Start here |
|---|---|---|
| **Pithead OS** — the appliance | A bootable USB image that installs itself on a dedicated machine: no Linux to set up, configured from a browser, updated as one signed OS image with A/B fallback. Fallback covers the OS image only; it cannot undo a one-way data migration such as Tari v6. | [The appliance guide](docs/appliance.md#updates) |
| **The Compose stack** — DIY | The same stack on a host you manage (Ubuntu Server 24.04): you keep the OS, `pithead` drives Docker Compose. | The Quick Start below |

Choose between [connecting an existing miner, keeping a managed host, or installing the appliance](docs/getting-started.md#choose-your-next-action).
The guide separates coordinator and worker resources, disk writes, and optional local mining.

---

## 🚀 Quick Start

This is the DIY path. For the appliance, download `pithead-os-vX.Y.Z.img.xz` from
[Releases](https://github.com/p2pool-starter-stack/pithead/releases) and follow
[the appliance guide](docs/appliance.md) instead — no Linux to set up, no command line to learn.

```bash
# Fetch the latest release, check its sha256 and signature, unpack it and start setup
curl -fsSL https://raw.githubusercontent.com/p2pool-starter-stack/pithead/main/install.sh | bash
```

> Leave `config.json` absent for the setup wizard; have a Monero payout address ready, and a
> Tari payout address only if you enable merge-mining. For manual configuration, check and unpack the
> bundle by hand ([Get the code](docs/getting-started.md#2-get-the-code)), then copy
> `config.minimal.json` or `config.reference.json` and edit it before setup. The minimal file uses
> the shared wizard defaults for a new install, including Tari off; the reference file retains
> legacy absent-key values to preserve existing configs. To build from source (a `dev`
> build), e.g. to contribute, see [Install from source](docs/getting-started.md#alternative-build-from-source).
> Release archives include the generated `pithead` executable and offline operator guides; source
> clones build the executable with `make`.

> NOTE: Prereqs are Ubuntu Server 24.04 LTS, 16 GB+ RAM, an SSD (600 GB+ in either prune mode
> with both nodes local, or 370 GB+ with Tari remote; the chains grow ~100+ GB/year, so 2–4 TB
> avoids a later resize),
> and your Monero payout address (Tari is optional). Running a node on another machine cuts the disk budget —
> full sizing in [Hardware Requirements](docs/hardware.md).

`setup` checks dependencies (and offers to install them on Ubuntu), asks for your Monero address
and optional Tari merge-mining, provisions Tor, tunes HugePages for RandomX, and offers to start
the stack. Then:

1. Open the dashboard at `https://<your-hostname>` (the script prints the exact URL).
2. Wait for the initial sync. On first boot the dashboard shows Sync Mode while the required
   nodes catch up, then switches to the live view. Tari is absent when merge-mining is off. p2pool and the proxy stay
   parked until then.
3. Point any [XMRig](https://github.com/xmrig/xmrig) rig at `YOUR_STACK_IP:3333` — no wallet
   address in the miner. [RigForge](https://github.com/p2pool-starter-stack/rigforge) provisions a
   tuned worker in one command.

<div align="center">
  <img src="./docs/images/launch/demo.gif" alt="Pithead — live mining dashboard tour" width="85%">
</div>

Full walkthrough: [docs/getting-started.md](docs/getting-started.md)

> NOTE: Already have a synced Monero node? Point the stack at your existing blockchain to skip the
> wait. See [Reusing an existing node](docs/configuration.md#reusing-an-existing-node).

---

## 📚 Documentation

| Guide | What's inside |
|---|---|
| **[Pithead OS — the appliance](docs/appliance.md)** | Write a USB stick, install on a dedicated machine, configure from a browser. Signed OS image updates with [A/B fallback](docs/appliance.md#updates) for the OS only, not one-way data migrations such as Tari v6. |
| **[Getting Started](docs/getting-started.md)** | Deployment chooser, DIY setup, miner connection, first accepted work, reward checks, and stop/remove controls. |
| **[Hardware Requirements](docs/hardware.md#choose-the-arrangement)** | Coordinator only, coordinator plus a local worker, or worker only: separate sizing for each role, and how to run leaner. |
| **[Configuration](docs/configuration.md)** | Every `config.json` key, applying changes safely, reusing an existing node, and remote Monero or Tari nodes. |
| **[The Dashboard](docs/dashboard.md)** | Sync Mode, a tour of the live operational view, and the opt-in control channel: editing config, one-click upgrades, and the audit logs from the browser. |
| **[Connecting Miners](docs/workers.md)** | Point any existing rig at the stack, or spin up a tuned miner with [RigForge](https://github.com/p2pool-starter-stack/rigforge). |
| **[Architecture](docs/architecture.md)** | The eleven services (nine on a default install), the privacy model, and the algorithmic XvB switching engine. |
| **[Privacy & Network Egress](docs/privacy.md)** | Every off-box connection: what's Tor-routed, what's clearnet today, and how to harden it. |
| **[Operations & Maintenance](docs/operations.md)** | Full command reference, upgrades, backups, and troubleshooting. |

Browse the full index at **[docs/](docs/README.md)**. Contributing, or just want to know where a
subsystem lives? Start with the [repo map](docs/dev/repo-map.md) and
[contribution guide](CONTRIBUTING.md). Agents share [AI_RULES.md](AI_RULES.md);
the [AI workflow](docs/dev/ai-workflow.md) covers task ownership and appliance logs.

---

## 🏗️ How it works

The stack defines eleven services via Docker Compose — nine on a default install: a Monero full
node, P2Pool, a Tari base node, an XMRig proxy (your single worker endpoint), Tor for anonymity, the
dashboard plus switching engine, a read-only Docker socket proxy (plus a tiny start/stop-only
control proxy), Caddy for HTTPS, and two opt-in view-only wallets that confirm payouts on-chain.
Either node drops out when you point the stack at one running elsewhere.

```mermaid
flowchart TB
    %% ── External actors ──
    You(["👤 You · Browser"])
    Workers(["⛏️ XMRig Workers"])
    XvB(["🎲 XMRvsBeast Pool"])
    Net(["🌐 Tor Network / Internet"])

    subgraph stack ["🐳 Pithead"]
        direction TB

        Caddy["🔒 Caddy<br/>HTTPS reverse proxy"]
        Dashboard["📊 Dashboard<br/>+ XvB switching engine"]
        DockerProxy["🛡️ Docker Socket Proxies<br/>read-only + start/stop"]
        Tor["🧅 Tor<br/>anonymity layer"]

        subgraph core ["⚙️ Mining Core"]
            direction TB
            Proxy["🔀 XMRig Proxy<br/>:3333"]
            P2Pool["🔵 P2Pool"]
            Monerod["🟠 Monero Node"]
            Tari["🟣 Tari Node"]
        end
    end

    You ==>|HTTPS| Caddy
    Caddy --> Dashboard
    Workers ==>|"Stratum 3333"| Proxy

    Dashboard -.->|controls| Proxy
    Dashboard -.->|monitors| DockerProxy
    Dashboard -.->|"reads stats & sync"| core

    Proxy ==>|hashrate| P2Pool
    Proxy ==>|"hashrate to XvB · Tor"| Tor

    P2Pool <-->|"RPC / ZMQ"| Monerod
    P2Pool -->|merge-mine| Tari

    Monerod <--> Tor
    Tari <--> Tor
    P2Pool <--> Tor
    Tor <--> Net
    Net -.-> XvB

    classDef ext fill:#1e293b,stroke:#64748b,color:#e2e8f0;
    classDef ctrl fill:#1d4ed8,stroke:#93c5fd,color:#eff6ff;
    classDef priv fill:#6d28d9,stroke:#c4b5fd,color:#f5f3ff;
    classDef mine fill:#047857,stroke:#6ee7b7,color:#ecfdf5;

    class You,Workers,XvB,Net ext;
    class Caddy,Dashboard ctrl;
    class Tor,DockerProxy priv;
    class Proxy,P2Pool,Monerod,Tari mine;

    style stack stroke:#475569,stroke-width:1px;
    style core stroke:#10b981,stroke-width:1px,stroke-dasharray:5 4;
```

Read the full breakdown, including the privacy model and the algorithmic switching engine, in
[Architecture](docs/architecture.md).

---

## 🛠️ Common commands

Everything runs through `pithead` (`./pithead help` lists it all):

| Command | Description |
|---|---|
| `./pithead setup` | First-time interactive setup. |
| `./pithead apply` | Preview and apply `config.json` changes. |
| `./pithead up` / `down` / `restart` | Start / stop / restart the stack. |
| `./pithead upgrade` | Re-render config, then pull (bundle) or rebuild (source) the images and restart — see [Updating](docs/operations.md#updating-the-stack). |
| `./pithead logs [service]` | Follow logs (all, or one service). |
| `./pithead status` | Container status + health-check of every expected service (warns on anything down). |
| `./pithead test-alert` | Send a marked test message through each configured Telegram, webhook, and ntfy sink; Healthchecks is excluded because a ping moves its dead-man switch. |
| `./pithead doctor` | Read-only health report (deps, Docker, AVX2, HugePages, RAM/disk, onion state). |
| `./pithead version` | Print the installed stack version on one line (offline; also `-V` / `--version`). |
| `./pithead backup` | Save config, secrets, the Tor onion keys, and the dashboard's database to a passphrase-encrypted archive under `backups/` (`--with-chains` adds blockchain data; `--no-encrypt` writes plaintext; `-y` / `--yes` skips the prompts). |
| `./pithead restore <archive>` | Restore configuration, data, and validated generated secrets from an encrypted or plaintext backup; regenerate `.env`, `Caddyfile`, and the masked dashboard configuration from the configuration (asks before overwriting; `-y` / `--yes` skips the prompt). |
| `./pithead rotate-secrets` | Regenerate the stack's internal credentials after a suspected leak — see [Rotating the internal secrets](docs/operations.md#rotating-the-internal-secrets). |

Commands chain in one call (`./pithead apply upgrade` runs both, stopping on the first failure;
nonsense like `up down` is rejected before anything runs), and `source pithead-completion.bash`
adds bash/zsh tab-completion — see
[Operations › Chaining commands](docs/operations.md#chaining-commands).

Full reference: **[Operations & Maintenance](docs/operations.md)**.

---

## 🤝 Donate

The [optional hashpower donation](docs/donation.md) is off by default and appears only in releases
that publish a project endpoint; for a manual transfer, use this XMR wallet:

```
486aGn4qhH1MkaASjnEWMDN7stD1SVtPF5fvihmjffeBE5ACL1u1jU95KxiqmoiaPZMexi4R4W11MLXut66XWVVF8wjAE5R
```

Hashpower donation is unavailable; the baked destination fields ship empty. See
[Project donations](docs/donation.md) for the destination approval and validation contract.

## 📄 License

Pithead's own code is provided "as-is" under the [MIT License](./LICENSE). Bundled
third-party components keep their own licenses (two, `p2pool` and `xmrig-proxy`, are GPLv3,
shipped unmodified as separate containers). See
[`docs/THIRD_PARTY_LICENSES.md`](./docs/THIRD_PARTY_LICENSES.md).
