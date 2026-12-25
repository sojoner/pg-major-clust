# The irdb database image (BM25, pgvector, AGE) with pg_major_clust. Build the second image first:
#   make image PG_MAJOR=18
#   docker build -t irdb-majorclust -f examples/irdb.Dockerfile examples
FROM sojoner/database:0.1.3
COPY --from=pg-major-clust:pg18 /usr/lib/postgresql/18/lib/pg_major_clust.so /usr/lib/postgresql/18/lib/
COPY --from=pg-major-clust:pg18 /usr/share/postgresql/18/extension/pg_major_clust* /usr/share/postgresql/18/extension/
