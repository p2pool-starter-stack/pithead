# Pinned by digest (#135) so the ubuntu:24.04 tag can't be silently re-pointed.
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

RUN for attempt in 1 2 3; do apt-get update && break || { [ "$attempt" = 3 ] && exit 1; sleep "$((attempt * 5))"; }; done && apt-get install -y \
    apt \
    dpkg perl-base \
    libc-bin libc6 \
    login passwd \
    bzip2 ca-certificates curl gettext-base jq \
    && rm -rf /var/lib/apt/lists/*

# Define Monero version and SHA256 hash for binary verification
# Refer to https://www.getmonero.org/downloads/hashes.txt for validation
ARG MONERO_VERSION=v0.18.5.5
ARG MONERO_HASH=143522112e46ff2a878e96986302da732fa51a34411e4a3a75e75c3775f82978

# Download, verify integrity, and install the Monero daemon (monerod) plus monero-wallet-rpc.
# monero-wallet-rpc ships in the SAME CLI tarball (already verified by the hash above), so the
# view-only payout-confirmation wallet (#381) reuses this image with no new download or pin.
COPY download.sh /usr/local/bin/download-monero
RUN sh /usr/local/bin/download-monero "${MONERO_HASH}" 300 monero.tar.bz2 \
    "https://downloads.getmonero.org/cli/monero-linux-x64-${MONERO_VERSION}.tar.bz2" \
    "https://dlsrc.getmonero.org/cli/monero-linux-x64-${MONERO_VERSION}.tar.bz2" \
    && tar xvjf monero.tar.bz2 \
    && mv monero-*-linux-gnu-*/monerod /usr/local/bin/monerod \
    && mv monero-*-linux-gnu-*/monero-wallet-rpc /usr/local/bin/monero-wallet-rpc \
    && chmod +x /usr/local/bin/monerod /usr/local/bin/monero-wallet-rpc \
    && rm -rf monero*

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 755 /usr/local/bin/entrypoint.sh

COPY wallet-entrypoint.sh /usr/local/bin/wallet-entrypoint.sh
COPY wallet-healthcheck.sh /usr/local/bin/wallet-healthcheck.sh
RUN chmod 755 /usr/local/bin/wallet-entrypoint.sh /usr/local/bin/wallet-healthcheck.sh

COPY healthcheck.sh /usr/local/bin/monerod-healthcheck.sh
RUN chmod 755 /usr/local/bin/monerod-healthcheck.sh

COPY peers.sh /usr/local/bin/monerod-peers.sh
RUN chmod 755 /usr/local/bin/monerod-peers.sh

RUN install -d -o ubuntu -g ubuntu /home/ubuntu /home/ubuntu/wallets
WORKDIR /home/ubuntu
USER ubuntu
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
