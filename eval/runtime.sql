-- Synthetic vectors: 50 random centres plus noise. They measure run time only, not quality.
SELECT setseed(0.1) \g /dev/null
CREATE TEMP TABLE synthetic AS
WITH centre AS (
    SELECT c, (SELECT array_agg(random_normal()) FROM generate_series(1, 1024) WHERE c IS NOT NULL)::vector(1024) AS v FROM generate_series(0, 49) c
)
SELECT i AS id, (l2_normalize(centre.v + (SELECT array_agg(random_normal(0, 1.5)) FROM generate_series(1, 1024) WHERE i IS NOT NULL)::vector(1024)))::vector(1024) AS embedding
FROM generate_series(1, 10000) i JOIN centre ON c = i % 50;
SET max_parallel_workers_per_gather = 0;

CREATE FUNCTION pg_temp.ms(n int, dims int, OUT read_ms numeric, OUT total_ms numeric) LANGUAGE plpgsql AS $$
DECLARE start timestamptz; best_read numeric; best_total numeric;
BEGIN
    FOR i IN 1..CASE WHEN n > 2000 THEN 2 ELSE 5 END LOOP
        start := clock_timestamp();
        PERFORM count(vector_dims(e)) FROM (SELECT l2_normalize(subvector(embedding, 1, dims)) AS e FROM synthetic WHERE id <= n) s;
        best_read := least(best_read, 1000 * extract(epoch FROM clock_timestamp() - start));
        start := clock_timestamp();
        PERFORM count(m) FROM (SELECT majorclust(e) OVER () AS m FROM (SELECT l2_normalize(subvector(embedding, 1, dims)) AS e FROM synthetic WHERE id <= n) s) c;
        best_total := least(best_total, 1000 * extract(epoch FROM clock_timestamp() - start));
    END LOOP;
    read_ms := round(best_read, 1); total_ms := round(best_total, 1);
END $$;
\echo 'Best time in ms. read_ms: the same rows without majorclust()'
SELECT n AS rows, dims, r.* FROM unnest('{200,500,1000,2000,5000,10000}'::int[]) n, unnest('{1024,256}'::int[]) dims, pg_temp.ms(n, dims) r ORDER BY dims DESC, n;

\echo 'Search with an HNSW index, then clustering'
CREATE INDEX ON synthetic USING hnsw (embedding vector_cosine_ops);
ANALYZE synthetic;
SET enable_seqscan = off;  -- 10,000 rows are few, so the planner can select a sequential scan
PREPARE search AS SELECT count(m) AS rows, count(DISTINCT (m).cluster_id) AS clusters FROM (
    SELECT majorclust(embedding) OVER () AS m
    FROM (SELECT embedding FROM synthetic ORDER BY embedding <=> (SELECT avg(embedding) FROM synthetic WHERE id <= 5) LIMIT 200) h) c;
SHOW hnsw.ef_search;
SHOW hnsw.iterative_scan;
EXECUTE search;
SET hnsw.iterative_scan = off;
\echo 'The same with hnsw.iterative_scan = off:'
EXECUTE search;
RESET hnsw.iterative_scan;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, BUFFERS OFF) EXECUTE search;
