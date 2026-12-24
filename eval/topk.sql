\echo 'Search results: mean over 50 queries (every 10th article). Exact nearest neighbours of the query.'
\echo 'F-measure, clusters, and share of the largest cluster'
CREATE TEMP TABLE hits AS
SELECT q.set, k, q.page_id AS query, array_agg(h.page_id ORDER BY h.page_id) AS ids, array_agg(h.embedding ORDER BY h.page_id) AS v
FROM (SELECT *, row_number() OVER (PARTITION BY set ORDER BY page_id) AS n FROM embeddings WHERE set !~ '\+') q, (VALUES (100), (200)) top(k),
     LATERAL (SELECT page_id, embedding FROM embeddings e WHERE e.set = q.set ORDER BY e.embedding <=> q.embedding LIMIT k) h
WHERE n % 10 = 0 GROUP BY 1, 2, 3;
CREATE TEMP TABLE m AS SELECT set, spread(set) AS s FROM (SELECT DISTINCT set FROM hits) h;
SELECT k, set, max(v) FILTER (WHERE method = 1) AS "paper: raw, 0.3, all edges", max(v) FILTER (WHERE method = 2) AS "raw, 0.3, 30 neighbours",
       max(v) FILTER (WHERE method = 3) AS "0.18, all edges", max(v) FILTER (WHERE method = 4) AS "default: 0.18, 30 neighbours", max(v) FILTER (WHERE method = 5) AS "2 x spread"
FROM (SELECT k, set, method, format('%s, %s, %s%%', round(avg((x).f), 2), round(avg((x).clusters), 1), round(100 * avg((x).largest::numeric / k))) AS v
      FROM (SELECT k, set, method, CASE method WHEN 1 THEN score(ids, v, 0.3, 1000, true) WHEN 2 THEN score(ids, v, 0.3, 30, true)
                   WHEN 3 THEN score(ids, v, 0.18, 1000) WHEN 4 THEN score(ids, v, 0.18) ELSE score(ids, v, 2 * s) END AS x
            FROM hits JOIN m USING (set), generate_series(1, 5) method) t GROUP BY 1, 2, 3) t
GROUP BY k, set ORDER BY k, set;
