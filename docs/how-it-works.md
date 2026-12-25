# How pg_major_clust works

A vector search returns a flat list. It does not tell you that 60 of the 200 hits are about one topic, 40 about another, and that three belong nowhere.

`majorclust()` adds that information. It is a window function: your query selects the rows, and each row comes back with a cluster ID and a few similarity statistics. You do not choose the number of clusters.

- [The algorithm](#the-algorithm)
- [A worked example](#a-worked-example)
- [Where it runs in a query](#where-it-runs-in-a-query)
- [From vectors to a graph](#from-vectors-to-a-graph)
- [Read the result](#read-the-result)
- [Differences from the paper](#differences-from-the-paper)
- [Cost and limits](#cost-and-limits)

Measured quality and run times are in [evaluation.md](evaluation.md).

## The algorithm

Benno Stein and Oliver Niggemann introduced MajorClust in [On the Nature of Structure and its Identification](https://doi.org/10.1007/3-540-46784-X_13) (1999). The extension implements it as described in:

> Benno Stein and Michael Busch. **Density-based Cluster Algorithms in Low-dimensional and High-dimensional Applications.** In: Stein, Meyer zu Eißen (Eds.), *Second International Workshop on Text-Based Information Retrieval (TIR 05)*, Fachberichte Informatik, pp. 45–56, University of Koblenz-Landau, 2005. [PDF (Webis)](https://downloads-cf.webis.de/publications/papers/stein_2005c.pdf)

Section 2.2 of the paper gives the principle:

> "maximum attraction wins": The algorithm starts by assigning each point in D its own cluster. Within the following re-labeling steps, a point adopts the same cluster label as the majority of its weighted neighbors.

Think of the rows as a graph. An edge connects two rows that are similar enough, and its weight is their similarity. The **attraction** of a cluster `C` on a row `q` is the sum of the weights between `q` and the members of `C`:

```text
attraction(q, C) = sum of weight(q, p)   for all rows p in C, p ≠ q, that share an edge with q
```

Each row in turn joins the cluster with the highest attraction. When no row changes its cluster, the result is ready.

## A worked example

Six rows, with these edges:

```mermaid
graph LR
    A((A)) ---|0.6| B((B))
    A ---|0.5| C((C))
    B ---|0.4| C
    C ---|0.6| D((D))
    D ---|0.7| E((E))
    D ---|0.5| F((F))
    E ---|0.6| F
```

At the start, each row is its own cluster, named after the row. The example visits the rows from A to F. The table shows the attraction of each cluster at the moment of the visit.

| Pass 1 | Attraction | Decision |
|---|---|---|
| A | **B 0.6**, C 0.5 | A joins B |
| B | **B 0.6** (from A), C 0.4 | B stays |
| C | **B 0.9** (A 0.5 + B 0.4), D 0.6 | C joins B |
| D | B 0.6 (from C), **E 0.7**, F 0.5 | D joins E |
| E | **E 0.7** (from D), F 0.6 | E stays |
| F | **E 1.1** (D 0.5 + E 0.6) | F joins E |

In pass 2 no row changes, so the algorithm stops with two clusters:

```mermaid
graph LR
    subgraph one [Cluster 1]
        A((A)) ---|0.6| B((B))
        A ---|0.5| C((C))
        B ---|0.4| C
    end
    subgraph two [Cluster 2]
        D((D)) ---|0.7| E((E))
        D ---|0.5| F((F))
        E ---|0.6| F
    end
    C -.-|0.6| D
```

Look at row C. Its strongest single neighbour is D (0.6), but A and B **together** attract it more (0.9). This is the difference between MajorClust and a rule that joins each row to its nearest neighbour.

The statistics come from the final graph:

| Row | `cluster_id` | `degree` | `attraction` | `share` | `next_cluster_id` | `next_attraction` |
|---|---|---|---|---|---|---|
| A | 1 | 2 | 1.1 | 1.00 | NULL | NULL |
| B | 1 | 2 | 1.0 | 1.00 | NULL | NULL |
| C | 1 | 3 | 0.9 | 0.60 | 2 | 0.6 |
| D | 2 | 3 | 1.2 | 0.67 | 1 | 0.6 |
| E | 2 | 2 | 1.3 | 1.00 | NULL | NULL |
| F | 2 | 2 | 1.1 | 1.00 | NULL | NULL |

C and D have a lower `share`, because they connect the two clusters.

## Where it runs in a query

```sql
SELECT id, (m).cluster_id, (m).share
FROM (
    SELECT id, majorclust(embedding) OVER (ORDER BY id) AS m
    FROM (
        SELECT id, embedding FROM items
        ORDER BY embedding <=> $1
        LIMIT 200
    ) hits
) c
ORDER BY 2, 3 DESC;
```

```mermaid
flowchart TD
    T[(Table with a pgvector column)] --> I["Index scan (HNSW or IVFFlat),<br/>filter, or full-text search"]
    I --> L["LIMIT 200 in the inner query"]
    L --> W["WindowAgg<br/>collects the partition"]
    W -->|first row: read all vectors| M["majorclust()<br/>clusters the partition once"]
    M -->|one result for each row| P[("Partition memory")]
    P -->|each row reads its own result| R["Rows with cluster_id,<br/>cluster_size, share, ..."]
```

Everything below `WindowAgg` is ordinary PostgreSQL. The planner is free to use any index, and the extension has no planner code.

- **Put `LIMIT` in the inner query.** PostgreSQL applies a `LIMIT` at the same level *after* the window function. The function then tries to cluster the full table.
- `PARTITION BY` clusters each group separately.
- `ORDER BY` inside `OVER` makes the result repeatable. See [Repeatable results](#repeatable-results).
- The frame clause (`ROWS BETWEEN ...`) has no effect. The function always uses the full partition.

## From vectors to a graph

MajorClust needs similarities, not vectors. This is what happens between the two:

```mermaid
flowchart TD
    A["Vectors of the partition"] --> B["Scale each vector to length 1"]
    B --> C["Subtract the mean vector<br/>of the partition"]
    C --> D["Scale to length 1 again"]
    D --> E["Compare each pair once:<br/>dot product = centred cosine similarity"]
    E --> F{"similarity ≥ threshold?"}
    F -->|no| X["No edge"]
    F -->|yes| G["Each row keeps its<br/>max_neighbors strongest pairs"]
    G --> H["Edge, if one of<br/>the two rows kept it"]
    H --> J["Each row starts<br/>as its own cluster"]
    J --> K["Visit all rows: move each row to the<br/>cluster with the highest attraction"]
    K --> N{"Did a row move?"}
    N -->|yes| K
    N -->|no| O["Number the clusters by size,<br/>calculate the statistics"]
```

### Centring

The results of a vector search are all close to the query, so they are also close to each other. On raw cosine similarity, many models then make nearly every pair look similar, and most rows become one cluster.

Subtracting the mean removes what all rows of the selection have in common. The remaining similarity shows how the rows differ *inside* this selection. It can be negative: such rows are further apart than average.

Centring is most useful for search results. On full collections, the limit of neighbours alone was often sufficient, and in one test better. See [paper-comparison.md](paper-comparison.md#what-this-shows).

Because of centring, the same row can be in different company in a different selection. Clusters describe the selection, not the table.

### `threshold`

Only pairs with a centred similarity at or above `threshold` get an edge. The threshold removes noise, meaning similarities that also occur between random texts.

How large this noise is depends on the embedding model and the corpus, so you measure it. Take a random sample of the corpus and centre it. The standard deviation of the similarity between the sampled rows is the **spread**. Twice the spread is the upper limit for a good threshold.

```mermaid
flowchart LR
    subgraph once ["Once for each embedding column"]
        S["Random sample<br/>of the corpus"] --> Z["Spread: standard deviation of<br/>the centred similarities"] --> T["threshold: at most 2 x spread"]
    end
    subgraph every ["In each query"]
        Q["Selected rows"] --> M["Centre on the mean<br/>of the selection"] --> G["Graph"]
    end
    T --> G
```

The default 0.18 comes from two embedding columns with a spread of about 0.09. [embedding-models.md](embedding-models.md) shows how to measure your own.

### `max_neighbors`

A threshold alone does not limit the number of edges, because a constant part of all pairs is above it. So each row keeps only its `max_neighbors` strongest pairs (default 30). An edge exists if at least one of the two rows kept it. A popular row can therefore have a `degree` above `max_neighbors`.

This parameter also controls the detail:

| Value | Effect |
|---|---|
| Lower | More and smaller clusters. A large group can split, because each row sees only a small part of it. |
| Higher | Fewer and larger clusters. Related topics can merge. |

In a test, a uniform group of 60 rows split into two clusters with 30 neighbours and stayed whole with 100. Start with the default, and increase it only if clusters look too small.

## Read the result

| Field | Meaning | Use |
|---|---|---|
| `cluster_id` | Clusters are numbered by size. 1 is the largest. | Group the rows |
| `cluster_size` | Number of rows in the cluster | `1` identifies an outlier |
| `degree` | Number of edges of the row | `0`: nothing similar in this selection |
| `attraction` | Sum of the weights to the row's own cluster | The highest value represents the cluster best |
| `share` | `attraction` divided by the sum of all weights of the row | A low value: the row is between clusters |
| `next_cluster_id` | The other cluster with the highest attraction | Find related clusters |
| `next_attraction` | Attraction of that cluster | Sum it for each pair of clusters to see how strongly they are related |

- `share` is NULL if the row has no edges.
- `next_cluster_id` and `next_attraction` are NULL if all edges stay inside the row's own cluster.
- The whole result is NULL if the embedding is NULL.
- `attraction` is a sum. It grows with the cluster size, so compare it inside one cluster only.
- Cluster IDs are valid for one query result. Cluster 1 of today is not cluster 1 of tomorrow.

## Differences from the paper

| Paper | This extension | Reason |
|---|---|---|
| The sum includes all points in D | The row itself does not count | A row has similarity 1 to itself. At the start no neighbour attracts it more than that, so no label would ever change. |
| If several clusters have the same attraction, one is chosen randomly | The current cluster stays if it is one of them. If not, the lowest label wins. | Random choices give different results and can prevent the end of the loop. |
| Similarity from 0 to 1, typical threshold 0.3 | Centred cosine similarity, threshold 0.18 (at most 2 x spread) | On raw similarities of modern embeddings, large parts of the data merged into one cluster. See [evaluation.md](evaluation.md). |
| All pairs at or above the threshold are edges | At most `max_neighbors` kept for each row | Limits the graph to `rows x max_neighbors` edges |

### The loop always ends

Weights are stored as integers (`similarity x 2^20`, rounded). A row moves only if the new cluster attracts it *more* than the current one. Each move therefore increases the total weight inside the clusters. That total has an upper limit, so the moves must end. As a second protection, the code stops after 200 passes.

The result is a local optimum: no single row wants to move. It is not guaranteed to be the best possible division.

### Repeatable results

There is no random number in the result. The rows are visited in a shuffled order, but the shuffle always uses the same start value.

The order depends on the row's position in the partition, not on its ID. The same rows in a **different order** can give slightly different clusters. Use `OVER (ORDER BY id)` with a unique column to get the same result each time.

## Cost and limits

| Step | Cost |
|---|---|
| Compare all pairs | rows² x dimensions |
| One pass of the loop | rows x `max_neighbors` |

The comparison takes most of the time, and it grows with the **square** of the rows: 10 times the rows take about 100 times as long. The calculation uses one thread. It checks for a query cancel regularly, so `statement_timeout` and Ctrl+C work.

- **Rows.** `majorclust.max_rows` (default 10,000) stops a larger partition with an error before the calculation starts. You can set it up to 100,000 in a session. The function is made for selections, not for tables with millions of rows.
- **Memory.** All vectors of the partition are copied: rows x dimensions x 4 bytes, which is 41 MB for 10,000 rows with 1024 dimensions. The graph comes on top of that. `work_mem` does not limit this memory.
- **Type.** The input is pgvector's `vector`. `halfvec`, `sparsevec` and `bit` are not supported.
- **Parameters.** This page describes the defaults: cosine similarity with centring. The parameters `similarity`, `centering` and `dimensions` change them, see [usage.md](usage.md#similarity-centring-and-dimensions). All parameters are read from the first row of the partition.

Special cases:

| Input | Result |
|---|---|
| NULL embedding | NULL. The row does not influence the others. |
| Zero vector | A cluster of one row, because it has no direction |
| All vectors identical | One cluster with `degree` 0 and `share` NULL |
| Two different rows | Always two clusters, because centring makes them opposite |
| Very few rows | Not tested. The smallest selection in the quality tests had 50 rows, and the mean of a small selection says little. |
| Different dimensions in one partition | Error |

## Restarts

The loop visits the rows in a fixed pseudo-random order. With `restarts => N`, it runs for N different orders on the same graph. The function keeps the result with the highest *expected density* (Stein, Meyer zu Eißen and Wißbrock, 2003, see [CREDITS.md](../CREDITS.md)):

```text
theta   = ln(weight of all edges) / ln(number of rows)
density = sum over clusters of  (cluster size / number of rows) x (weight inside) / (cluster size ^ theta)
```

The paper also adds the number of rows to each sum of weights: to all edges, and to the inside of each cluster. This extension adds only the edge weights. So its density values are not the values of the paper. We did not measure if the paper's form selects a better result.

The sum of the weights inside the clusters cannot be used for this choice, because it is highest for one large cluster.

## Where to find it in the code

| File | Content |
|---|---|
| [`src/cluster.rs`](../src/cluster.rs) | The algorithm in plain Rust without PostgreSQL calls: `prepare`, `neighbors`, `relabel`, `summarize` |
| [`src/lib.rs`](../src/lib.rs) | The SQL declaration, the setting and the window function |
