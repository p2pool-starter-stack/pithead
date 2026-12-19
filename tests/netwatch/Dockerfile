FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

RUN apk add --no-cache --upgrade busybox busybox-binsh ssl_client libcrypto3 libssl3 musl musl-utils zlib conntrack-tools tcpdump

ENTRYPOINT ["/usr/sbin/conntrack"]
