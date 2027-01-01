FROM golang:1.27.5-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS gobuild

ARG COMPOSE_COMMIT=60046ef6022f64924562cb01806aaee0353ea5a1
ARG COSIGN_COMMIT=b885999ed48e497e2d8992e9bb89a3b69eedf687
ARG COMPOSE_GO_RAISES="golang.org/x/net@v0.64.0 github.com/containerd/containerd/v2@v2.4.4"
ARG COSIGN_GO_RAISES=""
ENV CGO_ENABLED=0

COPY os/rootfs/tools/ /tools/

RUN COMPOSE_VERSION="$(/tools/module-version.sh /tools/compose/go.mod github.com/docker/compose/v5)" \
    && [ -n "${COMPOSE_VERSION}" ] \
    && git clone --filter=blob:none --no-checkout https://github.com/docker/compose /src/compose \
    && git -C /src/compose checkout --detach "${COMPOSE_COMMIT}" \
    && { [ "$(git -C /src/compose describe --tags --exact-match "${COMPOSE_COMMIT}")" = "${COMPOSE_VERSION}" ] \
        || { echo "COMPOSE_COMMIT ${COMPOSE_COMMIT} is not tag ${COMPOSE_VERSION} — a compose bump is tools/compose/go.mod AND COMPOSE_COMMIT; resolve the commit with: gh api repos/docker/compose/commits/${COMPOSE_VERSION} --jq .sha" >&2; exit 1; }; } \
    && go -C /src/compose get ${COMPOSE_GO_RAISES} \
    && go -C /src/compose get ./cmd \
    && go build -C /src/compose -trimpath -tags e2e \
        -ldflags "-w -X github.com/docker/compose/v5/internal.Version=${COMPOSE_VERSION}" \
        -o /out/docker-compose ./cmd

RUN COSIGN_VERSION="$(/tools/module-version.sh /tools/cosign/go.mod github.com/sigstore/cosign/v3)" \
    && [ -n "${COSIGN_VERSION}" ] \
    && git clone --filter=blob:none --no-checkout https://github.com/sigstore/cosign /src/cosign \
    && git -C /src/cosign checkout --detach "${COSIGN_COMMIT}" \
    && { [ "$(git -C /src/cosign describe --tags --exact-match "${COSIGN_COMMIT}")" = "${COSIGN_VERSION}" ] \
        || { echo "COSIGN_COMMIT ${COSIGN_COMMIT} is not tag ${COSIGN_VERSION} — a cosign bump is tools/cosign/go.mod AND COSIGN_COMMIT; resolve the commit with: gh api repos/sigstore/cosign/commits/${COSIGN_VERSION} --jq .sha" >&2; exit 1; }; } \
    && { [ -z "${COSIGN_GO_RAISES}" ] || go -C /src/cosign get ${COSIGN_GO_RAISES}; } \
    && go build -C /src/cosign -trimpath \
        -ldflags "-buildid= -X sigs.k8s.io/release-utils/version.gitVersion=${COSIGN_VERSION} \
            -X sigs.k8s.io/release-utils/version.gitCommit=${COSIGN_COMMIT} \
            -X sigs.k8s.io/release-utils/version.gitTreeState=$([ -z "${COSIGN_GO_RAISES}" ] && echo clean || echo dirty)" \
        -o /out/cosign ./cmd/cosign

RUN COMPOSE_VERSION="$(/tools/module-version.sh /tools/compose/go.mod github.com/docker/compose/v5)" \
    && COSIGN_VERSION="$(/tools/module-version.sh /tools/cosign/go.mod github.com/sigstore/cosign/v3)" \
    && /out/docker-compose version && /out/cosign version \
    && /out/docker-compose version | grep -qF "${COMPOSE_VERSION}" \
    && /out/cosign version | grep -qF "${COSIGN_VERSION}" \
    && go version /out/docker-compose | grep -qxF "/out/docker-compose: $(go env GOVERSION)" \
    && go version /out/cosign | grep -qxF "/out/cosign: $(go env GOVERSION)" \
    && go version -m /out/docker-compose | grep -qE '^[[:space:]]+dep[[:space:]]+github.com/klauspost/compress[[:space:]]+v1\.20\.5[[:space:]]' \
    && go version -m /out/cosign | grep -qE '^[[:space:]]+dep[[:space:]]+github.com/klauspost/compress[[:space:]]+v1\.20\.3[[:space:]]' \
    && go version -m /out/docker-compose | grep -qE '^[[:space:]]+dep[[:space:]]+github.com/containerd/containerd/v2[[:space:]]+v2\.4\.4[[:space:]]' \
    && go version -m /out/cosign | grep -qE '^[[:space:]]+dep[[:space:]]+github.com/go-jose/go-jose/v4[[:space:]]+v4\.1\.9[[:space:]]'

FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

ENV DEBIAN_FRONTEND=noninteractive

# The OS: init + kernel + bootloader userland for the generic-grub-efi target, the container
# engine, pithead's host dependencies, mDNS (pithead.local), and time sync (before Tor — the
# firstboot ordering rule). openssh-server ships installed but disabled: release SSH is never provisioned.
# The shell-out set is LOAD-BEARING and debian-slim ships none of it: netavark calls nft to
# program container networking, and pithead-install calls sgdisk (gdisk), partprobe (parted),
# jq, lsblk, mkfs and the grub tools ON THE APPLIANCE — a tool the build host happens to have is
# not a tool the image has. Each absence surfaces at runtime, so the set is audited against the
# built image rather than added one failure at a time. squashfs-tools is in that set too:
# `rauc info` extracts a bundle's manifest with unsquashfs, and without it `pithead os-update`
# cannot read any bundle's compatibility metadata — every guard it carries was dead on the
# appliance (found live on the bench, not by CI, whose stack tests stub rauc).
ARG APT_INDEX_STAMP=0
ARG PITHEAD_UPDATER=""
RUN set -e; \
    updater_packages=""; \
    if [ "$PITHEAD_UPDATER" = "rauc" ]; then updater_packages="rauc rauc-service"; fi; \
    sed -i 's/^Components: main$/Components: main non-free-firmware/' /etc/apt/sources.list.d/debian.sources; \
    [ "$(grep -c '^Components: main non-free-firmware$' /etc/apt/sources.list.d/debian.sources)" = 2 ]; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        apt \
        systemd systemd-sysv systemd-timesyncd systemd-resolved dbus udev \
        linux-image-amd64 initramfs-tools zstd intel-microcode amd64-microcode \
        grub-efi-amd64 shim-signed \
        podman podman-docker netavark aardvark-dns catatonit uidmap \
        jq openssl curl ca-certificates iproute2 gzip libc-bin libc6 libpcre2-8-0 libsqlite3-0 perl-base zlib1g \
        fdisk gdisk parted e2fsprogs xfsprogs dosfstools \
        nftables iptables systemd-repart \
        avahi-daemon libnss-mdns \
        tor \
        squashfs-tools \
        openssh-server sudo less nano htpdate \
        git build-essential cmake libuv1-dev libssl-dev libhwloc-dev gettext-base python3 \
        linux-cpupower msr-tools $updater_packages; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb
# All appliance packages are installed and apt's temporary files removed in one layer. Marker
# changes reuse this layer; a cold or evicted cache does not retain the apt lists in its snapshot.

# The stack, at the image's exact release state: pithead + schemas + the build/ mount sources
# services bind-mount. Context = repo root. BUILD_COMMIT: the commit built from — the artifact's own
# answer to "did my change ship?". os/build/stage/: the compose file + its COMPOSE_SOURCE stamp — the
# STACK_VERSION tag's copy when that tag exists, else the tree's (#1215, staged by build-image.sh).
COPY os/rootfs/BUILD_COMMIT os/build/stage/docker-compose.yml os/build/stage/COMPOSE_SOURCE /opt/pithead/
COPY pithead pithead-completion.bash VERSION config.reference.json config.core-keys.json config.minimal.json cosign.pub /opt/pithead/
# ONLY the build/ paths services bind-mount at runtime (config templates and wrapper entrypoints).
# dashboard/Dockerfile isn't among them (moved out of build/, #1106; see
# KNOWN-ISSUES.md) — is_source_checkout() keys off its presence here, so shipping one by accident
# would make the appliance think it's a dev checkout, tag :dev, never pull, and SKIP cosign.
COPY build/monero/bitmonero.conf.template /opt/pithead/build/monero/bitmonero.conf.template
COPY build/tari/ /opt/pithead/build/tari/
COPY build/tari-wallet/ /opt/pithead/build/tari-wallet/
RUN chmod +x /opt/pithead/pithead

# The engine bridge, and the reason the appliance can provision at all: pithead drives the stack
# with `docker compose`, podman-docker maps `docker` onto podman, and podman's compose command
# delegates to the FIRST provider it finds — this pinned docker-compose v2 binary, which then
# speaks the compat API on podman.socket. The appliance therefore runs the exact same compose
# lifecycle as the DIY channel: one config, one validator, one set of commands. Quadlet remains
# the tracked migration (docs/dev/dual-distribution-plan.md), not a second parallel path.
# /etc/containers/nodocker silences the shim's stderr banner, which would otherwise leak into
# every parsed command output.
# Built in the gobuild stage above, on a Go toolchain we choose, rather than downloaded. See the
# rationale there — upstream release binaries carry their builder's stdlib CVEs into an image that
# cannot be patched in place.
COPY --from=gobuild /out/docker-compose /out/cosign /usr/local/bin/
RUN chmod +x /usr/local/bin/docker-compose /usr/local/bin/cosign \
    && touch /etc/containers/nodocker

# v1.16.0 is the floor for the HugePages pool ceiling: hugepages_pool_ceiling_mb (rigforge#398,
# filed from #1103) is absent from v1.15.1's tree entirely, and declaring it into one fails OPEN —
# parse_config never reads the key, so the rendered config would look capped and behave as today.
# When bumping: re-check that the span's control /status vocabulary is still covered by the closed
# allowlists both poll loops in the root pithead script match on (rigforge#344 added pending and
# age_seconds). A status neither arm names must stay non-terminal — it must never read as applied.
# pithead-sync copies the tree to /data/rigforge every boot; `pithead local-miner` runs
# its setup with RIGFORGE_APPLIANCE=1 when local_miner.enabled.
#
# The toolchain is RigForge's Debian dependency list, with one naming fix: trixie ships the
# cpupower CLI as linux-cpupower (linux-tools-common is Ubuntu's name and does not exist here).
# msr-tools gives doctor its rdmsr probe; gettext-base is envsubst, which renders the unit on
# every boot and is the ONLY tool a prebuilt tree strictly needs.
COPY os/rootfs/fetch-archive.sh /usr/local/bin/fetch-archive
ARG RIGFORGE_VERSION=v1.19.0
ARG RIGFORGE_REF=04f8799955989120cf0a36121d3391cc5b5f5661
RUN sh /usr/local/bin/fetch-archive \
        "https://github.com/p2pool-starter-stack/rigforge/archive/${RIGFORGE_REF}.tar.gz" /tmp/rigforge.tar.gz \
    && mkdir -p /opt/rigforge \
    && tar -xzf /tmp/rigforge.tar.gz -C /opt/rigforge --strip-components=1 \
    && rm -rf /tmp/rigforge.tar.gz /opt/rigforge/.[!.]* /opt/rigforge/*.md /opt/rigforge/docs /opt/rigforge/images /opt/rigforge/scripts /opt/rigforge/tests /opt/rigforge/tools /opt/rigforge/Makefile /opt/rigforge/package.json /opt/rigforge/package-lock.json \
    && chmod +x /opt/rigforge/rigforge.sh \
    && printf 'ref=%s version=%s\n' "$RIGFORGE_REF" "$(tr -d ' \t\r\n' </opt/rigforge/VERSION)" \
        >/opt/rigforge/RIGFORGE_REF \
    && rm /usr/local/bin/fetch-archive
# Prebuild XMRig at RigForge's own pin, read from the baked tree so the two cannot drift. The
# appliance may be Tor-only, and RigForge's build step clones github over clearnet — so the
# clone happens HERE, on the build host, and pithead-sync seeds the result into the workspace
# where RigForge's "already built" check accepts it (binary + commit marker + sha record + donate
# minimum marker, the exact format rigforge.sh writes). The donate patch matches compile_xmrig at
# DONATION 0 (default and minimum level 0).
# The sed anchors match rigforge.sh's exact NAME="${NAME:-value}" quoting; a cosmetic upstream
# reformat extracts nothing, so the guard names the cause instead of failing mute mid-chain.
RUN set -e \
    && XMRIG_VERSION=$(sed -n 's/^XMRIG_VERSION="${XMRIG_VERSION:-\(.*\)}"$/\1/p' /opt/rigforge/rigforge.sh) \
    && XMRIG_COMMIT=$(sed -n 's/^XMRIG_COMMIT="${XMRIG_COMMIT:-\(.*\)}"$/\1/p' /opt/rigforge/rigforge.sh) \
    && { test -n "$XMRIG_VERSION" && test -n "$XMRIG_COMMIT" || { \
            echo "could not extract the XMRig pin from rigforge.sh — its XMRIG_VERSION/XMRIG_COMMIT quoting no longer matches the sed anchors above; update them to the new format" >&2; \
            exit 1; }; } \
    && git clone --quiet --branch "$XMRIG_VERSION" --depth 1 https://github.com/xmrig/xmrig.git /tmp/xmrig \
    && test "$(git -C /tmp/xmrig rev-parse HEAD)" = "$XMRIG_COMMIT" \
    && sed -i 's/kDefaultDonateLevel = 1;/kDefaultDonateLevel = 0;/; s/kMinimumDonateLevel = 1;/kMinimumDonateLevel = 0;/' /tmp/xmrig/src/donate.h \
    && grep -Fxq 'constexpr const int kDefaultDonateLevel = 0;' /tmp/xmrig/src/donate.h \
    && grep -Fxq 'constexpr const int kMinimumDonateLevel = 0;' /tmp/xmrig/src/donate.h \
    && cmake -S /tmp/xmrig -B /tmp/xmrig/build -DWITH_HWLOC=ON >/dev/null \
    && make -C /tmp/xmrig/build -j"$(nproc)" >/dev/null \
    && mkdir -p /opt/rigforge/prebuilt/xmrig/build \
    && install -m 755 /tmp/xmrig/build/xmrig /opt/rigforge/prebuilt/xmrig/build/xmrig \
    && printf '%s\n' "$XMRIG_COMMIT" >/opt/rigforge/prebuilt/xmrig/.rigforge-commit \
    && printf '0\n' >/opt/rigforge/prebuilt/xmrig/.rigforge-donate-min \
    && sha256sum /opt/rigforge/prebuilt/xmrig/build/xmrig | awk '{print $1}' \
        >/opt/rigforge/prebuilt/xmrig/.rigforge-sha256 \
    && rm -rf /tmp/xmrig

# Appliance identity: the engine pin doctor and the wizard read, hugepages (load-bearing for the
# memory caps — the RandomX dataset must land in hugetlbfs, not the cgroup), persistent journald
# (a headless box that loses its logs on reboot is undebuggable).
RUN printf 'PITHEAD_ENGINE=podman\n' >> /etc/environment \
    && printf 'vm.nr_hugepages=3072\n' > /etc/sysctl.d/99-pithead-hugepages.conf \
    && mkdir -p /etc/systemd/journald.conf.d \
    && printf '[Journal]\nStorage=persistent\nSystemMaxUse=400M\n' > /etc/systemd/journald.conf.d/pithead.conf \
    && mkdir -p /var/log/journal # bind-mount target for pithead-journal-persist.service (#1030)

# Hardware/systemd watchdog: catch a soft-hung kernel or wedged init on an unattended headless
# box — the case panic=60 (grub.cfg) and container restart policies cannot see, because nothing
# panicked and PID 1 is the thing that stopped pinging. systemd feeds /dev/watchdog every
# RuntimeWatchdogSec/2; miss the full interval and the platform watchdog hard-resets the machine.
# 20s is the balance point: long enough that a RandomX-loaded box under a GC or IO stall is not
# falsely reset, short enough that a real hang self-heals in well under a minute. RebootWatchdogSec
# arms the watchdog across a shutdown too, so a reboot that itself wedges still resets rather than
# hanging forever. No /dev/watchdog (a KVM guest or bench box with no virtual watchdog device) is a
# safe no-op — systemd logs the missing device and carries on; real appliance hardware exposes one
# (iTCO_wdt and friends auto-probe), which is where this earns its keep.
RUN mkdir -p /etc/systemd/system.conf.d \
    && printf '[Manager]\nRuntimeWatchdogSec=20s\nRebootWatchdogSec=2min\n' > /etc/systemd/system.conf.d/pithead-watchdog.conf

# Container storage lives on the DATA partition, never on the root overlay. Two reasons, both
# load-bearing: podman's overlay driver cannot stack on the appliance's overlayfs root ("'overlay' is not
# supported over overlayfs"), and images/containers must survive A/B updates and reboots — the
# root overlay is discarded. This is the plan's "/var/lib/containers on the labeled data
# partition" rule; the mount guard lives on the units that use it.
RUN mkdir -p /etc/containers && printf '[storage]\ndriver = "overlay"\nrunroot = "/run/containers/storage"\ngraphroot = "/data/containers/storage"\n' \
        > /etc/containers/storage.conf
# Docker's short-name semantics, explicitly: the stack was written against docker, where a bare
# image name implies docker.io. Podman's native path refuses short names without this — the
# compat API (compose) resolves them, `docker run` via the shim does not, and that split cost a
# provisioning run. Every first-party image is digest-pinned regardless; this only restores the
# implied registry for the few upstream refs.
RUN printf 'unqualified-search-registries = ["docker.io"]\n' > /etc/containers/registries.conf.d/pithead-docker-compat.conf

# The wizard's image, staged by os/build-image.sh — loaded into podman storage on first boot
# (pithead firstboot-wizard), so the setup page comes up with no registry reachable.
COPY os/rootfs/images/ /opt/pithead/images/
RUN printf '[Match]\nName=en*\nName=eth*\n\n[Network]\nDHCP=ipv4\nIPv6AcceptRA=no\nMulticastDNS=yes\n\n[DHCPv4]\nUseDomains=yes\n' \
        > /etc/systemd/network/10-wired.network

# First boot: time sync, then the wizard (only while unprovisioned). The unit's console output
# carries the URL + one-time token per the phase-3 design.
COPY os/overlay/pithead-firstboot.service /etc/systemd/system/pithead-firstboot.service
COPY os/overlay/pithead-sync.service /etc/systemd/system/pithead-sync.service
COPY os/overlay/pithead-sync /usr/local/sbin/pithead-sync
# State mounts derive from the boot disk every boot, never labels: every pithead disk carries the same labels, and two at once made LABEL= mount the wrong /data.
COPY os/overlay/pithead-mount-generator /usr/lib/systemd/system-generators/pithead-mount-generator
COPY os/overlay/pithead-boot.service os/overlay/pithead-setup-again.service os/overlay/pithead-address-watch.service os/overlay/pithead-address-watch.timer os/overlay/pithead-miner-recovery.service os/overlay/pithead-miner-recovery.timer /etc/systemd/system/
COPY os/overlay/pithead-boot os/overlay/pithead-boot-stack-health os/overlay/pithead-boot-version os/overlay/pithead-address-watch os/overlay/pithead-miner-recovery /usr/local/sbin/
COPY os/overlay/pithead-egress-audit.service /etc/systemd/system/pithead-egress-audit.service
COPY os/overlay/pithead-egress-audit /usr/local/sbin/pithead-egress-audit
RUN mkdir -p /etc/containers/containers.conf.d
COPY os/rootfs/pithead-podman-events.conf /etc/containers/containers.conf.d/pithead-events.conf
COPY os/rootfs/pithead-egress-audit-slice /usr/local/share/pithead/02f-host-egress-audit.sh
COPY data/egress-map.tsv /usr/share/pithead/egress-map.tsv
COPY os/overlay/pithead-media-config /usr/local/sbin/pithead-media-config
# Hugepages sizing (#977): the sysctl.d reservation above is sized for the supported 16 GB machine;
# this unit corrects it every boot on smaller RAM — loudly — before either boot owner starts a
# container. Its own unit, not a pithead-boot stage: the reservation lands on EVERY boot, the unprovisioned first one included.
COPY os/overlay/pithead-hugepages.service /etc/systemd/system/pithead-hugepages.service
COPY os/overlay/pithead-hugepages /usr/local/sbin/pithead-hugepages
# The pool's SECOND writer (#1724): xmrig runs as root and grows nr_hugepages through sysfs; this drop-in fences the miner unit off both subtrees.
COPY os/overlay/pithead-xmrig-hugepages.conf /etc/systemd/system/xmrig.service.d/pithead-hugepages.conf
COPY os/overlay/pithead-serial-port-present /usr/local/sbin/pithead-serial-port-present
ARG SERIAL_GETTY_UNIT_PREFIX=serial-getty
COPY os/overlay/pithead-serial-getty.conf /etc/systemd/system/${SERIAL_GETTY_UNIT_PREFIX}@ttyS0.service.d/override.conf
# The two-tier reset's deep tier and the wedged-/data recovery path: reformats /data before it
# mounts, on a `pithead factory-reset` request (ESP marker) or a genuinely unmountable partition.
# Ordered before data.mount by its unit; fail-safe — a healthy, unmarked partition is never touched.
COPY os/overlay/pithead-data-reset.service /etc/systemd/system/pithead-data-reset.service
COPY os/overlay/pithead-data-reset /usr/local/sbin/pithead-data-reset
# CPU governor: hold cores at performance every boot; a no-op with no cpufreq (co-location note on the unit).
COPY os/overlay/pithead-cpu-governor.service /etc/systemd/system/pithead-cpu-governor.service
# Host identity (#894/#895): neither SSH host keys nor machine-id may ship CONCRETE — both were
# baked by their packages' own postinst (openssh-server, systemd, dbus), extractable from a
# published release and identical across every machine flashed from one. dbus's copy counts
# fully too: its first-boot logic PREFERS /var/lib/dbus/machine-id when present, resurrecting
# the shared identity even with /etc emptied (the KVM reset leg caught exactly that — every
# "fresh" boot minting the same id). The symlink below fixes dbus; the boot-time mechanism that
# generates (once) and persists both on /data, the single persistence root, fixes the rest.
COPY os/overlay/pithead-ssh-host-keys.conf /etc/systemd/system/ssh.service.d/pithead-host-keys.conf
COPY os/overlay/pithead-ssh-host-keys /usr/local/sbin/pithead-ssh-host-keys
COPY os/overlay/pithead-tor /usr/local/sbin/pithead-tor
COPY os/overlay/pithead-machine-id.service /etc/systemd/system/pithead-machine-id.service
COPY os/overlay/pithead-machine-id /usr/local/sbin/pithead-machine-id
COPY os/overlay/pithead-boot-version.service os/overlay/pithead-journal-persist.service /etc/systemd/system/
COPY os/overlay/pithead-journal-persist /usr/local/sbin/pithead-journal-persist
COPY os/overlay/pithead-stack-stop.service /etc/systemd/system/pithead-stack-stop.service
COPY os/overlay/pithead-stack-stop-order.conf /etc/systemd/system/libpod-.scope.d/50-pithead-stop-order.conf
COPY os/overlay/pithead-overlay-heal /usr/local/sbin/pithead-overlay-heal
RUN chmod +x /usr/local/sbin/pithead-overlay-heal && systemctl enable pithead-stack-stop.service
RUN mkdir -p /etc/ssh/sshd_config.d \
    && printf 'HostKey /data/ssh/ssh_host_ed25519_key\n' > /etc/ssh/sshd_config.d/pithead-host-keys.conf \
    && rm -f /etc/ssh/ssh_host_* \
    && : > /etc/machine-id \
    && ln -sf /etc/machine-id /var/lib/dbus/machine-id
# An empty machine-id makes systemd treat EVERY boot as a first boot (the volatile /etc upper
# resets it each power cycle), and on first boot PID 1 applies preset-all in enable-only mode.
# Debian ships no preset files, and systemd's no-preset fallback is "enable" — which would
# quietly re-enable every installable unit, ssh.service included, on a RELEASE image. The
# blanket disable-* preset turns that pass into a no-op; the enable symlinks written at build
# below live in the image's /etc and presets never touch existing state. systemd-firstboot
# would likewise re-run per boot and can prompt on the console for anything it finds unset —
# masked: this image bakes its own locale/timezone, and the console password is pithead's.
RUN mkdir -p /etc/systemd/system-preset \
    && printf 'disable *\n' > /etc/systemd/system-preset/00-pithead.preset \
    && systemctl mask systemd-firstboot.service tor.service tor@default.service htpdate.service
RUN chmod +x /usr/local/sbin/pithead-sync /usr/local/sbin/pithead-boot /usr/local/sbin/pithead-boot-version /usr/local/sbin/pithead-media-config /usr/local/sbin/pithead-hugepages /usr/local/sbin/pithead-address-watch /usr/local/sbin/pithead-miner-recovery /usr/local/sbin/pithead-data-reset /usr/local/sbin/pithead-ssh-host-keys /usr/local/sbin/pithead-machine-id /usr/local/sbin/pithead-journal-persist /usr/local/sbin/pithead-tor /usr/lib/systemd/system-generators/pithead-mount-generator
# The updater is chosen per image. The package install above includes RAUC only when selected;
# leaving PITHEAD_UPDATER empty builds the same rootfs with no updater at all.
# NB: `rauc` is the CLI ONLY. Debian splits the D-Bus daemon into `rauc-service`, which is not even
# a Recommends of `rauc` — so --no-install-recommends is not what drops it, the package simply has
# to be named. Install just `rauc` and you get a binary that cannot install anything, failing with
# "de.pengutronix.rauc was not provided by any .service files" rather than anything that names a
# missing daemon. Both packages are required.
# The disk installer and the boot config it writes to a target. No image payload ships with it —
# it copies the running slot, so the artifact does not carry a compressed copy of itself.
COPY os/installer/pithead-install /usr/local/sbin/pithead-install
COPY os/rauc/grub.cfg /usr/share/pithead/grub.cfg
RUN chmod +x /usr/local/sbin/pithead-install

# The appliance partition layout. systemd-repart creates slot B and /data on the target machine's
# real disk at first boot, so the shipped image carries only the ESP and slot A.
COPY os/rootfs/repart.d/ /usr/lib/repart.d/
# pithead-boot, NOT podman-restart, recovers the stack after a power cycle (#792): the stack is
# compose-managed, and podman-restart started the containers into its own oneshot cgroup — then
# systemd stopped the unit and SIGKILLed the conmon processes it had just spawned. The boot unit
# also re-renders derived config (#790) and health-gates the A/B slot commit (#793).
# mDNS over IPv4 only: advertising AAAA records made clients that cannot route to the box's
# IPv6 (a Wi-Fi laptop on a different segment than the box's ethernet) try v6 first and stall
# on ERR_ADDRESS_UNREACHABLE before falling back — pithead.local "took forever" on a healthy
# LAN. The console prints the v4 address; the name should resolve to the same thing.
RUN sed -i 's/^#\?use-ipv6=.*/use-ipv6=no/' /etc/avahi/avahi-daemon.conf
RUN systemctl enable podman.socket pithead-boot.service pithead-cpu-governor.service avahi-daemon \
        systemd-timesyncd systemd-resolved \
        systemd-networkd systemd-networkd-wait-online pithead-sync.service pithead-firstboot.service \
        pithead-data-reset.service pithead-machine-id.service pithead-hugepages.service pithead-egress-audit.service \
        pithead-journal-persist.service pithead-setup-again.service pithead-boot-version.service \
        pithead-address-watch.timer pithead-miner-recovery.timer \
    && systemctl disable ssh
# systemd-repart.service is static — it is pulled in by sysinit.target, and `systemctl enable` on a
# static unit is an error that would fail the build. Assert it is present instead.
RUN test -f /usr/lib/systemd/system/systemd-repart.service

# TEST-ONLY hooks (tests/os/run.sh --phase update): both default EMPTY and change nothing in a
# release build. A pubkey enables root-key SSH so the harness can drive `rauc` in the guest;
# the marker distinguishes v1/v2 slots across the A/B cycle.
#
# The SSH bake is also what DEFINES the build variant, so it is stamped here (#819): a baked key
# means a debug image, no key means the shell-less release. /etc/pithead-variant travels with the
# rootfs into the image, every installed slot and the update bundle's [meta.pithead] section —
# `pithead os-update` compares the running stamp against the bundle's, because a debug box that
# silently takes a release bundle loses the SSH channel performing the install.
ARG PITHEAD_TEST_SSH_PUBKEY=""
ARG PITHEAD_TEST_MARKER=""
RUN if [ -n "$PITHEAD_TEST_SSH_PUBKEY" ]; then \
        mkdir -p /root/.ssh && chmod 700 /root/.ssh \
        && printf '%s\n' "$PITHEAD_TEST_SSH_PUBKEY" > /root/.ssh/authorized_keys \
        && chmod 600 /root/.ssh/authorized_keys \
        && systemctl enable ssh \
        && printf 'debug\n' > /etc/pithead-variant; \
    else \
        printf 'release\n' > /etc/pithead-variant; \
    fi \
    && if [ -n "$PITHEAD_TEST_MARKER" ]; then \
        printf '%s\n' "$PITHEAD_TEST_MARKER" > /etc/pithead-test-marker; \
    fi
RUN printf 'IUCODE_TOOL_INITRAMFS=yes\nIUCODE_TOOL_SCANCPUS=no\n' >>/etc/default/intel-microcode \
    && printf 'AMD64UCODE_INITRAMFS=yes\n' >>/etc/default/amd64-microcode \
    && update-initramfs -u -k all \
    && for initrd in /boot/initrd.img-*; do \
        lsinitramfs -l "$initrd" | awk '$NF == "kernel/x86/microcode/GenuineIntel.bin" && $5 >= 4194304 { i = 1 } \
            $NF == "kernel/x86/microcode/AuthenticAMD.bin" && $5 > 0 { a = 1 } END { exit !(i && a) }' || exit 1; \
    done

ARG PITHEAD_BUILD_BRANCH=""
ARG PITHEAD_BUILD_TIME=""
ARG PITHEAD_BUILD_KIND=""
RUN printf 'BUILD_BRANCH=%s\nBUILD_TIME=%s\nBUILD_KIND=%s\n' "$PITHEAD_BUILD_BRANCH" "$PITHEAD_BUILD_TIME" "$PITHEAD_BUILD_KIND" > /opt/pithead/BUILD_INFO
