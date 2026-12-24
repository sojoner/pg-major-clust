\echo 'Similarity distribution of all 124,750 pairs'
CREATE TEMP TABLE m AS SELECT set, spread(set) AS s FROM (SELECT DISTINCT set FROM embeddings) e;
SELECT m.set, dims, round(avg(sim)::numeric, 3) AS raw_mean, round(stddev_pop(sim)::numeric, 3) AS raw_sd,
       round(100.0 * avg((sim >= 0.3)::int), 1) AS "raw >= 0.3, %",
       round(s::numeric, 3) AS spread, round(2 * s::numeric, 3) AS "2 x spread"
FROM m, LATERAL (SELECT vector_dims(a.embedding) AS dims, 1 - (a.embedding <=> b.embedding) AS sim
                 FROM embeddings a JOIN embeddings b ON a.set = m.set AND b.set = m.set AND a.page_id < b.page_id) p
GROUP BY m.set, dims, s ORDER BY m.set;

\echo 'F-measure (clusters / outliers) for all 500 articles'
CREATE FUNCTION pg_temp.show(s score) RETURNS text LANGUAGE sql AS $$ SELECT format('%s (%s/%s)', round((s).f, 2), (s).clusters, (s).outliers) $$;
SELECT set, pg_temp.show(score(set, 0.3, 1000, true)) AS "paper: raw, 0.3, all edges",
       pg_temp.show(score(set, 0.3, 30, true)) AS "raw, 0.3, 30 neighbours",
       pg_temp.show(score(set, 0.18)) AS "default 0.18", pg_temp.show(score(set, 2 * s)) AS "2 x spread"
FROM m ORDER BY set;

\echo 'Default against 2 x spread: mean and SD of F for 20 random selections of 300 articles'
SELECT setseed(0.5) \g /dev/null
CREATE TEMP TABLE pick AS SELECT run, page_id FROM generate_series(1, 20) run,
    LATERAL (SELECT page_id FROM articles WHERE run IS NOT NULL ORDER BY random() LIMIT 300) a;
SELECT set, round(avg(d), 3) AS "default F", round(stddev_samp(d), 3) AS sd, round(avg(r), 3) AS "2 x spread F", round(stddev_samp(r), 3) AS sd,
       count(*) FILTER (WHERE r > d) AS "2 x spread better", count(*) FILTER (WHERE r < d) AS "default better"
FROM (SELECT m.set, run, (score(array_agg(page_id ORDER BY page_id), array_agg(embedding ORDER BY page_id), 0.18)).f AS d,
             (score(array_agg(page_id ORDER BY page_id), array_agg(embedding ORDER BY page_id), 2 * s)).f AS r
      FROM pick JOIN embeddings USING (page_id) JOIN m USING (set) GROUP BY m.set, run, s) t
GROUP BY set ORDER BY set;

\echo 'The spread depends on the sample: number of topics in the sample'
SELECT set, round(avg(s) FILTER (WHERE topics = 1), 3) AS "1 topic", round(avg(s) FILTER (WHERE topics = 2), 3) AS "2 topics",
       round(avg(s) FILTER (WHERE topics = 5), 3) AS "5 topics", round(avg(s) FILTER (WHERE topics = 10), 3) AS "10 topics"
FROM (SELECT set, topics, spread(array_agg(embedding))::numeric AS s
      FROM (VALUES (1), (2), (5), (10)) n(topics), generate_series(0, 9) first, embeddings JOIN
           (SELECT page_id, dense_rank() OVER (ORDER BY label) - 1 AS topic FROM articles) a USING (page_id)
      WHERE (topic - first + 10) % 10 < topics AND set IN ('qwen3', 'gemma', 'nomic', 'mxbai', 'minilm', 'granite')
      GROUP BY set, topics, first) t
GROUP BY set ORDER BY set;
