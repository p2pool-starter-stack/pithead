FROM python:3.11-slim@sha256:460ebf263e489b10d56154d7e3f4380623a3dbbb28c1c71d49a0a9766864801d AS base

ENV UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/app/.venv \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    PATH="/app/.venv/bin:$PATH"

RUN apt-get update && apt-get install -y --no-install-recommends \
    apt \
    bash \
    gzip \
    iproute2 \
    libc-bin \
    libc6 \
    libpcre2-8-0 \
    libsqlite3-0 \
    libssl3t64 \
    libzstd1 \
    login.defs \
    openssl \
    openssl-provider-legacy \
    passwd \
    perl-base \
    zlib1g \
    && rm -rf /var/lib/apt/lists/* \
    && python -m pip uninstall -y --root-user-action=ignore setuptools wheel

WORKDIR /app

COPY pyproject.toml uv.lock ./
COPY mining_dashboard/ ./mining_dashboard/
RUN chmod -R a+rX mining_dashboard

FROM ghcr.io/astral-sh/uv:0.14.0@sha256:63f073253f2826c7776cfd6072c08003422c4ada0ed87c7edc734ad2358f2c7f AS uv

FROM base AS build
COPY --from=uv /uv /bin/
RUN --mount=type=cache,target=/root/.cache/uv uv sync --locked

# ==========================================================================
# Test stage: add the test extras to the venv and run the suite with coverage.
# Build explicitly with `docker build --target test .` (CI does this);
# a normal `docker compose build` targets the production stage and skips it.
# ==========================================================================
FROM build AS test
RUN --mount=type=cache,target=/root/.cache/uv uv sync --locked --extra test
COPY tests/ ./tests/
COPY healthcheck.sh ./
RUN python -m pytest --cov=mining_dashboard --cov-report=term-missing --cov-fail-under=80

# ==========================================================================
# Production stage: copy ONLY the resolved venv from `build` (no uv binary) and run it.
# ==========================================================================
FROM base AS production
COPY --from=build /app/.venv /app/.venv
COPY entrypoint.sh healthcheck.sh ./
RUN chmod 755 entrypoint.sh healthcheck.sh && rm -rf mining_dashboard/sim mining_dashboard/client/tari/proto

ARG PITHEAD_VERSION=""
ARG PITHEAD_GIT_COMMIT=""
ARG PITHEAD_GIT_BRANCH=""
ARG PITHEAD_GIT_COMMIT_FULL=""
ARG PITHEAD_BUILD_KIND=""
ARG PITHEAD_RELEASE=""
ENV PITHEAD_VERSION=$PITHEAD_VERSION \
    PITHEAD_GIT_COMMIT=$PITHEAD_GIT_COMMIT \
    PITHEAD_GIT_BRANCH=$PITHEAD_GIT_BRANCH \
    PITHEAD_GIT_COMMIT_FULL=$PITHEAD_GIT_COMMIT_FULL \
    PITHEAD_BUILD_KIND=$PITHEAD_BUILD_KIND \
    PITHEAD_RELEASE=$PITHEAD_RELEASE
LABEL org.opencontainers.image.title="Pithead Dashboard" \
      org.opencontainers.image.version=$PITHEAD_VERSION \
      org.opencontainers.image.revision=$PITHEAD_GIT_COMMIT

RUN groupadd -g 1000 pithead && useradd -u 1000 -g 1000 -m -s /usr/sbin/nologin pithead \
    && install -d -o pithead -g pithead /data /clearnet-state
RUN date -u '+%Y-%m-%dT%H:%M:%SZ' > /app/BUILD_TIME
USER pithead

ENTRYPOINT ["/bin/bash", "/app/entrypoint.sh"]
