FROM caddy:2.11.9-builder-alpine@sha256:86e132d1d6db8850352b2dbc15f82a4cb25363ac305ee41e11405873e5931f37 AS build

ARG X_NET_VERSION=v0.62.0
ENV GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
RUN xcaddy build "${CADDY_VERSION}" --replace "golang.org/x/net=golang.org/x/net@${X_NET_VERSION}" --output /usr/bin/caddy \
    && go version -m /usr/bin/caddy > /tmp/modules \
    && grep -Eq "^[[:space:]]+dep[[:space:]]+github.com/caddyserver/caddy/v2[[:space:]]+${CADDY_VERSION}[[:space:]]+h1:" /tmp/modules \
    && grep -Eq "^[[:space:]]+=>[[:space:]]+golang.org/x/net[[:space:]]+${X_NET_VERSION}[[:space:]]+h1:" /tmp/modules

FROM caddy:2.11.9@sha256:4851e54a46b206517c574821bb5cc67f170d2156041e9fbc4c9193b45e84a75b

COPY --from=build /usr/bin/caddy /usr/bin/caddy
RUN apk add --no-cache --upgrade "busybox>=1.37.0-r32" "busybox-binsh>=1.37.0-r32" "ssl_client>=1.37.0-r32" libcrypto3 libssl3 \
    && setcap cap_net_bind_service=+ep /usr/bin/caddy \
    && caddy version | grep -q "^${CADDY_VERSION} "
