CREATE FUNCTION pg_temp.show(s score) RETURNS text LANGUAGE sql AS $$ SELECT format('%s (%s/%s)', round((s).f, 2), (s).clusters, (s).outliers) $$;

\echo 'Shortened vectors: the first d dimensions, normalized again'
WITH v AS (
    SELECT set, d, array_agg(page_id ORDER BY page_id) AS ids, array_agg(l2_normalize(subvector(embedding, 1, d)) ORDER BY page_id) AS v
    FROM embeddings, unnest('{1024,768,512,256,128,64}'::int[]) d WHERE set IN ('qwen3', 'gemma', 'nomic', 'mxbai') AND d <= vector_dims(embedding) GROUP BY 1, 2
)
SELECT set, d AS dims, round(spread(v)::numeric, 3) AS spread, pg_temp.show(score(ids, v, 0.18)) AS "default 0.18",
       pg_temp.show(score(ids, v, spread(v))) AS "1 x spread", pg_temp.show(score(ids, v, 1.5 * spread(v))) AS "1.5 x spread", pg_temp.show(score(ids, v, 2 * spread(v))) AS "2 x spread"
FROM v ORDER BY set, d DESC;

\echo 'Text before the input'
SELECT set, round(spread(set)::numeric, 3) AS spread, pg_temp.show(score(set, 0.18)) AS "default 0.18",
       pg_temp.show(score(set, spread(set))) AS "1 x spread", pg_temp.show(score(set, 1.5 * spread(set))) AS "1.5 x spread", pg_temp.show(score(set, 2 * spread(set))) AS "2 x spread"
FROM (SELECT DISTINCT set FROM embeddings) e WHERE set ~ '^(qwen3|gemma|nomic)' ORDER BY set;

\echo 'Two formats or two models in one column: articles alternate between set a and set b.'
\echo 'mixed_clusters: clusters with 3 rows or more that contain rows from both halves'
WITH v AS (
    SELECT a, b, array_agg(page_id ORDER BY page_id) AS ids, array_agg(embedding ORDER BY page_id) AS v
    FROM (VALUES ('nomic+clustering', 'nomic+clustering'), ('nomic+clustering', 'nomic+document'), ('gemma+clustering', 'gemma+clustering'),
                 ('gemma+clustering', 'gemma+document'), ('qwen3', 'qwen3'), ('qwen3', 'qwen3+instruct'), ('qwen3', 'mxbai')) p(a, b)
    JOIN (SELECT page_id, row_number() OVER (ORDER BY md5(page_id::text)) % 2 AS half FROM articles) h ON true
    JOIN embeddings USING (page_id) WHERE set = CASE half WHEN 0 THEN a ELSE b END GROUP BY 1, 2
)
SELECT a, b, pg_temp.show(score(ids, v, 0.18)) AS "default 0.18", (
    SELECT format('%s of %s', count(*) FILTER (WHERE halves = 2), count(*)) FROM (
        SELECT count(DISTINCT half) AS halves FROM (
            SELECT (majorclust(e) OVER (ORDER BY id)).cluster_id AS c, half FROM unnest(ids, v) t(id, e)
            JOIN (SELECT page_id, row_number() OVER (ORDER BY md5(page_id::text)) % 2 AS half FROM articles) h ON page_id = id) x
        GROUP BY c HAVING count(*) >= 3) y) AS mixed_clusters
FROM v ORDER BY a, b;

\echo 'max_neighbors, threshold 0.18'
SELECT set, pg_temp.show(score(set, 0.18, 5)) AS "5", pg_temp.show(score(set, 0.18, 10)) AS "10", pg_temp.show(score(set, 0.18, 20)) AS "20",
       pg_temp.show(score(set, 0.18, 30)) AS "30", pg_temp.show(score(set, 0.18, 50)) AS "50", pg_temp.show(score(set, 0.18, 100)) AS "100", pg_temp.show(score(set, 0.18, 1000)) AS "1000"
FROM (SELECT DISTINCT set FROM embeddings) e WHERE set !~ '\+' ORDER BY set;
