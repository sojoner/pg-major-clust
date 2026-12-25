# Use pg_major_clust

`majorclust` is a window function. Your query selects the rows. The function adds a cluster ID and similarity statistics to each row.

Install the extension first: [install.md](install.md). For the algorithm, read [how-it-works.md](how-it-works.md). To select a threshold for your embedding model, read [embedding-models.md](embedding-models.md).

- [The sample data](#the-sample-data)
- [Function and result](#function-and-result)
- [Cluster a vector search](#cluster-a-vector-search)
- [Search results split into many small clusters](#search-results-split-into-many-small-clusters)
- [Name the clusters](#name-the-clusters)
- [Cluster a filtered selection](#cluster-a-filtered-selection)
- [Cluster each group separately](#cluster-each-group-separately)
- [Find outliers and rows between clusters](#find-outliers-and-rows-between-clusters)
- [Find related clusters](#find-related-clusters)
- [Put LIMIT in the inner query](#put-limit-in-the-inner-query)
- [Check the query plan](#check-the-query-plan)
- [Tune the result](#tune-the-result)

## The sample data

All examples use the table `articles`: 500 introductions of Wikipedia articles, 50 for each of 10 topics. The embeddings come from `qwen3-embedding:0.6b` (1024 dimensions). Load the table and open `psql` with:

```bash
make sample
make psql
```

The outputs below are real, from PostgreSQL 19 and pgvector 1.0.0. A comment says so where rows are cut.
Another machine can give small differences, because the model does not calculate exactly the same embeddings everywhere.

## Function and result

```sql
majorclust(
    embedding      vector,
    threshold      float8  DEFAULT NULL,  -- setting majorclust.threshold, 0.18 for cosine
    max_neighbors  int     DEFAULT NULL,  -- 30
    similarity     text    DEFAULT NULL,  -- 'cosine', 'dot', 'euclidean', 'manhattan'
    centering      float8  DEFAULT NULL,  -- 1.0, from 0 to 1
    dimensions     int     DEFAULT NULL,  -- all
    restarts       int     DEFAULT NULL   -- 1, from 1 to 100
) OVER (...) RETURNS majorclust_result
```

A parameter that you leave out takes the setting `majorclust.<name>`. See [configuration.md](configuration.md).

| Field | Meaning |
|---|---|
| `cluster_id` | Number of the cluster. 1 is the largest cluster. |
| `cluster_size` | Number of rows in the cluster |
| `degree` | Number of similar rows (edges) of this row |
| `attraction` | Sum of the similarities to the row's own cluster. The row with the highest value represents the cluster. |
| `share` | Part of the row's similarity that is inside its own cluster, from 0 to 1. NULL if the row has no edges. A high value does not prove that the cluster is correct. |
| `next_cluster_id` | The other cluster with the highest attraction. NULL if there is none. |
| `next_attraction` | Attraction of `next_cluster_id` |

Put the result in a CTE, then read its fields with parentheses: `(m).cluster_id`.

Use `OVER (ORDER BY id)` with a unique column. Then the same rows always give the same clusters. With `OVER ()`, the result can depend on the order in which PostgreSQL reads the rows.

Cluster IDs are valid only inside one query result. They are not stable names.

## Cluster a vector search

A search for one moon returns 100 articles. The function shows which topics are in this list.

```sql
WITH hits AS (
    SELECT page_id, title, embedding
    FROM articles
    ORDER BY embedding <=> (SELECT embedding FROM articles WHERE title = 'Callisto (moon)')
    LIMIT 100
), c AS (
    SELECT title, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM hits
)
SELECT (m).cluster_id, (m).cluster_size, round((m).share::numeric, 2) AS share, title
FROM c
ORDER BY (m).cluster_id, (m).attraction DESC;
```

```text
 cluster_id | cluster_size | share |            title
------------+--------------+-------+-----------------------------
          1 |           30 |  0.94 | 6239 Minos
          1 |           30 |  1.00 | 627 Charis
          1 |           30 |  1.00 | 6025 Naotosato
          2 |           21 |  1.00 | Piz Bernina
          2 |           21 |  1.00 | Chomolhari Kang
          2 |           21 |  1.00 | Putha Hiunchuli
          3 |           17 |  1.00 | NGC 3193
          3 |           17 |  1.00 | NGC 438
          3 |           17 |  1.00 | NGC 1637
          4 |           15 |  1.00 | Caloptilia cuculipennella
          4 |           15 |  1.00 | Allotropha
          4 |           15 |  1.00 | Hypercallia pyrarcha
          5 |            4 |  1.00 | Shoot the Moon
          5 |            4 |  1.00 | Expecting Love
          5 |            4 |  1.00 | Rocketship X-M
          6 |            4 |  0.81 | Caia (river)
          6 |            4 |  0.71 | Apa Mare (Bega)
          6 |            4 |  0.70 | Bolshoy Irgiz
          7 |            2 |  1.00 | Callisto (moon)
          7 |            2 |  0.51 | S/2023 U 1
          8 |            2 |  1.00 | Vocalese (album)
          8 |            2 |  1.00 | I Am Gemini
          9 |            2 |  1.00 | Paris Elia
          9 |            2 |  0.64 | Pagonis Vakalopoulos
         10 |            2 |  0.59 | Prestige Mboungou
         10 |            2 |  1.00 | Lola Okenve
         11 |            1 |       | YZ Reticuli
(100 rows)  -- shortened: the first 3 rows of each cluster
```

In your application, replace the inner `SELECT embedding ...` with the embedding of the search text: `ORDER BY embedding <=> $1`.

## Search results split into many small clusters

The rows of a search result are all close to each other. The default settings then often give many clusters with one or two rows. If you want broad topics, first lower the threshold:

```sql
majorclust(embedding, 0.10) OVER (ORDER BY page_id)
```

This was the safer change in our tests. For still broader clusters, you can also subtract only a part of the mean:

```sql
majorclust(embedding, 0.10, centering => 0.75) OVER (ORDER BY page_id)
```

Compare it with your data before you use it. On some data it helped much, and on other data it was worse than the default.

On 100 searches in the sample (`qwen3-embedding:0.6b`, about 6 to 10 topics in each result):

| Rows | Settings | Agreement with the labels (ARI) | Purity | Clusters | Clusters of one row |
|---|---|---|---|---|---|
| 60 | default | 0.12 | 0.94 | 27.7 | 17.3 |
| 60 | 0.10 | 0.27 | 0.87 | 8.5 | 0.7 |
| 60 | 0.10, centering 0.75 | 0.59 | 0.90 | 4.7 | 0 |
| 100 | default | 0.36 | 0.94 | 22.2 | 8.1 |
| 100 | 0.10 | 0.79 | 0.88 | 5.6 | 0 |
| 100 | 0.10, centering 0.75 | 0.86 | 0.88 | 5.1 | 0 |
| 200 | default | 0.84 | 0.96 | 11.8 | 0.4 |
| 200 | 0.10 | 0.89 | 0.91 | 7.8 | 0 |
| 200 | 0.10, centering 0.75 | 0.86 | 0.88 | 7.3 | 0 |

ARI is 1 for a perfect result and near 0 for a random one. Purity is the part of the rows that have the main label of their cluster.

**The cost:** the clusters are broader, and more rows are in a cluster of another topic. You often get fewer clusters than there are topics. On harder public data (news texts), the gains were much smaller. See [evaluation.md](evaluation.md#search-results-threshold-and-partial-centring).

## Name the clusters

The first rows by `attraction` are the most typical rows of a cluster. Three titles are usually sufficient to understand it.

```sql
WITH hits AS (
    SELECT page_id, title, embedding
    FROM articles
    ORDER BY embedding <=> (SELECT embedding FROM articles WHERE title = 'Callisto (moon)')
    LIMIT 100
), c AS (
    SELECT title, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM hits
)
SELECT (m).cluster_id, (m).cluster_size,
       (array_agg(title ORDER BY (m).attraction DESC))[1:3] AS representatives
FROM c
GROUP BY 1, 2
ORDER BY 1;
```

```text
 cluster_id | cluster_size |                         representatives
------------+--------------+-----------------------------------------------------------------
          1 |           30 | {"6239 Minos","627 Charis","6025 Naotosato"}
          2 |           21 | {"Piz Bernina","Chomolhari Kang","Putha Hiunchuli"}
          3 |           17 | {"NGC 3193","NGC 438","NGC 1637"}
          4 |           15 | {"Caloptilia cuculipennella",Allotropha,"Hypercallia pyrarcha"}
          5 |            4 | {"Shoot the Moon","Expecting Love","Rocketship X-M"}
          6 |            4 | {"Caia (river)","Apa Mare (Bega)","Bolshoy Irgiz"}
          7 |            2 | {"Callisto (moon)","S/2023 U 1"}
          8 |            2 | {"Vocalese (album)","I Am Gemini"}
          9 |            2 | {"Paris Elia","Pagonis Vakalopoulos"}
         10 |            2 | {"Prestige Mboungou","Lola Okenve"}
         11 |            1 | {"YZ Reticuli"}
(11 rows)
```

The search for the moon found asteroids (1), galaxies (3), and also mountains (2), species (4) and films (5). The moon itself is in cluster 7, with another moon.

The same query on the full table finds the topics without the labels:

```sql
WITH c AS (
    SELECT title, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM articles
)
SELECT (m).cluster_id, (m).cluster_size,
       (array_agg(title ORDER BY (m).attraction DESC))[1:2] AS representatives
FROM c
GROUP BY 1, 2
ORDER BY 1;
```

```text
 cluster_id | cluster_size |                                 representatives
------------+--------------+----------------------------------------------------------------------------------
          1 |           57 | {"Seaford railway station, Melbourne","Tianbei station"}
          2 |           52 | {"Coldwater River (Mississippi)","Nanticoke River"}
          3 |           51 | {"Piz Bernina","Chomolhari Kang"}
          4 |           50 | {"Double Take (Freddie Hubbard and Woody Shaw album)","The Marshall Mathers LP"}
          5 |           50 | {"Illusion (2004 film)","Black Mama White Mama"}
          6 |           50 | {"Philadelphia Mennonite High School","Notre Dame High School (Toronto)"}
          7 |           49 | {"Caloptilia cuculipennella","Copelatus scaphites"}
          8 |           49 | {"Víctor Ibáñez","Hakim Mesbahi"}
          9 |           42 | {"Wielisławice, West Pomeranian Voivodeship","Piotrówek, Wrocław County"}
         10 |           37 | {"6239 Minos","22740 Rayleigh"}
         11 |           13 | {"NGC 3193","NGC 97"}
(11 rows)
```

## Cluster a filtered selection

The selection does not have to be a vector search. Each `WHERE`, join or text search works.

```sql
WITH c AS (
    SELECT title, majorclust(embedding) OVER (ORDER BY page_id) AS m
    FROM articles
    WHERE body ~ 'American|United States'
)
SELECT (m).cluster_id, (m).cluster_size,
       (array_agg(title ORDER BY (m).attraction DESC))[1:2] AS representatives
FROM c
GROUP BY 1, 2
ORDER BY 1;
```

```text
 cluster_id | cluster_size |                                    representatives
------------+--------------+----------------------------------------------------------------------------------------
          1 |           14 | {"Incarcerated (album)","Blocc Movement"}
          2 |           14 | {"Gosnell High School","Woodridge High School"}
          3 |            7 | {"6239 Minos","1252 Celestia"}
          4 |            6 | {"Coldwater River (Mississippi)","Tulpehocken Creek (Pennsylvania)"}
          5 |            5 | {"Shoot the Moon","Under the Cherry Moon"}
          6 |            5 | {"Crazy Love (2007 film)","American Pachuco: The Legend of Luis Valdez"}
          7 |            3 | {"Sagittaria teres","Stenandrium dulce"}
          8 |            3 | {"Illusion (2004 film)","The Mysterious Retort"}
          9 |            2 | {"15 Maiden Lane","Mister Dynamite"}
(16 rows)  -- shortened: the first 9 rows
```

This selection has 70 rows. The clusters are smaller than on the full table, and some topics split. Small selections give many clusters of one or two rows, so select at least 50 rows if you can.

## Cluster each group separately

`PARTITION BY` starts a new clustering for each group. Here it finds the subtopics of two topics:

```sql
WITH c AS (
    SELECT label, title, majorclust(embedding) OVER (PARTITION BY label ORDER BY page_id) AS m
    FROM articles
    WHERE label IN ('asteroid', 'species')
)
SELECT label, (m).cluster_id, (m).cluster_size,
       (array_agg(title ORDER BY (m).attraction DESC))[1:3] AS representatives
FROM c
GROUP BY 1, 2, 3
HAVING (m).cluster_size > 2
ORDER BY 1, 2;
```

```text
  label   | cluster_id | cluster_size |                             representatives
----------+------------+--------------+-------------------------------------------------------------------------
 asteroid |          1 |           14 | {"NGC 1637","NGC 3193","NGC 438"}
 asteroid |          2 |            5 | {"6025 Naotosato","2606 Odessa","68109 Naomipasachoff"}
 asteroid |          3 |            5 | {"(152680) 1998 KJ9","6239 Minos","P/1999 J6 (SOHO)"}
 asteroid |          4 |            4 | {"627 Charis","1470 Carla","122 Gerda"}
 asteroid |          5 |            3 | {"GRB 250314A",MoM-z14,335P/Gibbs}
 species  |          1 |            5 | {"Centropyge joculator","Mycteroperca bonaci","Callionymus scabriceps"}
 species  |          2 |            5 | {"Jacksonia calycina","Rosa cymosa","Xanthosia tomentosa"}
 species  |          3 |            5 | {Allotropha,"Hypercallia pyrarcha","Caloptilia cuculipennella"}
 species  |          4 |            3 | {"Stenandrium dulce","Leymus innovatus","Sagittaria teres"}
(9 rows)
```

Cluster 1 of `asteroid` and cluster 1 of `species` are different clusters. Always use the group and the cluster ID together.

## Find outliers and rows between clusters

A low `share` identifies a row between clusters. `next_cluster_id` is the other candidate.

```sql
WITH c AS (
    SELECT label, title, majorclust(embedding) OVER (ORDER BY page_id) AS m FROM articles
)
SELECT title, label, round((m).share::numeric, 2) AS share,
       (m).cluster_id, round((m).attraction::numeric, 2) AS attraction,
       (m).next_cluster_id, round((m).next_attraction::numeric, 2) AS next_attraction
FROM c
WHERE (m).share < 0.5
ORDER BY (m).share;
```

```text
         title          |  label   | share | cluster_id | attraction | next_cluster_id | next_attraction
------------------------+----------+-------+------------+------------+-----------------+-----------------
 Pullu                  | village  |  0.30 |          9 |       0.66 |               1 |            0.48
 Bhojasar Chhota, Churu | village  |  0.31 |          1 |       0.72 |               2 |            0.70
 Abhaypara              | village  |  0.36 |          2 |       0.74 |               1 |            0.72
 Pitamahul              | village  |  0.39 |          2 |       1.52 |               3 |            0.76
 Abbey Dore             | village  |  0.41 |          1 |       0.74 |               2 |            0.61
 Waw an Namus           | mountain |  0.41 |          3 |       0.41 |               2 |            0.39
 Sahajanpur             | village  |  0.45 |          1 |       1.17 |               2 |            0.59
 Ogna                   | village  |  0.46 |          3 |       0.93 |               1 |            0.61
 Houndslow              | village  |  0.49 |          1 |       0.76 |               3 |            0.56
(9 rows)
```

Compare this with the cluster list above. Cluster 9 contains mostly villages, cluster 1 stations, cluster 2 rivers and cluster 3 mountains. These rows are similar to more than one of them, so check such rows before you trust their cluster.

An outlier has no similar row, so its cluster has one row. The full table has no outliers with the default threshold. A higher threshold finds the most isolated rows:

```sql
WITH c AS (
    SELECT label, title, majorclust(embedding, threshold => 0.26) OVER (ORDER BY page_id) AS m FROM articles
)
SELECT title, label FROM c WHERE (m).cluster_size = 1 ORDER BY title;
```

```text
                  title                  |  label
-----------------------------------------+----------
 Copenhagen: Elements of Life World Tour | album
 I Am Gemini                             | album
 Ogna                                    | village
 The Moelln Letters                      | film
 Thompson, Bulgaria                      | village
 Waw an Namus                            | mountain
(6 rows)
```

## Find related clusters

The sum of `next_attraction` between two clusters shows how related they are.

```sql
WITH c AS (
    SELECT majorclust(embedding) OVER (ORDER BY page_id) AS m FROM articles
)
SELECT least((m).cluster_id, (m).next_cluster_id) AS cluster_a,
       greatest((m).cluster_id, (m).next_cluster_id) AS cluster_b,
       count(*) AS rows, round(sum((m).next_attraction)::numeric, 1) AS attraction
FROM c
WHERE (m).next_cluster_id IS NOT NULL
GROUP BY 1, 2
ORDER BY 4 DESC
LIMIT 4;
```

```text
 cluster_a | cluster_b | rows | attraction
-----------+-----------+------+------------
        10 |        11 |   44 |       55.5
         4 |         5 |   60 |       38.0
         2 |         3 |   53 |       28.1
         2 |         9 |   24 |       14.2
(4 rows)
```

The strongest pair is 10 and 11: asteroids and galaxies. Then come albums and films (4 and 5), and rivers and mountains (2 and 3).

## Put LIMIT in the inner query

PostgreSQL applies `LIMIT` after the window functions. This query looks cheap, but it clusters all 500 rows and then shows 5 of them:

```sql
-- wrong
SELECT title, majorclust(embedding) OVER () FROM articles LIMIT 5;
```

On a large table, the row limit stops this mistake. With `majorclust.max_rows = 400`, the query above gives:

```sql
SET majorclust.max_rows = 400;
SELECT title, majorclust(embedding) OVER () FROM articles LIMIT 5;
```

```text
ERROR:  majorclust: the partition has 500 rows, but majorclust.max_rows is 400
HINT:  Put LIMIT or WHERE in a subquery below majorclust(), or increase majorclust.max_rows.
```

Put `ORDER BY` and `LIMIT` in a subquery or a CTE, as in [the search example](#cluster-a-vector-search).

## Check the query plan

The function runs in a `WindowAgg` node. PostgreSQL can use an HNSW index below it.

This table has only 500 rows, so PostgreSQL prefers a sequential scan. For this example, `enable_seqscan = off` makes PostgreSQL use the index, as it does on larger tables. Do not set it in production.

```sql
SET enable_seqscan = off;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, BUFFERS OFF, SUMMARY OFF)
SELECT page_id, majorclust(embedding) OVER (ORDER BY page_id)
FROM (
    SELECT page_id, embedding
    FROM articles
    ORDER BY embedding <=> (SELECT embedding FROM articles WHERE title = 'Callisto (moon)')
    LIMIT 100
) hits;
```

```text
                                                QUERY PLAN
----------------------------------------------------------------------------------------------------------
 WindowAgg (actual rows=100.00 loops=1)
   Window: w1 AS (ORDER BY hits.page_id)
   Storage: Memory  Maximum Storage: 22kB
   ->  Sort (actual rows=100.00 loops=1)
         Sort Key: hits.page_id
         Sort Method: quicksort  Memory: 29kB
         ->  Subquery Scan on hits (actual rows=100.00 loops=1)
               ->  Limit (actual rows=100.00 loops=1)
                     InitPlan expr_1
                       ->  Seq Scan on articles articles_1 (actual rows=1.00 loops=1)
                             Disabled: true
                             Filter: (title = 'Callisto (moon)'::text)
                             Rows Removed by Filter: 499
                     ->  Index Scan using articles_embedding_idx on articles (actual rows=100.00 loops=1)
                           Order By: (embedding <=> (InitPlan expr_1).col1)
                           Index Searches: 1
(16 rows)
```

`Index Scan using articles_embedding_idx` returns 100 rows, and `WindowAgg` clusters only these rows.

**Check the number of rows from the index.** An HNSW scan reads `hnsw.ef_search` candidates (default 40). pgvector 1.0.0 continues the scan until `LIMIT` is reached, because `hnsw.iterative_scan` is `strict_order` by default. If iterative scans are off, you get fewer rows than you asked for:

```sql
SET enable_seqscan = off;
SET hnsw.iterative_scan = off;
SELECT count(*) FROM (
    SELECT 1 FROM articles
    ORDER BY embedding <=> (SELECT embedding FROM articles WHERE title = 'Callisto (moon)')
    LIMIT 100
) hits;
```

```text
 count
-------
    40
(1 row)
```

In that case, set `hnsw.iterative_scan = strict_order`, or set `hnsw.ef_search` to the value of `LIMIT` or more.

## Tune the result

This query compares settings on the full table:

```sql
SELECT t AS threshold, k AS max_neighbors,
       max((m).cluster_id) AS clusters,
       count(*) FILTER (WHERE (m).cluster_size = 1) AS outliers,
       max((m).cluster_size) AS largest,
       round(avg((m).degree), 1) AS edges_per_row
FROM (VALUES (1, 0.10, 30), (2, 0.18, 30), (3, 0.26, 30), (4, 0.40, 30), (5, 0.18, 10), (6, 0.18, 100)) p(n, t, k),
     LATERAL (SELECT majorclust(embedding, t, k) OVER (ORDER BY page_id) AS m FROM articles) c
GROUP BY n, 1, 2
ORDER BY n;
```

```text
 threshold | max_neighbors | clusters | outliers | largest | edges_per_row
-----------+---------------+----------+----------+---------+---------------
      0.10 |            30 |       11 |        0 |      56 |          35.0
      0.18 |            30 |       11 |        0 |      57 |          27.6
      0.26 |            30 |       33 |        6 |      51 |          10.6
      0.40 |            30 |      353 |      297 |      28 |           1.5
      0.18 |            10 |       19 |        0 |      55 |          12.8
      0.18 |           100 |       11 |        0 |      57 |          28.5
(6 rows)
```

| Setting | Default | What it does | When to change it |
|---|---|---|---|
| `threshold` | 0.18 (cosine) | Two rows are similar if their similarity is at or above this value. | First [measure it for your model](embedding-models.md). Increase it for smaller, stricter clusters. Decrease it if too many rows are outliers. |
| `max_neighbors` | 30 | Each row keeps its strongest neighbours. This limits the graph. | Increase it if a uniform group splits. A high value can merge different topics. Decrease it for more detail. |
| `similarity` | `'cosine'` | [How two rows are compared](#similarity-centring-and-dimensions) | Seldom. It is not a quality setting. |
| `centering` | 1.0 | The part of the mean of the selection that is subtracted first | [Search results split too much](#search-results-split-into-many-small-clusters). 0 compares the raw vectors. |
| `dimensions` | all | Uses only the first N values of each vector | For speed, with a model that permits shortened vectors. |
| `restarts` | 1 | Tries this many visit orders and keeps the densest result | [For results that depend less on the row order](#restarts). Try 10. |
| `majorclust.threads` | 4 | Threads for a partition of 1000 rows or more, not more than the CPUs. The result does not depend on it. | [Speed](#speed). |
| `majorclust.max_rows` | 10000 | A larger partition causes an error before the calculation. The maximum is 100000. | Increase it only for a planned large selection. |

With the default settings, the threshold is not the raw cosine similarity. The function subtracts the mean of the selection first, so a value such as 0.7 is much too high.

All function settings apply to the full partition. The function reads them from its first row.

```sql
SELECT majorclust(embedding, threshold => 0.2, max_neighbors => 50) OVER (ORDER BY page_id) FROM articles;

SET majorclust.max_rows = 20000;   -- for this session
```

### Restarts

MajorClust visits the rows one after the other. The result depends on this order, and some orders are better than others. With `restarts => 10`, the function tries 10 orders and keeps the result with the highest [expected density](how-it-works.md#restarts). It is still repeatable.

```sql
SELECT majorclust(embedding, restarts => 10) OVER (ORDER BY page_id) FROM articles;
```

On the sample and two news data sets, with four models and 20 row orders for each case:

| `restarts` | Mean agreement with the labels (ARI) | Spread between row orders (SD) | Worst row order |
|---|---|---|---|
| 1 | 0.52 | 0.036 | 0.45 |
| 10 | 0.55 | 0.025 | 0.50 |
| 30 | 0.55 | 0.022 | 0.52 |

The average gain is small, and on large news selections it is near zero. The similarity of the pairs is calculated only one time, so the restarts are cheap for small selections.

### Similarity, centring and dimensions

| `similarity` | Value of a pair | Threshold | With `centering` |
|---|---|---|---|
| `'cosine'` | Cosine of the angle. The length of the vectors has no effect. | 0 to 1, default 0.18 | Has an effect |
| `'dot'` | Inner product. A longer vector is more similar. | More than 0, no default | Has an effect |
| `'euclidean'` | `1 / (1 + distance)`, as pgvector `<->` | 0 to 1, no default | No effect |
| `'manhattan'` | `1 / (1 + distance)`, as pgvector `<+>` | 0 to 1, no default | No effect |

A distance does not change when the same mean is subtracted from both vectors. Thus `centering` does nothing for the two distances.

**Most embedding models return vectors of length 1.** For them, cosine, inner product and euclidean distance put raw pairs in the same order. A different `similarity` then does not give better clusters. In our tests, no measure was clearly better than the default. Use this parameter if your queries or your vectors need it, for example vectors whose length has a meaning.

A threshold is valid for one measure, one model, one value of `centering` and one number of dimensions. Do not copy it. Calculate it for your column:

```bash
make analyze TABLE=articles COLUMN=embedding
```

```text
 linked_% |  dot   | euclidean | manhattan
----------+--------+-----------+-----------
      5.7 | 0.1480 |    0.4630 |    0.0329
```

Each value links the same number of pairs as cosine with 0.18. Use it like this:

```sql
SELECT majorclust(embedding, 0.463, similarity => 'euclidean') OVER (ORDER BY page_id) FROM articles;
```

The script is [`sample/analyze.sql`](../sample/analyze.sql). It needs only pgvector, so you can also run it with `psql -v tbl=documents -v col=embedding -f sample/analyze.sql`.

With `dimensions => 256`, the function reads the first 256 values of each vector. You do not need a second column. Only `cosine` normalizes the shortened vectors again. Thus a threshold for `dot`, `euclidean` or `manhattan` changes much with `dimensions`. Calculate it for the same number:

```bash
make analyze TABLE=articles COLUMN=embedding DIMS=256
```

With `psql`, add `-v dims=256`. See [shortened vectors](embedding-models.md#shortened-vectors) before you use it.

### Speed

The run time is mainly the comparison of all pairs of rows. Selections of 1000 rows or more use `majorclust.threads` threads:

```sql
SET majorclust.threads = 8;                        -- for this session
ALTER DATABASE mydb SET majorclust.threads = 8;    -- for one database
```

| Rows, 1024 dimensions | 1 thread | 4 threads | 8 threads |
|---|---|---|---|
| 2,000 | 0.20 s | 0.06 s | 0.05 s |
| 10,000 | 4.8 s | 1.4 s | 1.1 s |

Measured on an Apple M1 (4 fast and 4 slow cores), the algorithm alone without PostgreSQL. The threads are not PostgreSQL parallel workers, so `max_parallel_workers` does not limit them. On a server with many connections, use a low value.

**No index makes `majorclust()` faster.** It compares the rows that your query selects, and an index finds rows in the full table. An index helps the query below it, for example an HNSW index for the vector search.

The run time increases with the square of the number of rows. Two times more rows need approximately four times more time. See [evaluation.md](evaluation.md) for measurements. `statement_timeout` and a query cancel stop a long calculation.
