# Pithead OS — the appliance

A whole operating system that does one thing: run a Monero + Tari merge-mining stack
behind Tor. You write it to a USB stick, install it on a machine, and configure it from a
browser. There is no Linux to set up and no command line to learn.

If you already run Docker and would rather keep your own OS, use the
[getting-started guide](getting-started.md) instead — same stack, same dashboard, you
manage the host.

## What you need

The RAM and chain-storage figures below size a coordinator, with or without a local worker.
For worker-only, use [worker hardware requirements](hardware.md#choose-the-arrangement): it runs
no chains. UEFI, wired ethernet and boot/install media requirements still apply to both roles;
a rig can [run from the USB stick](#the-disk) without an internal chain disk.

- An x86-64 machine with UEFI you can dedicate to mining. It will be **erased**.
- 16 GB RAM or more — that is the supported floor, not a suggestion: the appliance reserves
  6 GB of it for mining at every boot. With less RAM it still boots, but it prints a warning
  on the machine's screen and shrinks that reservation — mining runs slower and everything
  else runs squeezed, at every boot until the machine has 16 GB. If that warning never reaches
  the physical console (a serial line can lose a message to a login prompt claiming it at the
  wrong moment), the line is always in the journal: `journalctl -u pithead-hugepages` on that
  machine.
- An internal SSD or NVMe with room for the chains. The stack budgets
  320 GiB for Monero in either prune mode and 200 GiB for a local Tari node, so
  **600 GB or more** runs both locally: the appliance keeps a 256 MB boot partition and two 4 GB
  system copies before your data starts, so a 550 GB disk leaves the chains short of their budget.
  On a smaller disk, run pruned Monero and point Tari at a node you already have — the setup page
  asks both questions. The 328 GiB stack budget is about 352 GB as SSD makers label it; add the
  appliance's system partitions and round up, and the disk requirement is about 370 GB. See
  [Hardware › Running a node elsewhere](hardware.md#running-a-node-elsewhere) for the totals in
  every combination.
- A wired ethernet connection. Wi-Fi is not supported.
- A USB stick, **16 GB or larger** — the image writes 5 GB to the stick, whatever the size of the download.
- A second computer with a browser, on the same network.

A coordinator with local chains runs continuously and needs an internal SSD or NVMe; do not
keep its chain data on the USB stick. A worker-only rig can run from the stick as described below.

**Set the machine to power on by itself after an outage.** This is a firmware setting, not
something the appliance can do for you, and the default on most machines is to stay off.
A mining box that sits dark until someone notices loses every hour of an outage plus every
hour until you walk past it. In BIOS/UEFI setup, look under Power or ACPI for
**Restore on AC Power Loss**, **AC Back Function**, **After Power Failure**, or
**State After G3**, and set it to power on — not "last state", which stays off if the
outage happened while the machine was already down.

## 1. Write the image to a USB stick

Download `pithead-os-vX.Y.Z.img.xz` and `pithead-os-vX.Y.Z.img.xz.sha256` from the same release
into one folder, and run the commands below from that folder.

**Check the download** before you write anything. On Linux:

```bash
sha256sum -c pithead-os-vX.Y.Z.img.xz.sha256
```

On macOS:

```bash
shasum -a 256 -c pithead-os-vX.Y.Z.img.xz.sha256
```

A good download prints `pithead-os-vX.Y.Z.img.xz: OK`. `FAILED`, `FAILED open or read` or
`did NOT match` means the file is damaged, incomplete or not in this folder: delete the `.img.xz`,
download it again and repeat the check. Do not write an image that fails it.

**Write the stick on Linux.** `/dev/sdX` is the USB stick: find it with
`lsblk -o NAME,SIZE,MODEL,TRAN`, where it is the disk with `usb` under `TRAN`. Check it twice —
`dd` will erase whatever you name.

```bash
xz -dc pithead-os-vX.Y.Z.img.xz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

`xz -dc` decompresses as it writes and leaves the `.xz` intact; the stick receives the full 5 GiB
image.

**Write the stick on macOS 14 or later** with [easydd](https://github.com/VijitSingh97/easydd),
which lists only external disks and asks you to type the disk's path before it writes. Install
[Homebrew](https://brew.sh) if you do not have it, then install easydd and `xz`, decompress the
image and write it:

```bash
brew tap vijitsingh97/easydd https://github.com/VijitSingh97/easydd.git
brew install vijitsingh97/easydd/easydd xz
xz -dk pithead-os-vX.Y.Z.img.xz
easydd pithead-os-vX.Y.Z.img
```

easydd takes only the decompressed `.img`, so leave 5 GiB free for it; `-k` keeps the `.xz` so the
checksum can be run again. Enter the stick's number from the list (check its name and size),
type its `/dev/diskN` path to confirm, then enter your password. Wait for **Done**: easydd ejects
the stick when the write finishes.

## 2. Boot the machine from the stick

First, enter the machine's firmware setup (usually Del or F2 during startup) and check two
settings:

- **Disable Secure Boot.** The stick will not boot with it enabled — the machine either
  drops back to its old system or shows a security error, depending on the firmware.
- **Set the machine to power on after power loss** (the setting from "What you need") while
  you are in there.

Then plug in the stick and ethernet, and boot. Choose the USB device in the boot menu; on
most machines that is F12, F11, or Esc during startup.

The machine first says it is starting up, and then — **after a minute or two, sometimes
longer from a USB stick** — prints the address and a one-time token:

```
  Pithead setup wizard is ready. From a browser on this network, open:
      https://pithead-wizard.local
      https://192.168.1.42   (if the name above does not resolve)

  One-time token: pit-K7M2QX
  (case does not matter, and the pit- prefix is optional)

  Your browser will warn that the certificate is not trusted. That is expected:
  this machine signed its own. Check it matches before continuing --
  SHA-256: A1:B2:C3:...
```

**The machine's network name.** Every appliance image starts as `pithead-wizard.local`, never `pithead.local`, so a second
appliance on the same network cannot answer for your coordinator. Before it announces the
name, the machine asks the network whether it is taken. If it is, it uses the first free
number: `pithead-wizard-1.local`, then `-2`, and so on. The console, the setup page, the
certificate and the cards all show the name the machine actually announces, including after
such a rename. Booting a new appliance never renames another host.

After setup the machine renames itself:

- a coordinator becomes `pithead.local`, or the name you chose in "Name this machine". If that
  name is taken on the network it uses the first free number and shows it on the console and
  the setup cards;
- a rig takes its worker name in lower case, so the router's client list shows the rig under its
  worker name and not under `pithead`. Anything but letters, digits and `-` becomes `-`, and a name
  without a letter or a digit is refused. If the name is taken, the worker name itself becomes the
  first free number, and the card says so. A rig never announces `pithead.local`.

The machine reserves the name on the network before it shows the card, so two machines set up at the
same moment show two different addresses. It renames itself only after the page closes; until then
the page stays at its `pithead-wizard` address. If another device still takes the name in between,
the console prints the new addresses. If other devices hold every name the machine tries, the card
gives its IP address instead. A USB installer never renames itself: the card shows the name
that is free at that moment, and the installed machine asks again at its first boot and prints its
address on the console.

A name the machine claims after setup is remembered, so a later boot keeps it without asking
the network again; a coordinator that was already deployed when it took this behaviour keeps its
current name the same way. A machine that runs from the USB stick remembers nothing and asks at
every boot, because the stick can move to another machine. `apply` and its preview ask before they
render, so the dashboard address, certificate and preview carry the name the machine is about to
take. When the network cannot be asked, or something on it answers for every name the machine tries,
the machine stops asking after 257 names or 90 seconds, uses the plain name and asks again at the next boot.

The worker name the setup page suggests for a rig is `rig-` and six random hexadecimal
characters, so two fresh rigs are very unlikely to suggest the same name. Setting up an installed rig
again suggests its current worker name; leaving the field blank or typing that name again keeps the
name and the rig's control token. Known limit: the page
does not check the name against the workers the coordinator already knows; a rig set up
again under an existing worker name is deliberately treated as that same rig.

**Your browser will warn you once, and that is expected.** The machine makes its own
certificate — the *same* one it keeps using for the dashboard afterwards, so you accept it once
and the warning does not return across updates, stopped-stack restores, or dashboard password
changes while that certificate covers the current names. A temporarily absent address does not
replace it. A new address or hostname that it does not cover requires a new certificate and
one new trust decision. At boot the machine waits up to 60 seconds for an IPv4 address
(`PITHEAD_BOOT_IPV4_WAIT` in the environment of `pithead-boot.service`) before it writes the
certificate and the Caddyfile; an address that arrives later is added by
`pithead-address-watch.timer` within five minutes, also while the boot is still starting, unless
another Pithead operation holds the lock then, in which case it is added on the next tick after. An unusable keypair also requires replacement. The machine —
there is no authority that could vouch for a box on your network. The warning means "nobody
else vouched for this", not "something is wrong". Compare the fingerprint on the console with
the one your browser shows under the warning's details. Stop on a mismatch; continue only after
they match. If an open dashboard tab keeps retrying after a certificate replacement, open the
same dashboard address in a new tab to inspect the warning and verify the current fingerprint
at the appliance console. Accept only the matching replacement; the original tab then
reconnects through its normal polls. To read the current dashboard fingerprint, log in at the
appliance console and run:

```bash
openssl x509 -in /data/pithead/data/tls/wizard.crt -noout -fingerprint -sha256
```

Use this current certificate, not the setup page's earlier fingerprint or the miner's stratum
TLS fingerprint. The setup page is
encrypted either way, which matters because what you type into it includes node passwords and,
if you use the advanced view, anything else in the configuration.

Nothing is wrong during the wait. The machine is unpacking the setup page, and a login
prompt with no other output is what a working machine looks like at that moment. Wait for
the token line before trying the address — until it appears there is nothing listening.

You need the token, so this step wants a monitor attached at least once.

### Setting it up without a monitor

The steps above need a display once, to read the token. You can skip that by writing to the
USB stick **after flashing it** — the stick's small `PITHEAD` volume is readable on any
Windows, macOS or Linux machine, so plug it into your laptop and drop a file on it:

- **`pithead-token.txt`** — one line with a token you choose (letters, digits and dashes),
  with at least 16 characters after an optional case-insensitive `pit-` prefix. The machine
  sanitizes it to that alphabet, keeps at most 32 characters, and uses it instead of printing
  its own, so you can open the setup page without ever seeing its console.
- **`pithead-config.json`** — a complete configuration. First boot applies it and provisions
  itself; no setup page at all. Copy `config.json` from a machine you already set up, see
  [configuration](configuration.md), or build one in
  [the configuration builder](tools/recovery-config-builder.html).

A rejected file never blocks you: the machine says so on its console and opens the normal
setup page instead.

Two cautions. A configuration file holds your payout addresses in plain text on a volume
anyone who picks up the stick can read — fine for a stick that stays in your hand, worth
thinking about otherwise. (The installed machine deletes its own copy the moment the
configuration is applied; the stick keeps yours for the next machine.) And installing to a
disk still needs someone to choose that disk: on the installation medium a pre-seeded file
opens the page with every answer already filled in, but the disk choice — the erase — is
always yours to confirm.

## 3. Install and configure it — one page

Open the address from your other computer, accept the certificate warning, and enter the
token — case doesn't matter, and the `pit-` prefix is optional. Because the machine is running
from the USB stick, one page asks for everything at once: which disk to install onto, and the
answers the miner needs. You fill it in, save the login it shows you, and the machine does the
rest — including erasing the disk only after everything else checked out.

### What is this machine?

Before the disk, the page asks what the machine is going to be. This is the first question
because it decides everything else the page asks — and, for one of the three answers, whether
the machine gets a dashboard at all.

These are three arrangements built from coordinator and rig roles; **Pithead + RigForge**
sets the coordinator's local-miner option. Compare their [hardware budgets](hardware.md#choose-the-arrangement)
and [miner connection instructions](workers.md) before choosing. Tari is optional for either
coordinator arrangement: decline merge-mining to run Monero only, with no Tari payout address
or Tari node required.

| Choice | What it produces |
|---|---|
| **Pithead** | A coordinator: p2pool, xmrig-proxy, Tor and the dashboard, plus the Monero and Tari nodes for whichever of the two you keep on this machine (the setup page asks). Does not mine itself unless you turn on the built-in miner. |
| **Pithead + RigForge** (default) | The same coordinator, plus a built-in miner on this machine's own CPU, pointed at its own pool. It is the same switch as "Mine on this machine too?" below, pre-answered — most people who put one machine on this image want it to mine as well as coordinate. Pick **Pithead** for a box that should only coordinate. |
| **RigForge** | A rig: just the miner, pointed at a Pithead you already have running. No coordinator, no containers, no chains, no dashboard. |

Picking **RigForge** collapses the rest of the page to three questions — the pool address
(`host:port`), a worker name, and an optional stratum password — because a rig holds no payout
addresses, runs no node, and serves nothing to log into. If a Pithead already answers on the
network at `pithead.local:3333`, its address is filled in for you; otherwise enter it by hand
from that machine's own "Point miners at" line. Confirming shows a summary card with the worker
name, where it mines, this machine's address and a **control token** — **not a login**, because
a rig has none. The token is shown once — a rig serves no page after this — so tap it to select it,
then copy it now. If you lose
it, the boot menu's **Set up again** with the same worker name shows the same token again
(see [The boot menu](#the-boot-menu)). It is what lets that Pithead adopt the rig: in its dashboard, under Workers, the adopt
form takes this rig's address, control port `8082` and the token. Until you do that, the rig
still mines and still appears under Workers once it connects, but its row is badged `not adopted`,
because the token guards every API on the rig — the miner's own included, so nothing else on the
network can read or change it. From then on its own console is the only place to look at it, the
same way you would watch any other machine on the network. A rig pointed at a pool with no
IPv4 address (an onion address, say) keeps the token and the read-only feed but runs with
control off, since RigForge refuses a writable path it cannot pin to one source — the card
says so and why, instead of pointing you at an adopt form the rig will not answer.
Where the machine cannot fill a line in, the card leaves that line out rather than
showing a blank beside its label: with no IPv4 address yet it tells you to read the
address off the console once the machine is up, and on the rare failure to mint a token
it says the rig cannot be adopted until it has one, and to set the machine up again.

**Pithead + RigForge** asks every coordinator question below, unchanged, and adds the built-in
miner on top. The two mining workloads on that one box do not compete for HugePages: the
appliance reserves a RandomX pool sized to its RAM at boot (6 GiB on the supported 16 GB
machine), and the built-in miner is told to leave the coordinator's share alone
(`hugepages_reserve_extra_mb` in its own config) rather than the two halves independently
growing into each other's reservation. The miner is not allowed to resize that pool itself,
either: its service is fenced off the kernel files that would let it, so the reservation the
appliance sized at boot is the one the machine keeps.

Switching back to plain **Pithead** after trying one of the others resets the local-miner switch
to its documented default (off) and, on the installation medium, clears a disk choice of "run
from the USB stick" — that option only exists for a rig.

### The disk

Each disk is listed with its model, size and serial number. The USB stick you booted from is
never offered. Nothing is preselected — you choose deliberately, because **installing erases
the disk**.

A rig has one more choice: **run from this USB stick**. Nothing is written to any disk, so none
of the erase questions below apply — the machine mines from the stick and stops when you unplug
it. The page says the rig's settings are saved and that it appears in your Pithead's Workers
view once it connects. It never shows the install progress, because nothing is being installed.
Choosing a disk on a later attempt — including through **Restore from a backup** — puts the
install progress back, so a machine that really is being installed always says so.

A disk that already holds a Pithead install is the exception, and the page asks what to do
with what is on it:

- **Keep everything** — settings, wallets, login and the synced chains all survive; only the
  system is replaced. The page collapses to just this choice, because there is nothing to
  ask: the machine comes back exactly as it was, same dashboard login included. The right
  choice for an upgrade-by-reinstall, and the default.
- **Fresh start, keep the blockchains** — settings, wallets, dashboard history and Tor
  identities are wiped; the synced Monero and Tari chains (days of downloading) survive.
  Every question is asked fresh — including the node ones: a kept chain only answers for a
  node that ran locally, so say again where each node lives. The right choice when handing
  the machine over, changing payout addresses, or starting clean without paying the sync
  again.
- **Wipe everything** — chains included. The new install re-downloads them from scratch, and
  the full set of questions is asked.

On either fresh start, the page opens with the previous install's answers already filled in —
wallet addresses, node locations, pool tier — read from the disk you are about to wipe, so you
only change what you came to change. Its secrets never make the trip: the dashboard login,
node passwords, view keys, worker tokens and alert credentials are left out, and anything the
machine generates for itself is generated anew. The two switches that need that login come
back at their defaults for the same reason: config editing from the dashboard, which the
machine turns on again for you once a password exists, and publishing the dashboard as a Tor
onion, which you tick again if you want it. If the old configuration cannot be read, the page
opens blank.

Type the disk's name to confirm.

### The questions

Everything below applies to the **Pithead** and **Pithead + RigForge** roles. A **RigForge**
rig skips all of it — see [What is this machine?](#what-is-this-machine) above for its three
questions.

**Paste your payout address — do not type it.** A Monero address is 95 characters and a
single wrong character pays a stranger. The page checks the address as you paste it and tells
you immediately if it is the wrong kind: p2pool cannot pay a subaddress (starting `8`) or an
integrated address, only your **primary** address, which starts with `4`.
Use a dedicated mining wallet: P2Pool payout addresses are public ([P2Pool's guidance](https://github.com/SChernykh/p2pool/releases/tag/v4.19)).

Then a handful of choices, all with sensible defaults:

| Question | Default | When to change it |
|---|---|---|
| Merge-mine Tari? (beta) | off | Tari merge-mining is an opt-in beta: Enter means no, because Tari runs on pre-release upstream software and a yes downloads and syncs a Tari chain over Tor, which takes days. The exception is a reinstall that keeps the data disk’s chains, where Enter keeps it on. The bundled node needs the whole stack to fit (528 GiB with local Monero, 208 GiB with remote Monero). A yes also writes `dashboard.tari_required: false`, so Tari cannot hold or reject Monero mining. Say yes and the same work earns on both chains, at no cost in hashrate; it then asks for a Tari payout address — paste that one too — and where the Tari node runs. You can change the mode and payout address later from the Configuration view behind confirmation. |
| P2Pool sidechain | mini | `nano` for a single low-power rig, `main` only for very large hashrate. Changeable later. |
| Telegram bot | — | Optional. Alerts and status commands; needs both the token and the chat id. |
| Monero node | run it here | Point at a node you already run. It has to be on your own network — a private address (10.x, 172.16–31.x, 192.168.x) or one reached over a VPN — because the machine only lets the mining containers dial private ranges; everything else goes through Tor. |
| Where the Tari node runs | run it here | Only asked once you say yes above. Same private-address requirement as the Monero node, over a network you trust. Pointing Tari elsewhere is the single biggest saving on a small disk: it takes 200 GiB out of the budget. |
| Mine on this machine too? | on | Off if this box should only coordinate — it is the same answer as the **Pithead** role above. Nothing to install: the image carries its own [RigForge](https://github.com/p2pool-starter-stack/rigforge) miner, pointed at this machine's own pool. It starts by itself once the stack is up, comes back on every boot, and appears in the dashboard's Workers view. The box is tuned for hashrate either way — the CPU governor and the HugePages reservation are set on every boot whether or not this switch is on. |
| First sync | private over Tor | Faster over clearnet: hours instead of days. This opts every local chain into fast sync and exposes your IP address to the Monero network and, if Tari runs locally, the Tari network until initial sync finishes. With the firewall on, only those local nodes are exempted. The host closes and verifies its exception before the Tor restart, then verifies the live daemon and rules before clearing the warning. The firewall and each clearnet option are confirmed settings in the Configuration view. |
| Enable stratum password? | no | Yes generates a password every miner must send; it then appears on the one-time hand-off card and in the dashboard's **Connect a miner** block. The CLI reports that authentication is on without printing the password. With No, miners connect without one. Existing and restored configurations keep their current setting; the form-submit fallback (no JavaScript) follows the same rule. Change it later with `p2pool.stratum_password` ([configuration](configuration.md#configuration-reference)). |
| Dashboard login | generate one for me | Or choose your own password. "No login" is offered but leaves the dashboard — payout addresses, hashrate — open to anyone on your network; never combine it with the Tor onion. It also leaves the machine **unconfigurable from the dashboard** — editing settings can change the payout address, so that stays behind a login — and on a machine with no shell that is permanent: changing it means a factory reset and setting up again. |

XvB is off on a new install and is not asked. Enable it later from the Configuration view.
If the machine cannot generate or save its dashboard login, first boot stops before handing
off credentials or provisioning. The explicit "No login" choice still bypasses generation.

That is the whole first-run form — fewer questions than the DIY install, on purpose: anything
with a default that is right for almost every home rig lives one level down, in **Advanced**,
not on the quick form. Today that means Monero pruning (the disk budget is currently 320 GiB in
either mode — only asked at all when this machine runs the node), the Healthchecks ping URL, and
the time zone (detected from the machine unless set). They are still there to change, just not asked outright.

The dashboard login is also the machine's **console login**: sit at the machine, log in as
`root` with the dashboard password. It is set fresh at every boot and never stored on disk.

**Already know exactly what you want?** Open **Advanced** at the bottom. It shows the complete
configuration — every key, with its default filled in — and it *is* what the machine will run:
answering a question above (or one of the Advanced fields) rewrites it, and editing it directly
wins. Paste a whole `config.json` in there if you have one.

### Press "Validate, then install"

The machine checks your answers first — including dialing any remote node you named, so a
wrong host fails here with the reason and your answers kept, not after the disk is gone. The
page lists every endpoint it tried and the address it used: a Monero node is checked twice, on
its RPC port and its ZMQ port, and each completes a live protocol exchange; ZMQ must identify a
publisher. A Tari
node must answer the base node's `GetTipInfo` gRPC call. A hostname that passes is pinned to
the exact address the checks reached, so installation cannot resolve it to a different machine.
Only when everything passes does the page show the things you must save:

- the **dashboard login** (generated, or the one you chose)
- the **dashboard address** (`https://pithead.local`)
- where to **point your miners** (`stratum+tcp://pithead.local:3333`)
- the **stratum password**, or **No stratum password** when it is off
- the **TLS fingerprint** when stratum TLS is enabled

A remote node's address and RPC login are not one-time answers. The dashboard's Configuration view
changes either on a running machine: type `APPLY` to confirm, and the host checks the staged
endpoint with the staged login before it commits the pair
([#1888](https://github.com/p2pool-starter-stack/pithead/issues/1888)). Changing one login field in
local-node mode preserves its masked partner and applies the pair to the local services together. A changed endpoint needs explicit replacement
credentials: a masked login never follows it to a new node.

After provisioning, **Connect a miner** in the dashboard shows the LAN pool URL and
the TLS fingerprint when enabled. The block offers Reveal and Copy for a configured stratum
password, including on a dashboard without a login: anyone on that LAN can retrieve it. If it is
off, the block says **No stratum password**.

**Copy the login and any stratum password somewhere safe, then press "I saved these — erase the disk and install."**
Nothing touches the disk until that press. The install takes a few minutes, and when it
finishes **the machine switches itself off.** That is the end of the install, not a crash.

Then the last three steps you will ever do at this machine:

1. Wait for it to go dark.
2. Remove the USB stick.
3. Switch it back on.

The machine boots from its own disk and **provisions itself with the configuration you just
confirmed** — no second setup page, no second token. Pulling and starting the stack takes
10–30 minutes on a home connection, its console narrates the progress, and when it finishes
the dashboard is at the address above, behind the login you saved. If you lose the login,
use **Set up again** or [a settings USB stick](#changing-settings-with-a-usb-stick) to replace it.

There is nothing to click before the power-off, on purpose: until it goes dark the machine is
running *from* the stick, so the stick cannot come out while it runs. (If you pull it out
early, the machine stops responding — hold the power button, leave the stick out, and switch
it on. An install that had already reported success is safe on the disk.)

Reference settings stay editable from the dashboard afterwards — see
[configuration](configuration.md). Security-sensitive changes, including payout destinations,
require the signed-in operator to review full non-secret values and complete the confirmation step.
Dashboard authentication is the access-control perimeter; the typed confirmation prevents paste
mistakes, not a compromised dashboard process. The dashboard password and the two tamper-alarm
toggles are changeable there too, behind typed `APPLY` and the confirmation step, with a warning
that names the cost first: the password is also the console `root` login, so a new one replaces
both, and a silenced alarm stops reporting the change it watches. Rigs are narrower: the dashboard can adopt a new rig
(Worker Inspect's adopt form, confirmed by typing `APPLY`), but it cannot repoint, reorder or
remove a rig it already controls. See
[Changing settings with a USB stick](#changing-settings-with-a-usb-stick).

The USB-stick route stays available for everything the dashboard can set and for what it cannot:
write the new settings to a FAT stick as `pithead-config.json`, insert it and reboot. Being able to
insert media and power-cycle the machine is authority over it already, so that channel may set any
supported setting without the dashboard's confirmation step. Release images reject retired SSH settings.

Keys still at their default are not written to disk, so this machine keeps picking up improved
defaults from future updates. The configuration it runs is identical either way.

### Reaching it from outside your network, over Tor

Turn it on during setup. Open **Advanced** at the bottom of the setup page and set
`dashboard.onion.enabled` to `true` in the configuration shown there. Leave
`dashboard.onion.client_auth` at `true`: setup refuses the config editor and the onion together
without it. The machine publishes the dashboard as a Tor hidden service — no port forwarding, no
VPN, no public IP — and its `.onion` address appears under the machine name at the top of the
dashboard, with a **Copy** button.

After setup, the Configuration view can change this switch too. Turning the onion on or off is a
confirmed change: review the preview, type `APPLY`, and complete the confirmation step. Keep
`dashboard.onion.client_auth` at `true` while the config editor is on, or the change is refused.
[A USB stick](#changing-settings-with-a-usb-stick) and **Set up again** remain available.

The address alone will not open it. An appliance keeps its config editor on, and pithead refuses
to publish a config editor behind nothing but a password on an anonymously-reachable address, so
an appliance onion always runs with Tor **client authorization**: it does not answer at all unless
your browser holds the machine's client key. Next to the address is a **Show client key** button —
press it and the machine hands the key over **once**, in both the forms a Tor client might want.
Save it there and then; the machine wipes the temporary result moments later. Pressing the
button again reveals the same client key; **Set up again** also keeps it. Every reveal is written to the
configuration history, so you can see whether anyone else has asked for it.

Then follow [connecting with client
authorization](configuration.md#remote-access-over-tor-onion-service) for your Tor client. A
leaked key cannot be rotated from the dashboard. At the console, run
`cd /data/pithead && ./pithead rotate-dashboard-onion` to replace both the onion address and
client key. Without a console, reinstall with **Fresh start, keep the blockchains** or
**Wipe everything**; both erase the old Tor identity.

## What the machine does on its own

Four things the appliance sets for itself, that a machine you installed the stack on yourself
would not:

- **It resets itself if it hangs.** The image arms the hardware watchdog built into the
  motherboard: systemd pets it every 10 seconds, and if the kernel stops answering for 20
  seconds the board cuts power and the machine reboots. An appliance in a cupboard has nobody
  to press the button, so a hang that would otherwise cost you days of downtime costs a reboot.
  A shutdown that stalls is bounded the same way, at two minutes.
- **It holds the CPU at full clock.** The governor is set to `performance` at every boot, so the
  node, the wallet and any built-in miner are never scheduled onto a CPU that has clocked itself
  down. This applies whether or not you mine on the machine — a dedicated appliance has no other
  workload to save power for. On hardware with no frequency scaling the step is skipped.
- **It keeps its logs across reboots.** The system journal writes to the data partition, under a
  200 MB cap, instead of to memory: a reboot — the usual first move in an incident — does not
  erase the machine's own recent history, so what the stack, the node and the dashboard were
  saying before the reboot is still there to be read or bundled afterwards, as far back as the
  cap reaches. A rig is the deliberate exception: its journal stays volatile, because its system
  may be the stick it runs from and nothing on a rig is worth wearing that stick out to keep.
- **It stops the stack in order at shutdown.** `pithead-stack-stop.service` runs
  `podman stop --all` when the machine shuts down or reboots, and a drop-in on every
  `libpod-*.scope` unit orders the container scopes after it, so each container is stopped by
  its own stop timeout before systemd tears the scopes down. The Podman API service, the address
  watch and the miner recovery are ordered before the stop unit too, so they are already stopped
  and nothing starts a container while it runs; the socket is left out of that order because
  it would form a boot ordering cycle, and a socket-activated restart of the API service during
  shutdown is refused by the shutdown transaction. Without that order, systemd killed
  the container processes, Podman restarted them under the `unless-stopped` policy while their
  overlay mounts were being removed, and the restart created the image's working directory
  inside the unmounted `merged` directory. Every later stop or removal of that container then
  failed with "replacing mount point ... directory not empty". Before it brings the stack up,
  each boot also runs `pithead-overlay-heal`, first among the pre-start steps and in its own mount
  namespace, which removes empty directories left beneath a container's unmounted `merged`
  directory. It logs one warning per removal with the prefix `pithead-overlay-heal:`
  (`journalctl -b | grep pithead-overlay-heal`), a `pithead-overlay-heal: checked` line when it
  has finished, and it reports but never touches anything else it finds there.

## Updates

The appliance keeps **two copies of the system**, and only one runs at a time. An update
is written to the copy that is idle, so the running system is never modified in place.
The machine installs an update, reboots into the new version, and checks that the stack
came up. While the health gate waits, every sixth failed check prints elapsed minutes
to the screen, serial console and journal, with an approximate 16-minute wait and a
reminder to leave the machine powered on. Six checks take about a minute plus the
time spent checking health; the estimate is not a deadline. Console writes are
best-effort, and a missing console does not stop the journal message or health gate.
A gate that passes in its first minute prints no progress line.
If the stack does not start, or the machine fails to boot, **the machine
goes back to the previous version on its own**, with nobody present: it restarts itself
once, and that restart lands on the copy that was working. That is the entire point of
keeping two copies.

It restarts itself **once**, not repeatedly. If the previous version fails the same way,
the fault is not in the system copy — something on the data partition is wrong — and the
machine stays powered on with its reason in the logs rather than looping. In that state
the dashboard is down; see [If something goes wrong](#if-something-goes-wrong).

One case does not count as a failed start at all: the stack was already being changed by
something else — the first-run install finishing, or a command you started — and this boot
waited for it and ran out of time. Going back to the previous version would meet the same
wait, so the machine does not spend its one restart on it. It stays powered on, says in the
logs that it was waiting rather than failing, and keeps the return to the previous version
available. Start it again once the other operation has finished.

A second case does not count as a failed start either: the machine came up before the
internet did, so the signature check on the release images cannot reach the registry.
The screen, the serial console and the journal then say the machine is waiting for the
network, and it retries the start every 30 seconds until the registry answers. It does
not restart, and it does not spend its one return to the previous version. A signature
that does not match still stops the start at once. The wait has no time limit, also on
the first start of an update: if a new version cannot reach the network while the old
one could, restart the machine to fall back to the previous version.

Updates are applied from the dashboard: an **OS updates** control in the header checks
for a new release, downloads its signed image to the data partition (over Tor, resumable
— mining keeps running), verifies the file on the machine before anything is written to
the idle copy, installs it, and arms that copy for the next reboot. Install does not order a
reboot, but **any reboot boots the update**, including a power cut, watchdog restart or
**Set up again**. The dashboard reboot action expires after 24 hours; that does not disarm
the installed slot. The downloaded bundle is deleted after a successful install. Confirm
the dashboard reboot separately; mining pauses typically under five minutes, then the
machine runs its normal health checks before keeping the new version. While those checks are
still running the machine is already on the new copy, so the dashboard shows
"Verifying the update to vX — leave the machine running" and offers no second reboot; a reboot
asked for in that window is refused with its reason, because it would fall back before the
update was ever decided. A banner reports the outcome, including an automatic return to the previous
version if the new one failed — and, when those health checks were what held it back,
which check it was, so a return is never mistaken for a bad release. A copy interrupted before
its checks reached a verdict is reported as interrupted, not as a failed check. One thing the machine
repairs on its own during that wait: a network address that arrived after the certificate
was made gets a fresh certificate minted there and then, instead of failing the checks
and returning to the previous version. If the certificate still does not match after that,
the machine keeps the new version and notes the gap in its boot log and with the update's
recorded outcome: the mismatch is about this machine's addresses, not the update, and
running `cd /data/pithead && ./pithead apply` at the console mints the certificate — that command now does so
even when the configuration is unchanged. A second thing the machine will not trade its return to the
previous version for: when the checks that fail are all this machine's network — Tor not reaching the
network, and only the checks that hang off that connection failing with it — the new copy is not what
broke, and the old copy meets the same fault, because the broken state lives on the data partition the
two copies share. The machine then keeps the new version, keeps serving the dashboard, and names the
network fault in the boot log and in the update's recorded outcome, exactly as it names a held-back
check. Mining stays down until the network recovers; nothing else does. A genuinely broken copy still
goes back: a bad render, a container crash-looping (a chain node that keeps restarting counts even while Tor is stuck), or a
dashboard that never answers all spend the return to the previous version as before.
The machine refuses images that are unsigned, built for
different hardware, or older than what it runs. The dashboard has no downgrade override.
At the console, `cd /data/pithead && ./pithead os-update BUNDLE --allow-downgrade` installs
an older signed image, but never one below the `/data` migration floor. It also refuses an update
that migrates the chain data when the data partition lacks room for the Tari migration. That
migration writes a compacted copy of the Tari database beside the old one, so the machine needs
free space of the database's current size plus 5 GiB. The refusal names the size needed and the
size free, and the downloaded image stays on the machine, so you can free space and install it
again. If another operation is changing the stack when you start an
install, the install is not started at all: nothing is written to the idle copy and the
dashboard says so rather than reporting a failed install. Start it again once that
operation has finished. See
[Dashboard › Updating the appliance OS](dashboard.md#updating-the-appliance-os) for the
step-by-step. The one-click tarball upgrade other installs offer refuses on the
appliance on purpose — it would apply the wrong kind of update.

The control channel can also reboot or shut the machine down, with a typed `REBOOT` or
`SHUTDOWN` checked on the host. It refuses either while an update is downloading, installing,
verifying or waiting for its reboot, and within 5 minutes of another power action. A shutdown stays
off until the power button is pressed. See
[Dashboard › Rebooting and shutting down the appliance](dashboard.md#rebooting-and-shutting-down-the-appliance).

For a chain data migration, installation first persists the previous data floor,
the candidate version and A/B slot, and the new floor. The candidate holds chain
services until RAUC successfully commits its slot. A failed or superseded install
restores the previous floor only after confirming the running slot is committed
and durably disabling the spare slot. If that cannot be confirmed, protection
stays in place for boot recovery. A fallback boot keeps the candidate protected
until its own slot commits, then disables the candidate and restores the previous
floor. A committed candidate keeps the new floor. Rigs consume their migration
intent after the miner starts and the slot commits. Another update cannot replace
migration protection owned by the running slot before that boot finishes. Boot
cleanup leaves a newer install's protection in place.

Your data is never part of an update. Wallets, settings and the chain live on a separate
partition that updates and rollbacks do not touch.

Security fixes travel the same road. There is no package manager on the machine and
nothing for you to patch by hand: every piece of the operating system — Debian itself,
the container engine, the mining programs — is fixed at the moment the image is built,
and a security fix reaches your machine as the next image, with the same
install-then-fall-back protection as any other update. The practical consequence:
**taking updates when they are offered is the security maintenance.** A machine left on
an old image keeps running fine, but it keeps the old image's known holes too. The base
system is Debian 13, which receives security support upstream into 2030.

### Updating a rig

A rig takes updates with its own signed OS image, not with a worker upgrade from the
dashboard: an appliance rig keeps RigForge's remote upgrade off, and the coordinator
does not offer **Upgrade rig…** to rigs that report being appliances. An appliance rig
whose RigForge is too old to report itself still shows the offer until it runs a newer
image; taking that image is the fix. How the image reaches a rig depends on how it
boots:

- **Installed to its disk:** boot the rig from a newer USB stick and choose **Keep
  everything**. The installer replaces the system and keeps the data partition, so the
  rig comes back with the same role, the same `rig.json` and the same access token,
  starts mining again, and a coordinator that had adopted the rig keeps reading it
  with no adopting to redo. No leg has run that pass on an adopted coordinated rig
  yet: manual QA row M13 is the proof still owed (#3995).
- **Running from its USB stick:** re-flash the stick with the newer image. Re-flashing
  replaces the whole stick, data included, so the rig comes back with a fresh setup
  and a new token, and the coordinator adopts it again. Delivering image updates to
  rigs over the network is planned (#1837).

## The boot menu

Every start shows a short menu for five seconds, then boots by itself. You never need to
touch it: the machine keeps two copies of the system and boots the last one that worked,
so an update that fails to come up is undone on the next start without you.

Every title begins with **USB drive:** or **Internal disk:**, identifying the disk whose
menu you are viewing. An installation made from an earlier image shows neither prefix: an
update replaces the system slots, not its boot menu. The image starts with the USB label;
if written directly to an internal disk, it corrects the label after the first boot. A
transport that does not report USB reads as internal, including some enclosures and card
readers. Use the firmware boot picker to identify the device when needed.

- The first entry names the Pithead version the machine chose, its slot, and **current**.
  The other populated slot names its version and says **previous**. Two slots may hold the
  same version; **slot A** and **slot B** still tell them apart.
- A slot the installer verified as unused says **empty**. An older installation with no saved
  version says **Pithead version unknown** until that slot boots and repairs its label.
- **Set up again (setup wizard; keeps saved settings)** opens the setup page, keeping
  everything the machine already has. Use it when a machine's answers need changing and
  there is no other way in. A RigForge rig has no
  dashboard and no login, so this entry is its only way back to the setup page from the
  machine itself.

### Set up again

Choose it with a keyboard on the machine during the countdown. The machine starts the
setup page instead of its normal work, prints the address and one-time token on the
console as it did on the first boot, and the page opens by naming what the machine is: a
rig mining at a pool as a worker, or a Pithead coordinator. Two choices:

- **Keep it** closes the page and starts the machine exactly as it was. Nothing changes,
  and the same holds for a page you never touch or a machine switched off part way: the
  saved settings are replaced only when you accept new ones, and the machine comes back to
  the release it was already running. The exception is an update from the dashboard that
  has not finished committing: switching off with the page open falls back to the previous
  release, exactly as it would have with the page never opened. An update installed with
  `pithead os-update` leaves no such record, so opening the page on its first boot commits it.
- **Set up again** opens the form filled in with the saved answers and the secrets left
  out: a stratum password, and for a coordinator the dashboard login and node credentials,
  are typed again. Accept the form and the machine provisions itself with the new answers.

A rig kept as a rig with the same worker name keeps its control token: the Pithead that
adopted it goes on reaching it, and the card shows that same token again, so this is also
the way to see a token you did not copy the first time. A different worker name, or a
change of role, makes a new one. A rig that becomes a coordinator, or the other way round,
is provisioned as the new role; whatever the old role kept on the data partition stays
there until a [factory reset](#starting-over-the-two-resets).

### Getting a rig back to setup from another computer

A run-from-USB rig with no monitor or keyboard cannot reach the menu. Plug the stick into
another computer instead:

- Delete `pithead/machine-role` and `pithead/rig.json` from the stick's partition labelled
  `data`. It is ext4, so a Linux machine can open it; macOS and Windows cannot without extra
  software. The setup page runs on the next boot and the installed systems are kept.
- Or create an empty file named `pithead-reset` at the top of the stick's first partition,
  the small FAT one that any computer can open. The next boot erases the data area and
  starts from a blank setup page: a factory reset.
- Or write the image to the stick again ([step 1](#1-write-the-image-to-a-usb-stick)).

## Backing up your data

The machine holds state a resync cannot rebuild: your wallet settings, the Tor onion
keys that give it its address, and the dashboard's history. There is no filesystem to
copy from a shell-less box, so the dashboard's **Backup** view exports it
for you as one encrypted file.

Click **Back up now** and the machine stops the stack, archives `config.json`, `.env`,
the Tor onion-service keys and the dashboard database into a single file, and starts the
stack again — mining pauses for the archive's duration. The blockchains are left out; they
resync from the network on their own.

The archive is encrypted, and the machine picks the passphrase for you: a long, random
one, shown exactly once, right after the archive is ready. There is no way to see it
again — the page shows it inside a downloadable kit (the passphrase, the archive's name,
and what it contains). Save the kit first, then download the archive, and keep both somewhere
other than this machine. Leave the recovery page open until both downloads finish and check
the saved files before closing it. The archive link keeps this page available if the browser
blocks the transfer; retry the same link without creating another backup. Reloading or leaving
the recovery page discards its passphrase, and the host removes its copy after its existing
short expiry window. Without the passphrase, the archive cannot be opened.

If Chrome blocks the archive, check **Downloads** for the reason and verify the dashboard
certificate. Save the kit, keep the recovery page open, and copy its archive link. Open a
clean Chrome profile with no extensions, verify the dashboard certificate and sign in there,
then open the copied archive link. Do not create another backup to retry the download.
If a managed policy blocks it,
ask its administrator to approve downloads from the appliance origin or provide another
approved way to save the encrypted archive; do not bypass the policy. **Backup created**
means the file exists on the host, not that a complete off-machine copy has been saved.

Putting a backup to use is the [Recovering from a backup](#recovering-from-a-backup)
section below: a fresh install accepts the archive and its passphrase in place of the
setup form.

## Starting over: the two resets

There are two ways to reset the machine, and the difference between them is days of your
time. Both run from a shell — log in at the console as `root` with the dashboard password
(the appliance has no uninstall; these resets are its equivalents).

**Config reset** starts over from a blank form; this machine's identity is kept. The synced
chain, your wallet, the Tor onion keys and your dashboard history all stay on the machine, so the wizard opens on a box that is still fully synced — you re-enter
your answers and it is running again in minutes, at the same onion address. Reach for this
when you want to re-enter the wizard answers. To hand the machine to someone else without
a resync, reinstall with **Fresh start, keep the blockchains**: it erases settings, wallets,
Tor identities and dashboard history while keeping the chains. Without a shell, use
**Set up again** to change answers, or [a settings USB stick](#changing-settings-with-a-usb-stick).

```
cd /data/pithead && ./pithead config-reset
```

**Factory reset** erases the whole data area — chain, wallet, Tor keys, settings, all of
it — and reboots to a blank setup wizard, exactly as the machine shipped. The resync that
follows takes days, so use config reset first unless you truly want nothing kept.

```
cd /data/pithead && ./pithead factory-reset
```

Both ask you to type the reset name before they do anything. The machine reboots itself
into setup when the reset is done.
Config reset continues with the configuration wipe and reboot even if Compose fails to
stop the stack. It prints the Compose error and a warning that containers may still be
running. Exit status 0 means the reset completed; it does not confirm a clean shutdown.

A machine that comes back to the setup wizard **without** being asked to is a different
event: the data area would not mount, and the machine repaired it or, failing that,
reinitialized it to get itself back. Repair is tried first and goes as far as rebuilding
the filesystem's superblock from a backup copy — a data area is only ever erased when
nothing could mount it. When that does happen the setup page itself says so, dated, and
`cd /data/pithead && ./pithead doctor` reports the same fact for a support conversation on a machine with a
shell. If you have a backup, restore it instead of setting up as a fresh machine — a
factory reset you asked for never shows this notice.

If recovery cannot allocate a temporary mount directory, it stops and reports the
failure in the `pithead-data-reset` service journal. An unavailable read-only probe
does not authorize further repairs or erasure. A reformat also requires its mount
directory to be allocated before formatting starts.

If a factory reset you asked for cannot finish reformatting the data area, the reset
stays requested: the `pithead-data-reset` service journal records the failure, the
reset runs again at the next boot, and
`cd /data/pithead && ./pithead doctor` warns until it has run.

## Recovering from a backup

Fresh flash, restore, done — if the machine is gone (dead disk, stolen, dropped), a backup
taken beforehand provisions a replacement in one page, with nothing retyped.

**Take a backup before you need it.** The dashboard's **Backup** view is
the machine's own way to do that ([Backing up your data](#backing-up-your-data) above): the
archive it downloads and the passphrase from its kit are exactly what restore asks for. The
console works too — log in as `root` with the dashboard password and run:

```
cd /data/pithead && ./pithead backup
```

This writes the same kind of encrypted archive under `backups/`, with a passphrase you type
(or set `PITHEAD_BACKUP_PASSPHRASE` for an unattended run). Either way the archive holds
config, wallets, the Tor identity, and the dashboard's history — never the blockchain, which
re-syncs — and restore opens it with whichever passphrase sealed it: the kit's, or yours.
Copy the archive off the machine and keep the passphrase somewhere else — the archive is
useless without it, and the machine you are backing up is exactly the thing you might lose
next.

**Switch the old machine off first, and keep it off.** Restore reproduces its full identity,
including the machine name, Tor onion keys and dashboard login. Running both machines
with that identity causes name and onion-service conflicts.

**Restore it at setup.** Write a fresh image, boot the machine, and on the setup page choose
"Restoring an existing Pithead? Upload its backup instead." above the form. Upload the archive
and its passphrase; use **Show passphrase** to check the string while typing it. On the
installation medium, choose the target disk first; the upload fields then appear below it. The
machine decrypts, validates, and provisions itself from what it
restores — the same wallets, the same Tor onion address, the same dashboard login and history,
on hardware that has never seen them. Provisioning runs to completion and the stack comes up on
that same boot: the restored configuration is new to this hardware, not a re-run of a finished
setup, so it is treated as first-time provisioning even though the identity underneath it is not.
This works on the installation medium's combined page too.

A wrong passphrase or a damaged archive is rejected with the reason, and the page keeps the restore
form open so you can correct it and retry or return to the normal form — restore never blocks setup.
A restore that fails while writing its files puts back the machine's previous configuration, Tor
keys, and dashboard database, and removes any chain files it added. If one of them cannot be put
back, the error says so, and the previous copy stays beside it under a `.restore-old` name. If a
file the restore added cannot be removed, the error says that too, and the file stays under its
`.restore` name or in the chain data directory.
Restore is available at first setup and from the saved-setup screen. In both cases it runs through
setup again; the day-two `restore` command is the separate path for restoring a running stack in
place.

## Changing settings with a USB stick

Insert a stick carrying a `pithead-config.json` and reboot: the machine validates it, shows
the exact change on the console, and applies it after a countdown — no password, no browser,
no keyboard required. This is the same file format the setup wizard reads (see [setting it up
without a monitor](#setting-it-up-without-a-monitor)), and it can change settings the dashboard
never exposes, including the dashboard login password and the Telegram alert channel's own
identity. That is deliberate. Whoever can insert media
and power the machine off and on already has full authority over it — a shell at the console
proves the same thing today — so this channel makes that authority usable instead of assuming
you have a monitor and a working password. It is the recovery path when the dashboard password
is lost.

Prepare the stick with a normal FAT32 partition and a `pithead-config.json` at its root — copy
`config.json` from a machine you already set up, or write just the settings you want to change
(see [configuration](configuration.md)). With no second machine to copy from, open
[`docs/tools/recovery-config-builder.html`](tools/recovery-config-builder.html) in any browser: it
writes the file for you, offline, and checks the password and the payout addresses the same way
this machine checks them at boot. Settings the file does not name keep their current
values: `{"p2pool": {"pool": "nano"}}` changes the pool tier and nothing else — the dashboard
login, the generated node credentials, and every other setting stay as they are. To clear a
setting instead of keeping it, name it with a value of `null`. At boot:

- If the staged file changes nothing — every setting it names already holds that value — the
  console says so and the boot carries on without stopping.
- If it differs, the console prints every changed setting with its old and new value. For a
  password, a token, an RPC credential, the Tari explorer URL (`tari.explorer_url`) and the
  worker API auth setting (`workers.api_auth`), it prints only that the setting changed. Wallet
  addresses print in full; confirming the payout address is the point of the display.
- The console then counts down 60 seconds. Pulling the stick during the countdown cancels the
  change, and the console says so — nothing is applied. On a machine with a keyboard attached,
  `a` applies immediately and `n` cancels; a headless machine needs neither key — letting the
  countdown run out applies the change. If the confirmation never reaches the physical console
  (a serial line can lose a message to a login prompt claiming it at the wrong moment), the same
  line is always in the journal: `journalctl -u pithead-boot` on that machine.
  Each keypress check is bounded by an external timeout as well as the shell's own, because a
  console shared with a login prompt can ignore the latter; if a check fails or is killed, the
  console's previous mode is restored so the login prompt stays usable.
- Once applied, the file is deleted from the stick, the same way the installer clears its own
  pre-seed, so the same change cannot reapply on a later boot. Reinsert a fresh export to make
  another change.

An applied change is a real config commit: it goes through the same path as any other, so a
payout-wallet swap or a clearnet-exposure change still fires the matching Telegram alert.

NOTE: this channel only reads at boot. Inserting the stick into a running machine does nothing
until you reboot it.

## If something goes wrong

**The machine will not boot from the stick.** Almost always Secure Boot — disable it in
firmware setup. Second most common: the stick was too small — the layout needs about 13 GB once the
machine builds its second system copy and data area, which is why the instructions say
16 GB; the failure shows up as an "emergency mode" console, not a clean message.

**The setup page will not load.** First: has the console printed the token line yet? Until
it does, nothing is listening and the address will refuse the connection — that is the
normal first-boot wait, not a fault. If the token is showing, check the ethernet cable and
try the IP the console prints as well as <https://pithead.local>; some networks filter the
`.local` name. Plain `http://` addresses redirect to `https://`, so either spelling works. Wi-Fi is not supported, so a wireless-only network will not work.

**You need a shell on the machine.** Log in at its console as `root` with the dashboard
password. A release image does not provide SSH. Reinstall from the USB media to recover a broken
appliance; a manually deployed debug image carries its own SSH key for development diagnostics.

**"Wrong token."** A generated token changes each time the setup service restarts; a valid
preseed token is reused. Read the current token from the console or your preseed file.
Five wrong attempts from the same network peer start a 60-second
cooldown. An IPv6 peer is counted by its /64 network, so devices sharing one /64 share the five. Wait for the time shown on the page, then retry the same token; the wizard stays open
and other authenticated operators keep their sessions.

**The address was rejected.** For Monero you most likely pasted a subaddress (starts with
`8`) or an integrated address. Use your primary address, which starts with `4` and is 95
characters. If the message says the checksum failed — for either the Monero or the Tari
address — at least one character is wrong: re-copy it from your wallet rather than fixing
it by eye. A Tari address rejected as the wrong network came from a testnet wallet; the
stack mines mainnet.

**"Wrong passphrase or corrupt archive."** Confirm you copied the whole `.tar.gz.enc` file (a
partial copy fails the same way) and typed the passphrase exactly as it was set when you ran
`cd /data/pithead && ./pithead backup`. Nothing is written until this check passes — retry from the same page.

**It came back on the old version after an update.** That is the safety mechanism working:
the new version did not come up healthy, so the machine restarted itself and went back.
Nothing is lost. Check the dashboard logs, and expect a fixed version.

**It restarted once and the dashboard is still down.** Then both copies failed the same
check, which points at the data partition rather than at the update — most often a disk
that has gone bad. The machine deliberately stops restarting at that point so it stays
still long enough to be looked at. Attach a screen and keyboard: the console prints the
reason on every boot.

**Nothing responds after I pulled the USB stick out.** The machine was running from it. Hold
the power button until it switches off, leave the stick out, and power it on: it boots the
installed system. An install that had already reported success is safe on the disk.

**Power was cut during an update.** Turn it back on. The machine boots the version it was
already running — an interrupted update is discarded, not half-applied.

**The power came back but the machine did not.** That is the firmware setting above, not
a fault in the appliance. Set it to power on after an outage; otherwise every power cut
costs you mining time until someone presses the button.
