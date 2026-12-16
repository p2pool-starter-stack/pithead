FROM tecnativa/docker-socket-proxy:v0.5.0@sha256:1f5038b54f06c3e18422902cf00ba21803d1c97805aae032e5e6673d532d3459

RUN apk add --no-cache --upgrade "busybox>=1.37.0-r32" "busybox-binsh>=1.37.0-r32" "ssl_client>=1.37.0-r32" libcrypto3 libssl3 musl musl-utils pcre2 zlib \
    && haproxy -v >/dev/null
