# Install pg_major_clust

This guide covers the installation, the upgrade and the removal of the extension.
See [usage.md](usage.md) for queries and [how-it-works.md](how-it-works.md) for the algorithm.

- [Requirements](#requirements)
- [Step 1: put the files on the server](#step-1-put-the-files-on-the-server)
- [Step 2: create the extension](#step-2-create-the-extension)
- [Step 3: check the installation](#step-3-check-the-installation)
- [Life cycle](#life-cycle)
- [Troubleshooting](#troubleshooting)

## Requirements

| Requirement | Notes |
|---|---|
| PostgreSQL 18 or 19 | A library works only with the major version that it was compiled for. |
| pgvector | The tests use 0.8.7 and 1.0.0. |
| A superuser | Only for `CREATE EXTENSION`. All users can call the function. |

The extension uses the type `vector` of pgvector. Its control file contains `requires = 'vector'`, so PostgreSQL enforces this dependency:

- You cannot create `pg_major_clust` in a database without pgvector.
- You cannot remove pgvector while `pg_major_clust` needs it.

You do not have to change `shared_preload_libraries` or restart the server. PostgreSQL loads the library at the first call.

## Step 1: put the files on the server

The extension has three files:

| File | Directory |
|---|---|
| `pg_major_clust.so` | `pg_config --pkglibdir` |
| `pg_major_clust.control`, `pg_major_clust--0.0.4.sql` | `extension` below `pg_config --sharedir` |

Select one of these three ways.

### Option A: use the Docker image

The image contains PostgreSQL, pgvector and `pg_major_clust`. It is based on the official `pgvector/pgvector` image.

```bash
make image                  # builds pg-major-clust:pg19
make image PG_MAJOR=18      # builds pg-major-clust:pg18

docker run -d --name mydb -e POSTGRES_PASSWORD=change-me \
    -v mydb:/var/lib/postgresql -p 127.0.0.1:5432:5432 pg-major-clust:pg19
```

Mount the volume at `/var/lib/postgresql`. PostgreSQL 18 and later images keep the data in a subdirectory for each major version.

### Option B: add the files to your own image

Use this if you already have an image with PostgreSQL and pgvector. Build `pg-major-clust:pg19` first (option A), then copy the files from it:

```dockerfile
FROM pgvector/pgvector:pg19-trixie
COPY --from=pg-major-clust:pg19 /usr/lib/postgresql/19/lib/pg_major_clust.so /usr/lib/postgresql/19/lib/
COPY --from=pg-major-clust:pg19 /usr/share/postgresql/19/extension/pg_major_clust* /usr/share/postgresql/19/extension/
```

Your image must have the same PostgreSQL major version, the same CPU architecture and Debian 13 (trixie) or a system with an equal or newer glibc. The paths are those of the Debian packages. An Alpine image does not work, because it uses musl instead of glibc.

Docker must find the image `pg-major-clust:pg19`. If the active `buildx` builder uses the `docker-container` driver, it does not see local images. Then build with `docker build --builder default`.

### Option C: compile from source

This is for Debian or Ubuntu with the PostgreSQL packages from [apt.postgresql.org](https://wiki.postgresql.org/wiki/Apt). The [Dockerfile](../Dockerfile) does the same steps on Debian 13.

You need Rust 1.99.1 or later ([rustup.rs](https://rustup.rs)). Then:

```bash
sudo apt-get install ca-certificates build-essential pkg-config clang libclang-dev libicu-dev \
    postgresql-server-dev-19 postgresql-19-pgvector

cargo install --locked cargo-pgrx --version 0.20.1      # must equal the pgrx version in Cargo.toml
cargo pgrx init --pg19 /usr/lib/postgresql/19/bin/pg_config

# in the directory of this project:
cargo pgrx install --release --sudo --pg-config /usr/lib/postgresql/19/bin/pg_config
```

For PostgreSQL 18, replace each `19` with `18`. `cargo pgrx` selects the correct feature from `pg_config`.

If a server already uses the extension, read [Replace the library](#replace-the-library) first.

## Step 2: create the extension

Do this one time in each database, as a superuser.

If pgvector is already in the database:

```sql
CREATE EXTENSION pg_major_clust;
```

If it is not, this statement fails:

```text
ERROR:  required extension "vector" is not installed
HINT:  Use CREATE EXTENSION ... CASCADE to install required extensions too.
```

`CASCADE` creates both extensions. The pgvector files must be on the server.

```sql
CREATE EXTENSION pg_major_clust CASCADE;
-- NOTICE:  installing required extension "vector"
```

### Schemas

pgvector and `pg_major_clust` can be in different schemas. pgvector does not have to be in the `search_path`.

```sql
CREATE SCHEMA ext;
CREATE EXTENSION vector SCHEMA ext;
CREATE EXTENSION pg_major_clust SCHEMA ext;
```

Then call `ext.majorclust(...)`, or add `ext` to the `search_path`.

## Step 3: check the installation

```sql
SELECT name, default_version, installed_version
FROM pg_available_extensions
WHERE name IN ('vector', 'pg_major_clust');
```

```text
      name      | default_version | installed_version
----------------+-----------------+-------------------
 pg_major_clust | 0.0.4           | 0.0.4
 vector         | 1.0.0           | 1.0.0
```

An empty `installed_version` means that the files are there, but `CREATE EXTENSION` is missing. No row means that the files are missing.

Then cluster four vectors. Two of them point along the first axis, two along the third:

```sql
SELECT id, (majorclust(e) OVER (ORDER BY id)).cluster_id
FROM (VALUES (1, '[1,0,0]'::vector), (2, '[0.9,0.1,0]'), (3, '[0,0,1]'), (4, '[0,0.1,0.9]')) t(id, e);
```

```text
 id | cluster_id
----+------------
  1 |          1
  2 |          1
  3 |          2
  4 |          2
```

## Life cycle

```mermaid
stateDiagram-v2
    state "Files on the server" as files
    state "Active in the database" as active
    state "New library file" as newlib
    state "Copy in another database" as copy

    [*] --> files: Docker image, COPY or cargo pgrx
    files --> active: CREATE EXTENSION (needs pgvector)
    active --> active: ALTER EXTENSION vector UPDATE
    active --> newlib: replace pg_major_clust.so
    newlib --> active: new sessions load it
    active --> copy: pg_dump and restore
    active --> files: DROP EXTENSION
    files --> [*]: delete the files
```

`make lifecycle` tests this in a separate container: creation, a pgvector upgrade, dump and restore, and removal. `make lifecycle PG_MAJOR=18` does the same on PostgreSQL 18.

The extension stores no data. Your vectors stay in your tables in each of these steps.

### Replace the library

**Do not overwrite the library file while the server uses it.** A session that loaded the file can crash, and then PostgreSQL restarts all sessions. `cp` and `cargo pgrx install` overwrite the file in place.

Make a new file instead. Sessions that loaded the old library keep it until they disconnect.

```bash
lib=$(pg_config --pkglibdir)

# if you have a new .so file:
sudo cp pg_major_clust.so "$lib/pg_major_clust.so.new"
sudo mv "$lib/pg_major_clust.so.new" "$lib/pg_major_clust.so"

# if you compile from source, remove the old file first:
sudo rm -f "$lib/pg_major_clust.so"
cargo pgrx install --release --sudo --pg-config "$(which pg_config)"
```

Then reconnect. Also restart your connection pool, because its sessions keep the old library.

With Docker, start a new container from the new image with the same volume.

### Upgrade pg_major_clust

There is no upgrade script between alpha versions. Versions 0.0.2 and 0.0.3 change the parameters of `majorclust`, so create the extension again in each database:

```sql
DROP EXTENSION pg_major_clust;
CREATE EXTENSION pg_major_clust;
```

This does not change your tables or vectors. If a view or a function uses `majorclust`, drop it first and create it again.

Until you do this, `majorclust` of an old database stops with an error that says the same.

### Upgrade pgvector

Install the new pgvector files, then update it in each database:

```sql
ALTER EXTENSION vector UPDATE;
```

You do not have to compile or create `pg_major_clust` again. The life cycle test starts with pgvector 0.8.7 and moves the same data to 1.0.0. It gets the same clusters after the library change and after `ALTER EXTENSION`.

### Back up and restore

`pg_dump` writes the `CREATE EXTENSION` statements into the dump. The target server needs the files of both extensions.

```bash
pg_dump mydb > mydb.sql
createdb restored
psql -v ON_ERROR_STOP=1 -d restored -f mydb.sql
```

The life cycle test restores a database with a view that calls `majorclust`. The view gives the same clusters.

### Remove the extension

```sql
DROP EXTENSION pg_major_clust;
```

If a view or a function uses `majorclust`, PostgreSQL refuses this. `DROP EXTENSION pg_major_clust CASCADE` also removes those views. It does not remove your tables or vectors.

To remove the files too, delete the three files from [step 1](#step-1-put-the-files-on-the-server). Drop the extension in all databases first.

## Troubleshooting

| Message | Reason and solution |
|---|---|
| `required extension "vector" is not installed` | pgvector is not in this database. Use `CREATE EXTENSION pg_major_clust CASCADE`. |
| `extension "pg_major_clust" is not available` | The files are not on the server, or they are in the directories of another PostgreSQL version. Compare them with `pg_config --pkglibdir` and `pg_config --sharedir`. |
| `permission denied to create extension` | You are not a superuser. Ask an administrator to create the extension. After that, you can use it. |
| `cannot drop extension vector because other objects depend on it` | Remove `pg_major_clust` first. |
| `function majorclust(ext.vector) does not exist` | The schema of the extension is not in the `search_path`. The `DETAIL` line says the same. Write `ext.majorclust(...)`, or change the `search_path`. |
| `unrecognized configuration parameter "majorclust.max_rows"` | `SHOW` does not know the setting until this session calls `majorclust` for the first time. `SET majorclust.max_rows = ...` works at any time. |
| `the partition has … rows, but majorclust.max_rows is 10000` | The selection is too large. See [the LIMIT mistake](usage.md#put-limit-in-the-inner-query). |
