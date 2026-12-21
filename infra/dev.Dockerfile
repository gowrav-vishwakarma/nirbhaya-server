# Dev image for bin/mix: Elixir + what deps need to compile (C compiler for NIFs, git, CA certs).
FROM hexpm/elixir:1.20.5-erlang-29.1.2-ubuntu-noble-20261110
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential ca-certificates git inotify-tools curl \
 && rm -rf /var/lib/apt/lists/*
