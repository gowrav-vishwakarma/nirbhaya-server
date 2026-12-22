# syntax=docker/dockerfile:1.7
# SOS Bharat API: an Elixir release on Ubuntu 24.04, running as a non-root user.
#
#   docker build -t sosbharat-api:$(git rev-parse --short HEAD) .
#   docker run --env-file .env -e BIND_IP=0.0.0.0 -p 127.0.0.1:4100:4100 sosbharat-api:<tag>
#
# Build and runtime use the same Ubuntu release so the Erlang runtime finds the OpenSSL and
# glibc it was built against.

ARG ELIXIR_IMAGE=hexpm/elixir:1.20.5-erlang-29.1.2-ubuntu-noble-20261110
ARG RUNTIME_IMAGE=ubuntu:noble-20261110

FROM ${ELIXIR_IMAGE} AS build
# 1 = e2e image: compiles in the dev-only routes (see config/prod.exs). Never for production.
ARG E2E_BUILD=0
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 MIX_ENV=prod SOS_E2E_BUILD=${E2E_BUILD}
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential ca-certificates git \
 && rm -rf /var/lib/apt/lists/*
RUN mix local.hex --force && mix local.rebar --force
WORKDIR /src
# Dependencies first so a code change doesn't refetch and recompile them.
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile
COPY lib lib
COPY priv priv
COPY rel rel
COPY config/runtime.exs config/
RUN mix compile && mix release --overwrite --path /out

FROM ${RUNTIME_IMAGE}
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
# The Erlang runtime needs OpenSSL, ncurses and libstdc++; curl is for health checks.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl libncurses6 libssl3t64 libstdc++6 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build --chown=ubuntu:ubuntu /out /app
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="sosbharat-api" org.opencontainers.image.revision="${GIT_SHA}"
# Local storage (STORAGE=local): a volume mounted here is writable by the app user.
RUN install -d -o ubuntu -g ubuntu /tmp/uploads
USER ubuntu
ENV PHX_SERVER=true PORT=4100 RELEASE_TMP=/tmp
EXPOSE 4100
HEALTHCHECK --interval=30s --timeout=3s CMD curl -fsS http://127.0.0.1:4100/health/live || exit 1
CMD ["/app/bin/sos_bharat", "start"]
