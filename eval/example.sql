\echo 'The clusters of set qwen3 with the default settings, and the articles with the highest attraction'
WITH c AS (
    SELECT page_id, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM embeddings WHERE set = 'qwen3'
), n AS (
    SELECT (m).cluster_id AS id, (m).cluster_size AS size, (m).attraction, title, label, count(*) OVER (PARTITION BY (m).cluster_id, label) AS same
    FROM c JOIN articles USING (page_id)
)
SELECT id, size, mode() WITHIN GROUP (ORDER BY label) AS main_topic, round(100.0 * max(same) / size) AS "topic, %",
       array_to_string((array_agg(title ORDER BY attraction DESC))[1:3], '; ') AS representatives
FROM n GROUP BY id, size ORDER BY id;
