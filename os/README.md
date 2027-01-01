# Appliance runtime units

The hand-written Quadlet unit set that ran the full stack under rootful Podman in
the #78 runtime spike (2026-07-24): seven `.container` units and two `.network` units,
brought up on a Debian 13 VM with both nodes remote. Preserved in `quadlet/` as the
reference output the phase-1 `pithead render-quadlet` renderer must reproduce.

Secrets, wallets, and the onion address are replaced with `rendered-*` /
`your_*_wallet_address` placeholders; everything else is exactly what ran, including
the fixes the spike forced (`TimeoutStartSec=infinity`, tmpfs `mode=` instead of
`uid=`/`gid=`). The p2pool cap changed from 1g to 4g so it survives a short hugepages
pool (#2562). The Tor unit now receives the selected P2Pool P2P port; the entrypoint
uses it for the onion target (#2936).

The xmrig-proxy unit uses the same degrading shell healthcheck as Compose: an absent or
nonexecutable script reports healthy; an executable probe keeps its own exit status.
`Notify=healthy` waits for that verdict with `TimeoutStartSec=infinity`.

These files are fixtures, not deployable configuration. The appliance always renders
its own units from `config.json`. `tests/stack/run.sh` compares each remote, local
and payout render byte-for-byte with its complete expected unit set and rejects
extra or missing units.

`quadlet/common/` stores byte-identical units once: six used by all three profiles,
plus the Monero node, Tari node, P2Pool and Tor units shared by local and payout.
Profile-specific units stay in `quadlet/` (remote), `quadlet/local/` and
`quadlet/payout/`, beside each profile's `fixture.env`. For each expected filename,
the parity test uses the profile-specific fixture when present, otherwise the
shared fixture. The explicit profile inventories keep remote renders free of local
node units and local renders free of payout wallet units; shared files do not
automatically enable units. The 17 stored units preserve all 33 original profile
outputs without regenerating expected bytes from the renderer. Changing expected
bytes still requires bench proof; deduplication does not replace that evidence.

Appliance boot remains Compose-managed through Podman. The KVM provision phase
renders a disposable native xmrig-proxy unit using the appliance proxy container's
immutable image ID, starts it without networking or published ports, checks healthy
notification and the real API probe, and verifies cleanup.

The translation rules the spike established, with evidence, live in
[`docs/dev/dual-distribution-plan.md`](../docs/dev/dual-distribution-plan.md)
(Runtime architecture) and on issue #78.

## RigForge Rust binary seed

The image build bakes the pinned RigForge tree at `/opt/rigforge` and, next to it,
the RigForge Rust release binary when the pinned release carries one.
`os/rootfs/fetch-rigforge-rust.sh` reads the baked tree's `VERSION`, takes the release
tag `v<VERSION>` (never `latest`), lists that release's assets and picks the one whose
name contains `x86_64-unknown-linux-musl`. It downloads the asset and the release's
`SHA256SUMS`, and installs the binary only when the asset's line in `SHA256SUMS` matches.

| Outcome | Result |
|---|---|
| Asset present, checksum matches | Installed root-owned, mode 0755, at `/opt/rigforge/prebuilt/rust/rigforge`, with `.sha256` and a `.stamp` recording ref, version, asset and sha256 |
| No release for the tag, or no matching asset | The build prints a `rigforge rust: skip:` line and continues; no seed is baked and the appliance keeps the Bash path |
| Checksum mismatch, asset absent from `SHA256SUMS`, or a listing or download that fails | The build fails and nothing is installed |

The seed lives under `prebuilt/` because `pithead-sync` does not sync a top-level
`prebuilt` directory as a tree file, the same as the baked XMRig. `tests/os/verify-image.sh`
passes when no seed is baked, or when the seed matches its recorded sha256 and the stamp's
version equals the baked tree's `VERSION`. `RIGFORGE_RELEASE_API_BASE` and
`RIGFORGE_RELEASE_DOWNLOAD_BASE` override the release URLs;
`tests/os/selftest-rigforge-rust-bake.sh` uses them with `file://` fixtures and no network.

## XMRig prebuild

The image build also compiles XMRig at RigForge's own pin, read from the baked tree so the two
cannot drift, with the donate level patched to 0. The clone happens on the build host because the
appliance may be Tor-only and RigForge's build step clones GitHub over clearnet. The binary,
commit marker, sha256 record and donate-minimum marker are written in the format `rigforge.sh`
checks, and `pithead-sync` seeds them into the workspace. The pin is extracted by matching
`rigforge.sh`'s `NAME="${NAME:-value}"` quoting; if that quoting changes, the build fails and names
the cause.
