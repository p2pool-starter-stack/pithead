FROM tecnativa/docker-socket-proxy:3.4@sha256:4b1720d61e834edd1045a6ea10ed1695d86a61b9e84ea4a4fd07069298cc8fd2

RUN apk add --no-cache --upgrade "busybox>=1.37.0-r32" "busybox-binsh>=1.37.0-r32" "ssl_client>=1.37.0-r32" libcrypto3 libssl3 musl musl-utils pcre2 zlib \
    && sed -i 's|(/libpod)?||g' /usr/local/etc/haproxy/haproxy.cfg.template \
    && ! grep -E '^[[:space:]]*(http-request allow|use_backend).*libpod' /usr/local/etc/haproxy/haproxy.cfg.template \
    && haproxy -v >/dev/null
