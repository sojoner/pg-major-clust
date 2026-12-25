# Use pg_major_clust in a RAG application

A RAG application searches for rows and gives them to a language model. `majorclust()` shows which topics are in the search result. It runs after the search, so it works with each search method: BM25, vector, filters, or a mix.

This page uses [irdb](https://github.com/sojoner/irdb): PostgreSQL 18 with `pg_search` (BM25), pgvector and Apache AGE.

```mermaid
flowchart LR
    Q[Question] --> B[BM25 search]
    Q --> V[Vector search]
    B --> F[Rank fusion]
    V --> F
    F --> M["majorclust()"]
    M --> P[Select rows for the prompt]
```

## Setup

```bash
make image PG_MAJOR=18
docker build -t irdb-majorclust -f examples/irdb.Dockerfile examples
```

Then load a table with a BM25 index and an HNSW index, and run [`examples/rag_hybrid.sql`](../examples/rag_hybrid.sql). It creates two functions:

- `hybrid_search(query, query_embedding, pool)`: BM25 and vector search, merged with reciprocal rank fusion.
- `hybrid_clusters(...)`: the same rows with their cluster, with threshold 0.10.

## Three ways to use the clusters

**Show the topics.** Group the result and give each group a heading in the prompt or in the user interface:

```sql
SELECT cluster_id, cluster_size, (array_agg(a.title ORDER BY c.rank))[1:3] AS best_hits
FROM hybrid_clusters($1, $2) c JOIN articles a USING (page_id)
GROUP BY 1, 2
ORDER BY min(c.rank);
```

**Focus on one topic.** Use only the cluster with the highest sum of scores:

```sql
WITH c AS (SELECT * FROM hybrid_clusters($1, $2)),
best AS (SELECT cluster_id FROM c GROUP BY 1 ORDER BY sum(score) DESC LIMIT 1)
SELECT page_id FROM c JOIN best USING (cluster_id) ORDER BY rank LIMIT 10;
```

**Cover more topics.** Take the best row of each cluster, then the second row of each, and so on. Use a small pool:

```sql
WITH c AS (
    SELECT *, row_number() OVER (PARTITION BY cluster_id ORDER BY rank) AS turn
    FROM hybrid_clusters($1, $2, 50)
)
SELECT page_id FROM c ORDER BY turn, rank LIMIT 10;
```

Put filters (price, date, permissions) into both searches inside `hybrid_search`, so that the pool keeps its size. We did not test filters.

## What we measured

500 labelled Wikipedia articles with 10 topics, `qwen3-embedding:0.6b`, 30 queries. 20 queries ask for one topic. 10 queries are broad, for example "Victoria".

### The search method

| Candidates | Top 10 with the asked topic | Top 100: ARI, default | Top 100: ARI, threshold 0.10 | Clusters, default and 0.10 |
|---|---|---|---|---|
| BM25 | 0.88 | 0.43 | 0.59 | 14.1 and 6.7 |
| Vector | 0.96 | 0.46 | 0.77 | 16.2 and 5.4 |
| Hybrid (rank fusion) | 0.94 | 0.47 | 0.77 | 16.1 and 5.5 |

ARI shows how well the clusters agree with the known topics. 1 is perfect. Use threshold 0.10 for search results from all three methods.

### The way to select 10 rows (hybrid)

| Selection | Pool and threshold | Topics for a broad query | Top 10 with the asked topic |
|---|---|---|---|
| Plain rank order | any | 3.5 | 0.94 |
| Focus on one cluster | 100, 0.10 | 1.1 | **0.97** |
| One row of each cluster in turn | 50, 0.18 | 4.4 | 0.88 |
| One row of each cluster in turn | 50, 0.10 | **4.5** | 0.80 |
| One row of each cluster in turn | 100, 0.10 | 6.4 | 0.38 |

**Do not take one row of each cluster from a large pool.** About half of the top 100 rows are not about the question. Clustering gives these rows their own clusters, and they then take places in the top 10.

Keep plain rank order as the default. Use "focus" for questions with one clear subject, and "cover more topics" for open questions.

## Limits

- The data are small and easy: the search alone is correct for 9 of 10 rows. 30 queries are few.
- We measured the selected rows, not the answers of a language model.
- We did not test the graph search of Apache AGE together with the clusters.
- A cluster number is valid in one result only. Do not store it as a permanent label.
