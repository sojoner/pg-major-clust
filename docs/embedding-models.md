# Align your embedding model

`majorclust()` works on the vectors that you already have. This guide shows how to prepare them, and how to check that the threshold fits your model.

Each recommendation has a mark:

- **[measured]**: we tested it. The numbers are in the [evaluation](evaluation.md).
- **[advice]**: general advice. We did not test it here.

**In short:** use one model and one input format for each column. Start with the default settings. Measure the spread one time. Read the representatives. Change the threshold only if you have a reason.

```mermaid
flowchart TD
    A[One model and one input format per column] --> B[Measure the spread on a broad random sample]
    B --> C{"Is 2 x spread below 0.18?"}
    C -- yes --> D["Use 1.5 x spread as threshold"]
    C -- no --> E[Keep the default 0.18]
    D --> F[Read the representatives, or compare with known labels]
    E --> F
    F -- good --> G[Write down model, format, dimensions, spread and threshold]
    F -- many tiny clusters --> H[Lower the threshold]
    F -- different topics joined --> I["Raise the threshold, up to 2 x spread"]
    H --> F
    I --> F
```

**Quick report on your column:** `make analyze TABLE=documents COLUMN=embedding DB=mydb` (for the database of this repository), or `psql -v tbl=documents -v col=embedding -f sample/analyze.sql` (for any database). It shows the vector length, the spread for several numbers of dimensions, and the thresholds for [other similarity measures](usage.md#similarity-centring-and-dimensions). It uses a random sample of 500 rows.

## Why the model matters

Each model has its own scale. In our tests, the mean similarity of two articles was 0.06 for one model and 0.47 for another. A similarity of 0.3 is a strong link in the first model and means nothing in the second.

`majorclust()` subtracts the mean of the selected rows. After that, the scale of six different models was almost the same: a spread of 0.090 to 0.107. **[measured]** For this reason, the default threshold of 0.18 worked for all six. The spread is a quick check that your model behaves like them.

## Step 1: Prepare the column

**Use one model and one version for each column. [measured]**
We filled a column with vectors from two models with the same number of dimensions. PostgreSQL gave no error, but no cluster contained rows from both models. The F-measure fell from 0.96 to 0.69.

**Use the same input format for all rows. [measured]**
Some models expect a text before the input, such as `title: none | text: ` or `clustering: `. We mixed two formats of one model. For `embeddinggemma`, no cluster contained rows from both formats. For `nomic-embed-text`, the damage was small. Do not mix them.

**The document format is good enough. [measured]**
You do not need a second column with a special clustering format. In our tests it changed the F-measure by 0.01 or less. An instruction for `qwen3-embedding` that names the task gave 0.99 instead of 0.96.

**You do not need to normalize the vectors for `majorclust()`.** The function does that. Other queries can need it.

**Give each row enough text about one subject. [advice]** Short fragments and long mixed texts give vectors without a clear topic.

**Store the model name with the data. [advice]** For example:

```sql
COMMENT ON COLUMN documents.embedding IS
    'qwen3-embedding:0.6b, no prefix, 1024 dimensions, spread 0.095, measured 2026-12-23';
```

## Step 2: Measure the spread

The spread is the standard deviation of the similarity between random rows, after the mean vector is subtracted. Replace `documents` with your table:

```sql
WITH s AS MATERIALIZED (
    SELECT l2_normalize(embedding) AS e
    FROM documents
    WHERE embedding IS NOT NULL
    ORDER BY random()
    LIMIT 1000
), c AS MATERIALIZED (
    SELECT row_number() OVER () AS i,
           l2_normalize(e - (SELECT avg(e) FROM s)) AS e
    FROM s
)
SELECT count(*) AS pairs,
       round(stddev_pop(-(a.e <#> b.e))::numeric, 3) AS spread
FROM c a JOIN c b ON a.i < b.i;
```

The query needs only pgvector. 2,000 rows with 1024 dimensions took about 2 seconds. An independent calculation in Python gave the same value to 6 decimals for all 11 sets of vectors. **[measured]**

`ORDER BY random()` reads the full table. For a large table, write `FROM documents TABLESAMPLE SYSTEM (1)` and keep the `LIMIT`. **[advice]**

**Use a broad, random sample. [measured]** Do not use a search result or one category. With only two topics in the sample, the spread rose from about 0.10 to 0.15. A threshold from that value was too high for the full data.

## Step 3: Set the threshold

`2 x spread` is an **upper limit**. **[measured]**

| Threshold | Result for six models |
|---|---|
| Up to 1.5 x spread | F-measure 0.95 to 0.97 |
| 2 x spread | 0.91 to 0.96 |
| 2.5 x spread | 0.83 to 0.91 |
| 3 x spread | 0.62 to 0.68, many tiny clusters |

Use this rule:

| Your spread | Threshold |
|---|---|
| Less than 0.09 | `1.5 x spread`. The default of 0.18 is above the limit. **[advice]**, because none of our models had such a low value |
| 0.09 or more | Keep the default of 0.18 |

A high spread is not a problem by itself. With the `qwen3-embedding` instruction, the spread was 0.243 and the default still gave the best result. The exception is a model with very few dimensions, see [Shortened vectors](#shortened-vectors).

The earlier rule was "threshold = 2 x spread". It comes from tests with one model on private data. On six models, a lower value was as good or better. If you followed the earlier rule and the result is good, you do not need to change it.

To see the effect on your data, compare some thresholds:

```sql
WITH hits AS MATERIALIZED (
    SELECT id, embedding FROM documents WHERE embedding IS NOT NULL ORDER BY random() LIMIT 1000
)
SELECT t AS threshold,
       max((m).cluster_id) AS clusters,
       max((m).cluster_size) AS largest,
       count(*) FILTER (WHERE (m).cluster_size = 1) AS outliers
FROM unnest('{0.10,0.14,0.18,0.22,0.26,0.30}'::float8[]) AS t,
     LATERAL (SELECT majorclust(embedding, t) OVER (ORDER BY id) AS m FROM hits) c
GROUP BY t
ORDER BY t;
```

This is the output for 400 rows of our sample:

```text
 threshold | clusters | largest | outliers
-----------+----------+---------+----------
       0.1 |       10 |      47 |        0
      0.14 |       10 |      46 |        0
      0.18 |       10 |      46 |        0
      0.22 |       15 |      45 |        1
      0.26 |       39 |      41 |       10
       0.3 |      100 |      31 |       50
```

Look for the range where the number of clusters does not change. Here it goes up to 0.18. Select a value inside this range, not at its upper end.

## Step 4: Check the clusters

**Read the representatives.** The rows with the highest `attraction` describe a cluster:

```sql
SELECT (m).cluster_id, (m).cluster_size,
       (array_agg(title ORDER BY (m).attraction DESC))[1:3] AS representatives
FROM (SELECT title, majorclust(embedding) OVER (ORDER BY id) AS m
      FROM (SELECT * FROM documents ORDER BY random() LIMIT 1000) d) c
GROUP BY 1, 2
ORDER BY 1;
```

**Read the rows between two clusters.** They have a low `share`:

```sql
SELECT id, title, (m).cluster_id, (m).next_cluster_id, round((m).share::numeric, 2) AS share
FROM (SELECT id, title, majorclust(embedding) OVER (ORDER BY id) AS m
      FROM (SELECT * FROM documents ORDER BY random() LIMIT 1000) d) c
ORDER BY (m).share
LIMIT 20;
```

**Use known labels if you have them.** A few hundred rows with a category are enough for a first check. [`tests/sample.sql`](../tests/sample.sql) calculates the F-measure. Do not expect 1.00. In our test, one "error" was a cluster of galaxies that had the label "asteroid".

## Shortened vectors

Some models are trained so that you can keep only the first dimensions. Use the parameter `dimensions`:

```sql
SELECT majorclust(embedding, dimensions => 256) OVER (ORDER BY id) FROM documents;
```

This makes `majorclust()` about 3 times faster for 256 instead of 1024 dimensions. **[measured]** With `cosine`, the default, the function normalizes the short vector itself. For the other similarity measures it does not, see [usage.md](usage.md#similarity-centring-and-dimensions).

- **256 dimensions were safe [measured]:** the F-measure fell by 0.025 or less for the models with 768 or 1024 dimensions.
- **Below 256, test first [measured]:** results differ much between models. With 64 dimensions, `bge-m3` fell from 0.96 to 0.53, and `nomic-embed-text` to 0.88. Some results for 128 dimensions look good on all 500 rows and are worse on subsets of 300.
- **The clusters stay, but the details change [measured].** With 256 dimensions, only about 70% of the 10 nearest rows of each row are the same as with all dimensions. The report shows this as `same_neighbours`.
- The spread increases when you remove dimensions.

### Threshold for shortened vectors

**With `cosine`, keep the default 0.18 for 256 dimensions or more. [measured]** A threshold that grows with the spread changed the F-measure by 0.03 or less at 256 dimensions, and made one of four models worse. With 64 dimensions it helped, up to 0.56 to 0.74 for `bge-m3`. No model got back to its result with all dimensions, so use more dimensions instead. See [evaluation.md](evaluation.md#threshold-and-number-of-dimensions).

**With `dot`, `euclidean` or `manhattan`, calculate the threshold for your number of dimensions. [measured]** The function does not normalize the shortened vectors for these measures, so their values change much:

| Threshold for the sample, `qwen3-embedding:0.6b` | 1024 dimensions | 256 dimensions |
|---|---|---|
| `dot` | 0.148 | 0.035 |
| `euclidean` | 0.463 | 0.641 |
| `manhattan` | 0.033 | 0.125 |

```bash
make analyze TABLE=documents COLUMN=embedding DB=mydb DIMS=256
```

With `psql`, add `-v dims=256`.

## When to change `max_neighbors`

Keep the default of 30 in most cases. **[measured]** Values of 5 or 10 split the topics into parts. Values from 50 to 1000 changed the F-measure by 0.02 or less on 500 rows.

- Increase it if one uniform group splits into several clusters. In a separate test, a uniform group of 60 rows gave two clusters with 30 neighbours, and one cluster with 100. **[measured]**
- Decrease it to about 20 if you want smaller groups. First try a higher threshold up to `2 x spread`. **[advice]**

## After a change of the model

Vectors from two models cannot be compared. Use a new column:

1. Add a new column for the new model. Do not overwrite the old column row by row, because the table then contains two models for some time. **[measured]**: this mixes badly, see step 1.
2. Calculate all vectors again with one input format.
3. Measure the spread on the new column.
4. Compare the clusters of the old and the new column on the same rows.
5. Change your queries to the new column. Then remove the old one.

Measure the spread again also when the content of the table changes much. **[advice]**

## Symptoms and fixes

| Symptom | Probable cause | What to do |
|---|---|---|
| Many clusters with one or two rows | The threshold is more than `2 x spread` | Measure the spread. Lower the threshold. |
| Few large clusters with different topics | The threshold is too low, or the vectors have too few dimensions | Raise the threshold, up to `2 x spread`. Use more dimensions. |
| One topic is split into several clusters | `max_neighbors` is too low for this group, or the selection has only one topic | Try `max_neighbors => 100`. Select more rows. |
| A search result of 100 rows gives 15 or more clusters | The function subtracts what all rows share and shows the parts of the topic | For broad topics, use [threshold 0.10 and `centering => 0.75`](usage.md#search-results-split-into-many-small-clusters), or select more rows. |
| Clusters follow the import date and not the topic | Two models, versions or input formats in one column | Calculate all vectors again with one format. |
| Fewer rows than the `LIMIT` | `hnsw.iterative_scan` is off, or an older pgvector where off is the default | `SET hnsw.iterative_scan = strict_order`, or increase `hnsw.ef_search`. |
| Two rows always give two clusters | Two different rows are opposite after the mean is subtracted | Use larger selections. The smallest tested selection had 50 rows. |
| Error: the partition has more rows than `majorclust.max_rows` | The `LIMIT` is outside of the subquery, or the selection is large | Put the `LIMIT` into the inner query. |

## Tested models

| Model in Ollama | Dimensions | Spread on our sample | F-measure with the default |
|---|---|---|---|
| `qwen3-embedding:0.6b` | 1024 | 0.095 | 0.96 |
| `embeddinggemma:300m` | 768 | 0.090 | 0.96 |
| `nomic-embed-text:v1.5` | 768 | 0.106 | 0.96 |
| `mxbai-embed-large:335m` | 1024 | 0.095 | 0.96 |
| `all-minilm:33m` | 384 | 0.107 | 0.94 |
| `granite-embedding:30m` | 384 | 0.099 | 0.96 |

These are values for one small, easy sample. Use them to check your setup, not to select the best model. The [evaluation](evaluation.md#limits) lists the limits.
