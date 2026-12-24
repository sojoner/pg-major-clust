# syntax=docker/dockerfile:1
# Latest upstream images: the official pgvector image contains PostgreSQL and pgvector.
ARG PG_MAJOR=19
ARG PGVECTOR_IMAGE=pgvector/pgvector:pg${PG_MAJOR}-trixie
FROM rust:1-slim-trixie AS rust

# ---- dev: PostgreSQL + pgvector + Rust toolchain. The source is mounted at /src. ----
FROM pgvector/pgvector:pg${PG_MAJOR}-trixie AS dev
COPY --from=rust /usr/local/rustup /usr/local/rustup
COPY --from=rust /usr/local/cargo /usr/local/cargo
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:$PATH CARGO_TARGET_DIR=/target
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates build-essential pkg-config clang libclang-dev libicu-dev postgresql-server-dev-${PG_MAJOR} \
    && rm -rf /var/lib/apt/lists/*
# Must equal the pgrx version in Cargo.toml
ARG PGRX_VERSION=0.20.1
RUN cargo install --locked cargo-pgrx --version ${PGRX_VERSION} \
    && cargo pgrx init --pg${PG_MAJOR} /usr/bin/pg_config \
    && rm -rf /target
WORKDIR /src

# ---- build: compile the extension ----
FROM dev AS build
COPY . .
RUN cargo pgrx install --release --pg-config /usr/bin/pg_config

# ---- runtime: PostgreSQL + pgvector + pg_major_clust ----
FROM ${PGVECTOR_IMAGE} AS runtime
COPY --from=build /usr/lib/postgresql/${PG_MAJOR}/lib/pg_major_clust.so /usr/lib/postgresql/${PG_MAJOR}/lib/
COPY --from=build /usr/share/postgresql/${PG_MAJOR}/extension/pg_major_clust* /usr/share/postgresql/${PG_MAJOR}/extension/
