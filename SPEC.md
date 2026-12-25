# pg_major_clust: specification

Status: steps 1, 2 and 4 of section 9 are complete. Date: 2026-12-23.

## 1. Purpose

The extension adds one window function to PostgreSQL.
The function clusters the vectors that a query selects.
It returns a cluster ID and similarity statistics for each row.

The function uses the MajorClust algorithm (Stein and Niggemann, 1999), as described by Stein and Busch (2005, section 2.2). See `CREDITS.md`.
pgvector must already be in the database. The extension does not store vectors.

### Out of scope for version 1

- Clustering of a full table with millions of rows.
- An index type or a planner hook.
- `halfvec`, `sparsevec` and `bit` input.

## 2. Terms

| Term | Meaning |
|---|---|
| selection | The rows in one window partition |
| edge | A pair of rows with a similarity at or above the threshold |
| weight | The similarity of an edge |
| attraction | The sum of the weights from one row to one cluster |
| spread | The standard deviation of the similarity between random corpus rows, after centring |

## 3. SQL interface

### 3.1 `majorclust`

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

`majorclust_result` has these fields:

| Field | Type | Meaning |
|---|---|---|
| `cluster_id` | int | 1 is the largest cluster |
| `cluster_size` | int | Number of rows in the cluster |
| `degree` | int | Number of edges of this row |
| `attraction` | float8 | Sum of the weights to the row's own cluster |
| `share` | float8 | `attraction` divided by the sum of all weights of this row |
| `next_cluster_id` | int | The other cluster with the highest attraction |
| `next_attraction` | float8 | Attraction of `next_cluster_id` |

How to read the result:

- The row with the highest `attraction` represents its cluster.
- A low `share` identifies a row between two clusters.
- The sum of `next_attraction` for each pair of clusters shows which clusters are related.
- `cluster_size = 1` identifies an outlier.

`max_neighbors` controls the detail. A low value can split a large, uniform group.
In a test, 30 neighbours split a uniform group of 60 rows into two clusters. 100 neighbours kept it as one cluster.
In a test, 50 neighbours joined groups that did not belong together. Increase the value only if clusters look too small.

Rules:

- A row with a NULL embedding gets a NULL result.
- A zero vector has no edges. It becomes a cluster of one row.
- A row with no edges has a NULL `share`.
- Different dimensions in one selection cause an error.
- `similarity` is `cosine`, `dot`, `euclidean` or `manhattan`. The two distances give the similarity `1 / (1 + distance)`.
- A NULL `threshold` means 0.18 for `cosine`. The other measures need a threshold.
- `threshold` must be more than 0 and at most 1. For `dot` there is no upper limit. `max_neighbors` must be from 1 to 1000.
- `centering` is from 0 to 1. Step 2 of section 5.1 subtracts this part of the mean. It has no effect on the distances.
- `dimensions` uses the first N values of each vector. It must be from 1 to the number of dimensions.
- `restarts` is from 1 to 100. Steps 7 to 9 of section 5.1 run one time for each visit order. The result with the highest expected density wins, and in a tie the earlier order. The first order is the order of `restarts = 1`.
- A parameter that is NULL or left out takes the setting `majorclust.<name>` (`docs/configuration.md`). The function is therefore `STABLE`.
- The function reads all parameters from the first row of the partition.

### 3.2 `majorclust_spread`

```sql
majorclust_spread(vector) RETURNS float8   -- aggregate
```

This aggregate measures the spread of an embedding model on your corpus.
Give it a random sample of approximately 2,000 rows.
Run it once for each vector column, and again when the model or the corpus changes.

```sql
SELECT 2 * majorclust_spread(embedding) AS highest_threshold
FROM documents TABLESAMPLE BERNOULLI (1.7);
```

### 3.3 Example: cluster a vector search

```sql
WITH hits AS MATERIALIZED (
    SELECT id, node_id, content, embedding
    FROM documents
    ORDER BY embedding <=> $1
    LIMIT 200
), c AS (
    SELECT id, node_id, content, majorclust(embedding) OVER (ORDER BY id) AS m
    FROM hits
)
SELECT id, (m).cluster_id, (m).cluster_size, (m).share, left(content, 80)
FROM c
ORDER BY (m).cluster_id, (m).attraction DESC;
```

**Put `LIMIT` in the inner query.** PostgreSQL applies a `LIMIT` after the window function.
A `LIMIT` at the same level makes the function cluster the full table.

## 4. Work with the query planner

The function runs in a `WindowAgg` node above the user's query.
The planner is free to use HNSW, IVFFlat, BM25 or a filter below that node.
The extension needs no planner code.

A test build showed this plan on PostgreSQL 18.7 with pgvector 1.0.0:

```text
WindowAgg
  -> Subquery Scan
       -> Limit
            -> Index Scan using ..._hnsw_idx
```

`PARTITION BY` clusters each group separately.

## 5. Algorithm

### 5.1 Steps

1. Copy all vectors of the partition into one `f32` matrix.
2. Subtract the mean vector of the selection from each vector.
3. Normalize each vector to length 1. If the length is less than `1e-6`, the vector gets no edges.
4. Calculate the similarity of each pair as a dot product.
5. For each row, keep the `max_neighbors` strongest pairs at or above `threshold`.
6. Make the graph symmetric. An edge exists if either row kept it.
7. Give each row its own label.
8. Visit all rows in a fixed pseudo-random order. Give each row the label with the highest attraction.
9. Repeat step 8 until no label changes.
10. Number the clusters by size. Calculate the statistics.

Normalize the input vectors before step 2, because cosine similarity ignores length.

Special cases:

- If all vectors in the selection are identical, return one cluster. These rows have no edges, so `share` is NULL. Centring leaves only rounding errors in this case.
- Two different rows always give two clusters, because centring makes them opposite. Do not use the function on very small selections. The smallest selection in the tests had 50 rows.

### 5.2 Differences from the paper

| Paper | This extension | Reason |
|---|---|---|
| The sum includes all `p` in `D` | The sum excludes the row itself | A row has similarity 1 to itself. If the sum includes it, no label ever changes. |
| A tie selects a random cluster | The current label stays if it is in the tie. If not, the lowest label wins. | Random ties can prevent termination. |
| Raw similarity, `t = 0.3` | Centred similarity, `t = 2 x spread` | See section 6. |
| All edges at or above `t` | At most `max_neighbors` kept for each row | This limits the graph to `n x max_neighbors` edges. |

Store weights as integers (`round(similarity x 2^20)`).
Integer sums do not depend on the order of the additions.
With symmetric weights, each label change increases the total weight inside the clusters.
Thus the loop always stops. A limit of 200 passes is a second protection.
All runs with a recorded pass count stopped in 31 passes or fewer.

## 6. Use the embedding model's distribution

### 6.1 What the model can supply

An embedding model does not publish a similarity distribution.
You can measure it from a small random sample of the corpus.

In early tests, the spread after centring was approximately 0.09. The default threshold is `2 x 0.09 = 0.18`.

### 6.2 Which part comes from the model

The spread comes from the corpus. The mean comes from the selection.

The results of a vector search are all near the query.
Compared with the full corpus, they are all similar, and they become one cluster.
The mean of the selection removes the part that all results share.

The default threshold and the use of the selection mean were selected in early tests on data that is not in this repository. `docs/evaluation.md` has tests that you can repeat.

Later tests on public data changed two conclusions (`docs/evaluation.md`, `docs/paper-comparison.md`):

- `2 x spread` is an upper limit, not the best value. The fixed default of 0.18 was equal or better for six embedding models.
- Centring is not always better. On Reuters, raw similarity with 30 neighbours gave F 0.82, and centring gave 0.78. On top-200 search results, centring was better for five of six models. On top-100 results, it was worse for three.

### 6.3 What the distribution does not do

The distribution controls the number of edges. It does not remove the comparison of all pairs.
In the samples, 3% to 4% of random pairs were above `2 x spread`.
That is still a quadratic number of edges, so `max_neighbors` sets the hard limit.

## 7. Run time

`n` is the number of rows and `d` is the number of dimensions.

| Step | Cost |
|---|---|
| Similarity of all pairs | `n² x d` |
| One relabel pass | `n x max_neighbors` |

Measured time of the full query in PostgreSQL (one thread, 1024 dimensions, i9-13900HK):

| Selection | Time |
|---|---|
| Top 200 of a vector search | 6 ms |
| 2,000 rows | 0.16 s |
| 10,000 rows | 3.7 s |

The function compares each pair one time.

An earlier benchmark compared each pair two times. It shows the effect of threads and dimensions:

| Rows | Dimensions | 1 thread | 8 threads |
|---|---|---|---|
| 2,000 | 1024 | 0.27 s | not measured |
| 10,000 | 1024 | 7.0 s | 1.0 s |
| 10,000 | 256 | 1.4 s | 0.2 s |
| 30,000 | 1024 | not measured | 9.1 s |
| 30,000 | 256 | not measured | 1.9 s |

The quadratic method is sufficient for selections of 10,000 rows or fewer.

Controls:

- The setting `majorclust.max_rows` has a default of 10,000. A larger partition causes an error before the calculation.
- The function checks for a query cancel at least one time for each block of rows.
- `majorclust.threads` has a default of 4. It applies from 1000 rows. Only the thread of the backend calls PostgreSQL, and the other threads have all signals blocked.
- 10,000 vectors with 1024 dimensions use 39 MB. `work_mem` does not control this memory.

### Options for larger selections

Add these only when you need them. Do them in this sequence.

1. **Threads.** Done: `majorclust.threads`.
2. **Shorter vectors.** Use the first 256 of 1024 dimensions. This was 5 times faster. In an early test, F decreased by 0.04. The model must support shortened vectors.
3. **Approximate neighbours.** Group the rows first and compare only near groups. This is the only option that removes the quadratic cost. It is not tested.

The HNSW index of the table cannot supply the edges directly.
It finds neighbours in the full table, and most of them are not in the selection.

## 8. Implementation

### 8.1 Versions

| Item | Version |
|---|---|
| PostgreSQL | 19 (default) and 18 |
| pgvector | 1.0.0 |
| pgrx and cargo-pgrx | 0.20.1 |
| Rust | 1.99.1 or later |

### 8.2 Files

```text
Cargo.toml
pg_major_clust.control     requires = 'vector', superuser = true
Dockerfile                 stages dev, build and runtime, on the official pgvector image
docker-compose.yml         local PostgreSQL and embedding model
sample/                    500 labelled Wikipedia articles and their load scripts
src/lib.rs                 SQL function, setting, window API, pgvector data layout
src/cluster.rs             steps 2 to 10, pure Rust, no PostgreSQL calls, unit tests
tests/majorclust.sql       SQL tests
tests/lifecycle.sh         install, pgvector upgrade, dump, restore and removal
tests/sample.sql           quality check on the sample
```

### 8.3 Facts from the test build

- pgrx 0.20.1 has no bindings for `windowapi.h`. `src/lib.rs` declares the functions.
- Put each call to them inside `pg_sys::ffi::pg_guard_ffi_boundary`. The `#[pg_guard]` attribute on an `extern` block does not compile outside pgrx.
- PostgreSQL 19 accepts `IGNORE NULLS` for each window function that does not refuse it. The function calls `WinCheckAndInitializeNullTreatment` to refuse it.
- `extension_sql!` contains the `CREATE TYPE` and `CREATE FUNCTION ... WINDOW` statements.
- The Debian build needs `clang llvm libclang-dev libicu-dev postgresql-server-dev-19`.
- The control file must contain the `superuser` field.

### 8.4 Memory safety

- Detoast each vector, copy its values, then free the detoasted copy.
- Read the pgvector layout: 4-byte header, `int16` dimensions, `int16` unused, then `f32` values. Compare the dimensions with the data size before the copy.
- Keep the final results in the partition memory of the window function as plain data. PostgreSQL does not run Rust destructors when it frees that memory.
- Do not hold Rust values that need a destructor across a guarded PostgreSQL call that can fail.
- If you add threads, block all signals in them. Do not call PostgreSQL from them.

## 9. Delivery sequence

| Step | Result | Check |
|---|---|---|
| 1, done | `cluster.rs` with one thread | 8 unit tests pass. It gives the same labels as the Python prototype on 5 samples. |
| 2, done | `majorclust` window function | SQL tests pass in a throwaway container |
| 3 | `majorclust_spread` (optional: `docs/embedding-models.md` has plain SQL for it) | Same value as that SQL |
| 4, done | Docker image and local setup | `make lifecycle` passes on PostgreSQL 19 |
| 5, done | Threads, setting `majorclust.threads` | Same result with 1 and 8 threads |

## 10. Acceptance tests

1. Two separate groups of vectors give two clusters, if `max_neighbors` is larger than the groups.
2. The same input and order give the same result in 10 runs.
3. NULL embeddings, zero vectors, one row and zero rows do not cause a failure.
4. Mixed dimensions and a partition above `majorclust.max_rows` give a clear error.
5. A selection of identical vectors gives one cluster.
6. `PARTITION BY` gives the same result as separate queries.
7. A query cancel stops a 10,000-row calculation in less than 1 second.
8. A top-200 search on 1024-dimension vectors finishes the clustering in less than 100 ms.
9. On **new** samples, F is 0.80 or more for the full sample.

## 11. Open decision

Must version 1 also return the edge list (row A, row B, weight)? This specification returns statistics for each row only.

Decided 2026-12-25: the parameter `centering` controls the centring. The default stays 1.0, because the tests on public data show cases for both.
