CREATE EXTENSION IF NOT EXISTS pg_major_clust CASCADE;
CREATE TEMP TABLE docs (kind text, draw int, id int, topic text, two_spread float8, embedding vector);
\copy docs FROM 'eval/reuters/data/docs.tsv'

CREATE TEMP TABLE result AS
SELECT kind, setting, draw, topic, (m).*
FROM (VALUES ('default (0.18, 30)', 0.18, 30), ('2 x spread, 30', NULL, 30),
             ('0.10, 100', 0.10, 100), ('0.18, 100', 0.18, 100), ('0.22, 100', 0.22, 100), ('0.30, 30', 0.30, 30)
     ) s(setting, limit_t, neighbors),
     LATERAL (SELECT kind, draw, topic,
                     majorclust(embedding, coalesce(limit_t, two_spread), neighbors) OVER (PARTITION BY kind, draw ORDER BY id) AS m
              FROM docs) c;

-- can_improve: rows that another cluster attracts more than their own. It must be 0.
WITH pairs AS (
    SELECT kind, setting, draw, topic, cluster_id, 2.0 * count(*) / (100 + cluster_size) AS f
    FROM result GROUP BY 1, 2, 3, 4, 5, cluster_size
), draws AS (
    SELECT kind, setting, draw, avg(best) AS f
    FROM (SELECT kind, setting, draw, topic, max(f) AS best FROM pairs GROUP BY 1, 2, 3, 4) t GROUP BY 1, 2, 3
), counts AS (
    SELECT kind, setting, draw, max(cluster_id) AS clusters, count(*) FILTER (WHERE cluster_size = 1) AS outliers,
           count(*) FILTER (WHERE next_attraction > attraction + 1e-9) AS can_improve
    FROM result GROUP BY 1, 2, 3
)
SELECT kind, setting, round(avg(f), 2) AS mean_f, round(min(f), 2) AS min, round(max(f), 2) AS max,
       round(avg(clusters)) AS clusters, round(avg(outliers)) AS outliers, sum(can_improve) AS can_improve
FROM draws JOIN counts USING (kind, setting, draw) GROUP BY 1, 2 ORDER BY 1, 3 DESC;
SELECT kind, round(avg(two_spread)::numeric, 3) AS two_spread FROM docs GROUP BY 1;

-- The influence of the row order: 20 random orders of the first draw.
WITH runs AS (
    SELECT seed, topic, (m).cluster_id, (m).cluster_size
    FROM generate_series(1, 20) seed,
         LATERAL (SELECT topic, majorclust(embedding) OVER (ORDER BY md5(id::text || seed)) AS m
                  FROM docs WHERE kind = 'embedding' AND draw = 0) c
), pairs AS (
    SELECT seed, topic, 2.0 * count(*) / (100 + cluster_size) AS f FROM runs GROUP BY 1, 2, cluster_id, cluster_size
), f AS (
    SELECT seed, avg(best) AS f FROM (SELECT seed, topic, max(f) AS best FROM pairs GROUP BY 1, 2) t GROUP BY 1
)
SELECT round(avg(f), 2) AS mean_f, round(min(f), 2) AS min, round(max(f), 2) AS max FROM f;

-- Which change matters? Raw cosine through the extension: with the opposite of each vector, the mean is zero.
WITH input AS (
    SELECT draw, topic, id, l2_normalize(embedding) AS e FROM docs WHERE kind = 'embedding'
    UNION ALL
    SELECT draw, NULL, -id, l2_normalize(embedding) * array_fill(-1, ARRAY[vector_dims(embedding)])::vector
    FROM docs WHERE kind = 'embedding'
), runs AS (
    SELECT limit_t, neighbors, draw, topic, (m).cluster_id
    FROM (VALUES (0.18, 30), (0.3, 30), (0.3, 1000)) s(limit_t, neighbors),
         LATERAL (SELECT draw, topic, majorclust(e, limit_t, neighbors) OVER (PARTITION BY draw ORDER BY id) AS m FROM input) c
), sizes AS (
    SELECT limit_t, neighbors, draw, cluster_id, count(*) AS size FROM runs WHERE topic IS NOT NULL GROUP BY 1, 2, 3, 4
), best AS (
    SELECT limit_t, neighbors, draw, topic, max(2.0 * common / (100 + size)) AS f
    FROM (SELECT limit_t, neighbors, draw, topic, cluster_id, count(*) AS common FROM runs WHERE topic IS NOT NULL GROUP BY 1, 2, 3, 4, 5) p
    JOIN sizes USING (limit_t, neighbors, draw, cluster_id) GROUP BY 1, 2, 3, 4
)
SELECT 'raw cosine' AS similarity, limit_t, neighbors, round(avg(f), 2) AS mean_f,
       (SELECT round(count(*) / 5.0) FROM sizes s WHERE (s.limit_t, s.neighbors) = (best.limit_t, best.neighbors)) AS clusters
FROM best GROUP BY 1, 2, 3 ORDER BY 2, 3;
