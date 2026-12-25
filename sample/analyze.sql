-- Report on an embedding column, from a random sample of 500 rows. Needs only pgvector 0.7 or later.
--   psql -v tbl=articles -v col=embedding -f sample/analyze.sql
-- Add -v dims=256 to get the thresholds for the parameter dimensions => 256.
\if :{?tbl} \else \set tbl articles \endif
\if :{?col} \else \set col embedding \endif

SET client_min_messages = warning;
-- pg_temp: never drop a permanent table with one of these names.
DROP TABLE IF EXISTS pg_temp.s, pg_temp.pairs, pg_temp.sizes;
CREATE TEMP TABLE s AS
SELECT row_number() OVER () AS i, v
FROM (SELECT :"col"::vector AS v FROM :"tbl" WHERE :"col" IS NOT NULL ORDER BY random() LIMIT 500) r;

\echo
\echo 'The vectors. A length of 1 for all rows means: cosine, dot and euclidean rank pairs in the same order.'
SELECT count(*) AS rows, min(vector_dims(v)) AS dimensions,
       round(min(vector_norm(v))::numeric, 3) AS shortest, round(max(vector_norm(v))::numeric, 3) AS longest
FROM s;

SELECT min(vector_dims(v)) AS full_size FROM s \gset
\if :{?dims} \else \set dims :full_size \endif
SELECT :dims BETWEEN 1 AND :full_size AS dims_ok \gset
\if :dims_ok \else
    \set ON_ERROR_STOP on
    SELECT ('dims must be from 1 to ' || :full_size)::int;
\endif

-- The sizes to compare: the common shortened sizes, the full vector and dims.
CREATE TEMP TABLE sizes AS
SELECT d FROM unnest(ARRAY[64, 128, 256, 512, :full_size, :dims]) AS d
WHERE d <= :full_size GROUP BY d;

-- For each size: the similarity of each pair, after the mean of the sample is subtracted.
CREATE TEMP TABLE pairs AS
WITH n AS MATERIALIZED (
    SELECT d, i, l2_normalize(subvector(v, 1, d)) AS e FROM s CROSS JOIN sizes
), mean AS MATERIALIZED (
    SELECT d, avg(e) AS m FROM n GROUP BY d
), c AS MATERIALIZED (
    SELECT d, i, l2_normalize(e - m) AS e FROM n JOIN mean USING (d)
)
SELECT a.d, a.i, b.i AS j, -(a.e <#> b.e) AS similarity
FROM c a JOIN c b ON a.d = b.d AND a.i <> b.i;

\echo
\echo 'Shortened vectors. "same_neighbours": part of the 10 nearest rows of the full vector that the first N dimensions also find.'
\echo '"spread": standard deviation of the similarity. The default threshold of 0.18 fits a spread of 0.09 or more.'
WITH ranked AS (
    SELECT d, i, j, row_number() OVER (PARTITION BY d, i ORDER BY similarity DESC, j) AS place FROM pairs
), top AS (
    SELECT d, i, j FROM ranked WHERE place <= 10
), overlap AS (
    SELECT t.d, count(*)::numeric / (SELECT count(*) FROM top WHERE d = f.d) AS same
    FROM top t JOIN top f ON f.i = t.i AND f.j = t.j AND f.d = (SELECT max(d) FROM sizes)
    GROUP BY t.d, f.d
)
SELECT p.d AS dimensions, round(stddev_pop(similarity)::numeric, 3) AS spread,
       round(o.same, 2) AS same_neighbours
FROM pairs p JOIN overlap o USING (d)
GROUP BY p.d, o.same ORDER BY p.d;

\echo
\echo 'Thresholds for' :dims 'dimensions that link the same number of pairs as cosine with 0.18 ("linked_%").'
\echo 'Use them as a start for the other values of the parameter similarity.'
-- The extension does not normalize shortened vectors for dot and the distances.
WITH n AS MATERIALIZED (
    SELECT i, subvector(v, 1, :dims) AS v FROM s
), mean AS MATERIALIZED (
    SELECT avg(v) AS m FROM n
), c AS MATERIALIZED (
    SELECT i, v - m AS centred, v FROM n, mean
), p AS (
    SELECT -(a.centred <#> b.centred) AS dot,
           1 / (1 + (a.v <-> b.v)) AS euclidean,
           1 / (1 + (a.v <+> b.v)) AS manhattan
    FROM c a JOIN c b ON a.i < b.i
), linked AS (
    SELECT avg((similarity >= 0.18)::int) AS part FROM pairs WHERE d = :dims
)
SELECT round(100 * part, 1) AS "linked_%",
       (SELECT round(percentile_cont(1 - part) WITHIN GROUP (ORDER BY dot)::numeric, 4) FROM p) AS dot,
       (SELECT round(percentile_cont(1 - part) WITHIN GROUP (ORDER BY euclidean)::numeric, 4) FROM p) AS euclidean,
       (SELECT round(percentile_cont(1 - part) WITHIN GROUP (ORDER BY manhattan)::numeric, 4) FROM p) AS manhattan
FROM linked;
