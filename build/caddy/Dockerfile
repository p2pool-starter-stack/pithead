FROM caddy:2.11.9-builder-alpine@sha256:9b3b78b3c3217d80a9c3b1ed0bef225f88a08b13b6ab49d2acb9c25236ce2d8b AS build

ARG X_NET_VERSION=v0.64.0
ARG COMPRESS_VERSION=v1.20.5
ENV GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
RUN xcaddy build "${CADDY_VERSION}" --replace "golang.org/x/net=golang.org/x/net@${X_NET_VERSION}" \
        --replace "github.com/klauspost/compress=github.com/klauspost/compress@${COMPRESS_VERSION}" --output /usr/bin/caddy \
    && go version -m /usr/bin/caddy > /tmp/modules \
    && grep -Eq "^[[:space:]]+dep[[:space:]]+github.com/caddyserver/caddy/v2[[:space:]]+${CADDY_VERSION}[[:space:]]+h1:" /tmp/modules \
    && grep -Eq "^[[:space:]]+=>[[:space:]]+golang.org/x/net[[:space:]]+${X_NET_VERSION}[[:space:]]+h1:" /tmp/modules \
    && grep -Eq "^[[:space:]]+=>[[:space:]]+github.com/klauspost/compress[[:space:]]+${COMPRESS_VERSION}[[:space:]]+h1:" /tmp/modules

FROM caddy:2.11.9@sha256:ba5419d52b77fc3e52d78418342ed27f009d9d36dbae790d12a5dfbbde1b4ab7

COPY --from=build /usr/bin/caddy /usr/bin/caddy
RUN apk add --no-cache --upgrade "busybox>=1.37.0-r32" "busybox-binsh>=1.37.0-r32" "ssl_client>=1.37.0-r32" libcrypto3 libssl3 \
    && setcap cap_net_bind_service=+ep /usr/bin/caddy \
    && caddy version | grep -q "^${CADDY_VERSION} "
