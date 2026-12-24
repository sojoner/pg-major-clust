#!/usr/bin/env bash
# Life cycle of the extension in the runtime image: install, pgvector upgrade, dump, restore, removal.
# Uses its own container and volume, and removes both at the end.
set -euo pipefail
cd "$(dirname "$0")/.."

pg=${PG_MAJOR:-19}
old_pgvector=0.8.7
name=pg-major-clust-lifecycle

build() { docker build -q --load --target runtime --build-arg PG_MAJOR="$pg" "$@" . >/dev/null; }
psql() { docker exec -i $name psql -X -q -At -v ON_ERROR_STOP=1 -U postgres "$@"; }
start() {
    docker run -d --name $name -e POSTGRES_PASSWORD=test -v $name:/var/lib/postgresql "$1" >/dev/null
    for _ in $(seq 60); do
        docker exec $name pg_isready -q -h 127.0.0.1 -U postgres && return
        sleep 0.5
    done
    docker logs $name
    return 1
}
cleanup() {
    docker rm -f $name >/dev/null 2>&1 || true
    docker volume rm $name >/dev/null 2>&1 || true
}
same() { [ -n "$2" ] && [ "$1" = "$2" ] || { echo "FAILED: $3 changed the clusters"; exit 1; }; }

trap cleanup EXIT
cleanup
build -t pg-major-clust:pg"$pg"
build -t $name:old --build-arg PGVECTOR_IMAGE=pgvector/pgvector:$old_pgvector-pg"$pg"-trixie

start $name:old
psql -d postgres < tests/lifecycle.sql
echo "ok: dependency on pgvector, removal, reinstall"

psql -d postgres -c 'CREATE DATABASE app'
psql -d app <<'SQL'
CREATE EXTENSION pg_major_clust CASCADE;
CREATE TABLE items (id int PRIMARY KEY, embedding vector(16));
INSERT INTO items SELECT i, (SELECT array_agg(CASE WHEN d = i % 4 THEN 1 ELSE ((i * 31 + d * 17) % 13) * 0.01 END ORDER BY d)
                             FROM generate_series(1, 16) d)::vector FROM generate_series(1, 100) i;
CREATE INDEX ON items USING hnsw (embedding vector_cosine_ops);
CREATE VIEW clusters AS SELECT id, majorclust(embedding) OVER (ORDER BY id) AS m FROM items;
SQL
version="SELECT extversion FROM pg_extension WHERE extname = 'vector'"
[ "$(psql -d app -c "$version")" = $old_pgvector ]
before=$(psql -d app -c 'SELECT * FROM clusters')

docker stop $name >/dev/null && docker rm $name >/dev/null
start pg-major-clust:pg"$pg"
same "$before" "$(psql -d app -c 'SELECT * FROM clusters')" "the new pgvector library"
psql -d app -c 'ALTER EXTENSION vector UPDATE'
same "$before" "$(psql -d app -c 'SELECT * FROM clusters')" "ALTER EXTENSION vector UPDATE"
echo "ok: pgvector $old_pgvector -> $(psql -d app -c "$version") with the same data"
psql -d postgres -c 'CREATE DATABASE sqltests'
psql -d sqltests < tests/majorclust.sql >/dev/null
echo "ok: SQL tests in the runtime image"

psql -d postgres -c 'CREATE DATABASE restored'
docker exec $name pg_dump -U postgres app | psql -d restored >/dev/null
same "$before" "$(psql -d restored -c 'SELECT * FROM clusters')" "dump and restore"
echo "ok: dump and restore"

if psql -d app -c 'DROP EXTENSION pg_major_clust' 2>/dev/null; then
    echo "FAILED: the extension was removed while a view needs it"; exit 1
fi
psql -d app -c 'DROP EXTENSION pg_major_clust CASCADE' 2>/dev/null
[ "$(psql -d app -c 'SELECT count(*) FROM items')" = 100 ]
echo "ok: removal keeps the data"
echo "All life cycle tests passed on PostgreSQL $pg."
