# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A PostgreSQL extension (Rust, pgrx) with one window function, `majorclust()`, that clusters the rows of a window partition by their pgvector embeddings. `SPEC.md` is the specification; `docs/` holds the user documentation.

## Commands

Everything that needs PostgreSQL or pgrx runs in Docker through the Makefile (`make help`). Do not use `cargo build` on the host: the host has no `cargo-pgrx`, and its Rust can be older than `rust-version` in `Cargo.toml`.

```sh
make install     # compile the working copy in the dev container and install it (then reconnect)
make test        # install, run the unit tests, run tests/majorclust.sql in a fresh database
make sample      # install, embed 500 articles, run the quality check tests/sample.sql (F-measure >= 0.8)
make lifecycle   # install, pgvector upgrade, dump/restore and removal, in a separate container
make psql        # psql on database "majorclust" (localhost:5434, password "majorclust")
```

Add `PG_MAJOR=18` to any command for PostgreSQL 18 (default 19).

Unit tests need no container, because `src/cluster.rs` has no dependencies. The last argument filters by test name:

```sh
rustc --edition 2024 --test src/cluster.rs -o /tmp/cluster_test && /tmp/cluster_test neighbors_match
```

`tests/majorclust.sql` is one script that stops at the first failed check; it has no way to run a single case.

Format with `rustfmt` (`rustfmt.toml`: width 100). There is no lint target.

`eval/run.sh` reproduces `docs/evaluation.md` (`eval/run.sh load` once, then `eval/run.sh [check|models|sweep|options|topk|example|runtime]`; needs `make install`). `eval/reuters/run.sh` reproduces the Reuters experiment (needs `make sample`). `eval/reuters/data/` holds downloaded data and third-party Python packages; exclude it from searches.

## Architecture

- `src/cluster.rs`: the whole algorithm in pure Rust (centre on the selection mean, all-pairs similarity, top-`k` symmetric graph, relabel loop, statistics). Keep PostgreSQL calls out of it, so that it stays testable with plain `rustc`. Cancellation reaches it through the `on_block` callback.
- `src/lib.rs`: the PostgreSQL side. It does not use `#[pg_extern]`, because pgrx has no window function support:
  - `extension_sql!` declares the type `majorclust_result` and the `WINDOW` function, with the SQL defaults.
  - `pg_finfo_majorclust` and `majorclust` are exported by hand, and the `windowapi.h` functions are declared by hand.
  - The first call of a partition clusters all rows and stores one `Option<Row>` per row in partition memory. Later calls only read it.
  - The pgvector `vector` memory layout is read directly; there is no pgvector crate.

A change to the result fields touches `Row` and `summarize` (`cluster.rs`), the SQL type and `composite` (`lib.rs`), `tests/majorclust.sql` (compares a result as text) and the docs.

## Constraints

- PostgreSQL calls in `lib.rs` that can raise an error go inside `pg_guard_ffi_boundary`. Do not hold Rust values that need a destructor across such a call.
- Partition memory is zeroed and freed without destructors: store only plain data there.
- Results must be deterministic: integer edge weights, fixed visit order, fixed tie rules. `tests/lifecycle.sh` also requires identical clusters across a pgvector upgrade and dump/restore.
- Do not overwrite an installed `.so` in place: a session that loaded it can crash the server. `make install` removes it first.
- The pgrx version must be the same in `Cargo.toml` and in the `Dockerfile` (`PGRX_VERSION`). `.dockerignore` is an allow-list, so a new file that the image build needs must be added there.
- `majorclust_spread` (`SPEC.md` 3.2) is specified but not implemented; `docs/embedding-models.md` gives plain SQL for it.
- The documentation is written in short, plain sentences (Simplified Technical English style). Match it.
