-- "make sample" runs this. The clusters must agree with the known topics of the articles.
CREATE TEMP TABLE c AS SELECT page_id, label, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM articles;

-- F-measure: the best F of each topic over all clusters, weighted with the size of the topic.
CREATE TEMP TABLE f AS
WITH pairs AS (
    SELECT label, (m).cluster_id, count(*) AS common, (m).cluster_size FROM c GROUP BY 1, 2, 4
), topics AS (
    SELECT label, count(*) AS size FROM c GROUP BY 1
)
SELECT sum(best * size) / sum(size) AS f
FROM (SELECT label, size, max(2.0 * common / (size + cluster_size)) AS best
      FROM pairs JOIN topics USING (label) GROUP BY 1, 2) t;

SELECT (SELECT round(f, 2) FROM f) AS f_measure, max((m).cluster_id) AS clusters,
       count(*) FILTER (WHERE (m).cluster_size = 1) AS outliers FROM c;
SELECT (m).cluster_id, (m).cluster_size, mode() WITHIN GROUP (ORDER BY label) AS main_topic,
       round(100.0 * max(n) / (m).cluster_size) AS "topic_%", (array_agg(title ORDER BY (m).attraction DESC))[1:3] AS representatives
FROM (SELECT *, count(*) OVER (PARTITION BY (m).cluster_id, label) AS n FROM c) c JOIN articles USING (page_id, label)
GROUP BY 1, 2 ORDER BY 1 LIMIT 15;

DO $$ BEGIN
    ASSERT (SELECT f >= 0.8 FROM f), 'the F-measure is below 0.8';
END $$;
