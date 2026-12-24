CREATE TEMP TABLE m AS SELECT set, spread(set) AS s FROM (SELECT DISTINCT set FROM embeddings
    WHERE set IN ('qwen3', 'gemma', 'nomic', 'mxbai', 'minilm', 'granite')) e;
CREATE TEMP TABLE r AS
SELECT set, 'threshold' AS kind, t, score(set, t) AS x FROM m, unnest('{0.05,0.10,0.15,0.18,0.20,0.25,0.30,0.35,0.40,0.50}'::float8[]) t
UNION ALL
SELECT set, 'spread', z, score(set, z * s) FROM m, unnest('{0.5,1,1.5,2,2.5,3,3.5,4}'::float8[]) z
UNION ALL
SELECT set, 'all edges', z, score(set, z * s, 1000) FROM m, unnest('{0.5,1,1.5,2,2.5,3,3.5,4}'::float8[]) z;

\echo 'F-measure (clusters / outliers) by threshold'
SELECT t, max(v) FILTER (WHERE set = 'qwen3') AS qwen3, max(v) FILTER (WHERE set = 'gemma') AS gemma, max(v) FILTER (WHERE set = 'nomic') AS nomic,
       max(v) FILTER (WHERE set = 'mxbai') AS mxbai, max(v) FILTER (WHERE set = 'minilm') AS minilm, max(v) FILTER (WHERE set = 'granite') AS granite
FROM (SELECT *, format('%s (%s/%s)', round((x).f, 2), (x).clusters, (x).outliers) AS v FROM r) r WHERE kind = 'threshold' GROUP BY t ORDER BY t;

\echo 'F-measure (clusters / outliers) by multiple of the spread'
SELECT t AS "x spread", max(v) FILTER (WHERE set = 'qwen3') AS qwen3, max(v) FILTER (WHERE set = 'gemma') AS gemma, max(v) FILTER (WHERE set = 'nomic') AS nomic,
       max(v) FILTER (WHERE set = 'mxbai') AS mxbai, max(v) FILTER (WHERE set = 'minilm') AS minilm, max(v) FILTER (WHERE set = 'granite') AS granite,
       round(avg((x).f), 3) AS mean_f, round(min((x).f), 2) AS worst_f
FROM (SELECT *, format('%s (%s/%s)', round((x).f, 2), (x).clusters, (x).outliers) AS v FROM r) r WHERE kind = 'spread' GROUP BY t ORDER BY t;
\echo 'F-measure (clusters / outliers) by multiple of the spread, without the neighbour limit'
SELECT t AS "x spread", max(v) FILTER (WHERE set = 'qwen3') AS qwen3, max(v) FILTER (WHERE set = 'gemma') AS gemma, max(v) FILTER (WHERE set = 'nomic') AS nomic,
       max(v) FILTER (WHERE set = 'mxbai') AS mxbai, max(v) FILTER (WHERE set = 'minilm') AS minilm, max(v) FILTER (WHERE set = 'granite') AS granite,
       round(avg((x).f), 3) AS mean_f, round(min((x).f), 2) AS worst_f
FROM (SELECT *, format('%s (%s/%s)', round((x).f, 2), (x).clusters, (x).outliers) AS v FROM r) r WHERE kind = 'all edges' GROUP BY t ORDER BY t;
\echo 'All six models by fixed threshold'
SELECT t AS threshold, round(avg((x).f), 3) AS mean_f, round(min((x).f), 2) AS worst_f FROM r WHERE kind = 'threshold' GROUP BY t ORDER BY t;
