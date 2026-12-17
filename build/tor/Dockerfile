# Pinned to a named minor version by digest (#135, #373). The digest is authoritative; the tag
# names the Alpine minor line (3.24) so Dependabot's patch-update policy has a real version to track.
FROM alpine:3.24@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6

RUN addgroup -S -g 101 tor \
    && adduser -S -D -H -h /var/lib/tor -s /sbin/nologin -u 100 -G tor -g tor tor \
    && apk add --no-cache --upgrade busybox busybox-binsh ssl_client libcrypto3 libssl3 musl musl-utils tor netcat-openbsd \
    && [ "$(id -u tor):$(id -g tor)" = 100:101 ]

COPY torrc.template /etc/tor/torrc.template
COPY entrypoint.sh /usr/local/bin/tor-entrypoint.sh
RUN chmod 644 /etc/tor/torrc.template && chmod 755 /usr/local/bin/tor-entrypoint.sh

COPY healthcheck.sh /usr/local/bin/tor-healthcheck.sh
RUN chmod 755 /usr/local/bin/tor-healthcheck.sh
COPY control-signal.sh /usr/local/bin/tor-control-signal.sh
RUN chmod 755 /usr/local/bin/tor-control-signal.sh

COPY recovery-diagnose.sh /usr/local/bin/tor-recovery-diagnose.sh
RUN chmod 755 /usr/local/bin/tor-recovery-diagnose.sh
COPY diagnostics.sh /usr/local/bin/tor-diagnostics.sh
RUN chmod 755 /usr/local/bin/tor-diagnostics.sh

RUN mkdir -p /var/lib/tor && chown -R tor /var/lib/tor

USER tor

ENTRYPOINT ["/usr/local/bin/tor-entrypoint.sh"]
