CREATE EXTENSION pg_major_clust CASCADE;

CREATE TABLE articles (page_id bigint PRIMARY KEY, label text NOT NULL, title text NOT NULL, body text NOT NULL);
-- One row for each article and embedding variant. The dimensions differ, so the column has no fixed size.
CREATE TABLE embeddings (set text, page_id bigint REFERENCES articles, embedding vector NOT NULL, PRIMARY KEY (set, page_id));

-- Spread: the standard deviation of the pair similarities after centring (docs/embedding-models.md).
CREATE FUNCTION spread(v vector[]) RETURNS float8 LANGUAGE sql STABLE AS $$
    WITH s AS (SELECT l2_normalize(e) AS e FROM unnest(v) e),
         c AS (SELECT row_number() OVER () AS i, l2_normalize(e - (SELECT avg(e) FROM s)) AS e FROM s)
    SELECT stddev_pop(-(a.e <#> b.e)) FROM c a JOIN c b ON a.i < b.i
$$;
CREATE FUNCTION spread(name text) RETURNS float8 LANGUAGE sql STABLE AS $$
    SELECT spread(array_agg(embedding)) FROM embeddings WHERE set = name
$$;

-- Clusters the articles `ids` with the vectors `v` and compares the clusters with the topics.
-- `raw` gives the paper's graph: majorclust() subtracts the mean of the selection. If the
-- selection also contains the opposite of each vector, the mean is zero and the similarity
-- between the original vectors stays the raw cosine. The opposite rows are not counted.
CREATE TYPE score AS (f numeric, clusters int, outliers int, largest int);
CREATE FUNCTION score(ids bigint[], v vector[], threshold float8, max_neighbors int DEFAULT 30, raw boolean DEFAULT false)
RETURNS score LANGUAGE sql STABLE AS $$
    WITH input AS (
        SELECT id, e, 1 AS side FROM unnest(ids, v) t(id, e)
        UNION ALL
        SELECT id, e * array_fill(-1, ARRAY[vector_dims(e)])::vector, 2 FROM unnest(ids, v) t(id, e) WHERE raw
    ), clustered AS (
        SELECT id, side, (majorclust(e, threshold, max_neighbors) OVER (ORDER BY side, id)).cluster_id AS cluster FROM input
    ), c AS (
        SELECT label, cluster, count(*) OVER (PARTITION BY cluster) AS cluster_size, count(*) OVER (PARTITION BY label) AS topic_size
        FROM clustered JOIN articles ON page_id = id WHERE side = 1
    ), best AS (  -- the best F of each topic over all clusters
        SELECT label, topic_size, max(f) AS f
        FROM (SELECT label, topic_size, 2.0 * count(*) / (topic_size + cluster_size) AS f
              FROM c GROUP BY label, topic_size, cluster, cluster_size) t
        GROUP BY 1, 2
    )
    SELECT (SELECT sum(f * topic_size) / sum(topic_size) FROM best),
           (SELECT count(DISTINCT cluster)::int FROM c),
           (SELECT count(*)::int FROM c WHERE cluster_size = 1),
           (SELECT max(cluster_size)::int FROM c)
$$;
CREATE FUNCTION score(name text, threshold float8, max_neighbors int DEFAULT 30, raw boolean DEFAULT false)
RETURNS score LANGUAGE sql STABLE AS $$
    SELECT score(array_agg(page_id ORDER BY page_id), array_agg(embedding ORDER BY page_id), threshold, max_neighbors, raw)
    FROM embeddings WHERE set = name
$$;
