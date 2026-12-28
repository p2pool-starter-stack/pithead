FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

RUN apk add --no-cache --upgrade busybox busybox-binsh ssl_client libcrypto3 libssl3 musl musl-utils zlib conntrack-tools tcpdump

ENTRYPOINT ["/usr/sbin/conntrack"]
