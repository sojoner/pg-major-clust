-- Run in a database where pgvector is available. Each failed check stops the script:
--   psql -v ON_ERROR_STOP=1 -f tests/majorclust.sql
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_major_clust;

-- 60 rows near axis 1, 40 near axis 2. Row 101 is NULL and row 102 is zero.
-- max_neighbors => 100 keeps all edges, so each group stays one cluster.
CREATE TEMP TABLE items AS
SELECT i AS id, i <= 60 AS first_group,
       (SELECT array_agg(CASE WHEN d = CASE WHEN i <= 60 THEN 1 ELSE 2 END THEN 1
                              ELSE ((i * 31 + d * 17) % 13) * 0.01 END ORDER BY d)
        FROM generate_series(1, 16) d)::vector(16) AS embedding
FROM generate_series(1, 100) i;
INSERT INTO items VALUES (101, true, NULL), (102, true, array_fill(0, ARRAY[16])::vector);
CREATE TEMP TABLE result AS
SELECT id, first_group, majorclust(embedding, max_neighbors => 100) OVER (ORDER BY id) AS m FROM items;

CREATE FUNCTION pg_temp.fails(query text, message text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE query;
    EXCEPTION WHEN OTHERS THEN
        ASSERT SQLERRM LIKE message, 'wrong error: ' || SQLERRM;
        RETURN;
    END;
    RAISE EXCEPTION 'no error from: %', query;
END $$;

DO $$ BEGIN
    ASSERT (SELECT bool_and((m).cluster_id = 1 AND (m).cluster_size = 60 AND (m).degree = 59) FROM result WHERE id <= 60), 'group 1';
    ASSERT (SELECT bool_and((m).cluster_id = 2 AND (m).cluster_size = 40 AND (m).degree = 39) FROM result WHERE id BETWEEN 61 AND 100), 'group 2';
    ASSERT (SELECT bool_and((m).attraction > 0 AND (m).share = 1 AND (m).next_cluster_id IS NULL) FROM result WHERE id <= 100), 'statistics';
    ASSERT (SELECT m IS NULL FROM result WHERE id = 101), 'NULL embedding';
    ASSERT (SELECT m::text = '(3,1,0,0,,,)' FROM result WHERE id = 102), 'zero vector';

    ASSERT NOT EXISTS (
        SELECT FROM generate_series(1, 10) run, LATERAL (
            SELECT id, majorclust(embedding, max_neighbors => 100) OVER (ORDER BY id) AS m FROM items WHERE run > 0
        ) again JOIN result USING (id) WHERE again.m::text IS DISTINCT FROM result.m::text), 'repeatable';

    ASSERT NOT EXISTS (
        (SELECT id, majorclust(embedding) OVER (PARTITION BY id % 2 ORDER BY id) FROM items)
        EXCEPT
        (SELECT id, majorclust(embedding) OVER (ORDER BY id) FROM items WHERE id % 2 = 0
         UNION ALL
         SELECT id, majorclust(embedding) OVER (ORDER BY id) FROM items WHERE id % 2 = 1)), 'PARTITION BY';

    ASSERT (SELECT count(*) = 0 FROM (SELECT majorclust(embedding) OVER () FROM items WHERE false) e), 'no rows';
    ASSERT (SELECT (majorclust(embedding) OVER ()).cluster_id = 1 FROM items WHERE id = 1), 'one row';
    ASSERT (SELECT majorclust(embedding) OVER () IS NULL FROM items WHERE id = 101), 'only NULL';
    ASSERT (SELECT count(DISTINCT (m).cluster_id) = 1 AND min((m).cluster_size) = 50 FROM (
        SELECT majorclust('[0.3,-0.7,0.11]'::vector) OVER () AS m FROM generate_series(1, 50)) i), 'identical rows';
    ASSERT (SELECT max((m).cluster_id) > 3 FROM (
        SELECT majorclust(embedding, threshold => 0.999) OVER () AS m FROM items) t), 'threshold';
    -- The default limit of 30 neighbours can split a group, but must not mix the groups.
    ASSERT (SELECT bool_and(one_group) FROM (
        SELECT min(first_group::int) = max(first_group::int) AS one_group FROM (
            SELECT first_group, majorclust(embedding) OVER () AS m FROM items) t
        WHERE m IS NOT NULL GROUP BY (m).cluster_id) g), 'default limit';
    -- Each row keeps one edge, so there are 100 edges or fewer, with two ends each.
    ASSERT (SELECT sum((m).degree) <= 200 FROM (
        SELECT majorclust(embedding, max_neighbors => 1) OVER () AS m FROM items) t), 'max_neighbors';

    -- A NULL threshold is the default of the similarity.
    ASSERT NOT EXISTS (
        (SELECT id, majorclust(embedding, NULL) OVER (ORDER BY id) FROM items)
        EXCEPT
        (SELECT id, majorclust(embedding, 0.18, 30, 'cosine', 1.0, 16, 1) OVER (ORDER BY id) FROM items)), 'defaults';
    -- Restarts keep the two groups and give the same result each time.
    ASSERT NOT EXISTS (
        (SELECT id, majorclust(embedding, max_neighbors => 100, restarts => 20) OVER (ORDER BY id) FROM items)
        EXCEPT (SELECT id, m FROM result)), 'restarts';
    -- The first 8 dimensions give the same result as vectors of 8 dimensions.
    ASSERT NOT EXISTS (
        (SELECT id, majorclust(embedding, dimensions => 8) OVER (ORDER BY id) FROM items)
        EXCEPT
        (SELECT id, majorclust(subvector(embedding, 1, 8)) OVER (ORDER BY id) FROM items)), 'dimensions';
    -- Each similarity finds the two groups.
    ASSERT (SELECT count(*) = 3 AND bool_and(ok) FROM (
        SELECT (SELECT bool_and(one_group) AND count(*) = 2 FROM (
            SELECT min(first_group::int) = max(first_group::int) AS one_group FROM (
                SELECT first_group, majorclust(embedding, t, 100, s) OVER (ORDER BY id) AS m
                FROM items WHERE id <= 100) c
            GROUP BY (m).cluster_id) g) AS ok
        FROM (VALUES ('dot', 0.18), ('euclidean', 0.6), ('manhattan', 0.4)) v(s, t)) a), 'similarities';
    -- Without centring, all raw similarities of these rows are positive. With it, the groups are opposite.
    ASSERT (SELECT bool_and((m).degree = 99) FROM (
        SELECT majorclust(embedding, 0.001, 1000, centering => 0) OVER () AS m FROM items WHERE id <= 100) t), 'no centring';
END $$;

SELECT pg_temp.fails('SELECT majorclust(embedding, 0) OVER () FROM items', '%threshold must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, similarity => ''dot'') OVER () FROM items', '%set a threshold%');
SELECT pg_temp.fails('SELECT majorclust(embedding, 1.5) OVER () FROM items', '%threshold must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, similarity => ''l2'') OVER () FROM items', '%similarity must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, centering => 1.1) OVER () FROM items', '%centering must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, dimensions => 0) OVER () FROM items', '%dimensions must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, restarts => 0) OVER () FROM items', '%restarts must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, dimensions => 17) OVER () FROM items', '%vectors have 16%');
SELECT pg_temp.fails('SELECT majorclust(embedding, ''NaN'') OVER () FROM items', '%threshold must%');
SELECT pg_temp.fails('SELECT majorclust(embedding, 0.2, 0) OVER () FROM items', '%max_neighbors must%');
SELECT pg_temp.fails('SELECT majorclust(e) OVER () FROM (VALUES (''[1,2]''::vector), (''[1,2,3]'')) v(e)', '%dimensions 2 and 3%');
SELECT pg_temp.fails('SELECT majorclust(embedding) FROM items', '%requires an OVER clause%');
SET majorclust.max_rows = 101;
SELECT pg_temp.fails('SELECT majorclust(embedding) OVER () FROM items', '%has 102 rows%max_rows is 101%');
RESET majorclust.max_rows;

SELECT current_setting('server_version_num')::int >= 190000 AS has_ignore_nulls \gset
\if :has_ignore_nulls
SELECT pg_temp.fails('SELECT majorclust(embedding) IGNORE NULLS OVER () FROM items', '%does not allow RESPECT/IGNORE NULLS%');
\endif

-- Threads work from 1000 rows. They must not change the result.
CREATE TEMP TABLE many AS
SELECT i AS id, (SELECT array_agg((((i * 7919 + d * 104729) % 1009) - 504)::real ORDER BY d)
                 FROM generate_series(1, 32) d)::vector(32) AS embedding
FROM generate_series(1, 3000) i;
SET majorclust.threads = 1;
CREATE TEMP TABLE one AS SELECT id, majorclust(embedding) OVER (ORDER BY id) AS m FROM many;
SET majorclust.threads = 8;
DO $$ BEGIN
    ASSERT (SELECT sum((m).degree) > 0 FROM one), 'no edges';
    ASSERT NOT EXISTS (
        (SELECT id, (majorclust(embedding) OVER (ORDER BY id))::text FROM many) EXCEPT (SELECT id, m::text FROM one)), 'threads';
END $$;
RESET majorclust.threads;

-- A setting applies when the call leaves out the parameter. A parameter wins over the setting.
CREATE FUNCTION pg_temp.clusters(t float8 DEFAULT NULL) RETURNS int LANGUAGE sql AS $$
    SELECT max((m).cluster_id) FROM (SELECT majorclust(embedding, t) OVER (ORDER BY id) AS m FROM items) c
$$;
CREATE TEMP TABLE normal AS SELECT pg_temp.clusters() AS n;
SET majorclust.threshold = 0.999;
DO $$ BEGIN
    ASSERT pg_temp.clusters() > (SELECT n FROM normal), 'setting threshold';
    ASSERT pg_temp.clusters(0.18) = (SELECT n FROM normal), 'parameter wins';
END $$;
RESET majorclust.threshold;
SET majorclust.similarity = 'dot';
SELECT pg_temp.fails('SELECT majorclust(embedding) OVER () FROM items', '%set a threshold%');
SET majorclust.similarity = 'l2';
SELECT pg_temp.fails('SELECT majorclust(embedding) OVER () FROM items', '%similarity must%');
RESET majorclust.similarity;
SET majorclust.dimensions = 17;
SELECT pg_temp.fails('SELECT majorclust(embedding) OVER () FROM items', '%vectors have 16%');
RESET majorclust.dimensions;
DO $$ BEGIN ASSERT pg_temp.clusters() = (SELECT n FROM normal), 'reset'; END $$;

-- Settings on a function hold for its calls only: one configuration for one vector column.
CREATE FUNCTION pg_temp.strict_clusters() RETURNS int LANGUAGE sql
    SET majorclust.threshold = 0.999 AS 'SELECT pg_temp.clusters()';
DO $$ BEGIN
    ASSERT pg_temp.strict_clusters() > (SELECT n FROM normal), 'function setting';
    ASSERT pg_temp.clusters() = (SELECT n FROM normal), 'function setting does not stay';
END $$;

\echo All majorclust tests passed.
