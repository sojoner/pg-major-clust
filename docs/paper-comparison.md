# Is the clustering optimal, and does it match the paper?

Short answers:

- **Globally optimal: no.** Nobody can prove this for MajorClust. It is a heuristic, and the paper does not claim more.
- **Locally optimal: yes, and you can check it for each result.** No single row is attracted more by another cluster.
- **Performance of the paper: higher with embeddings (F 0.78 against 0.72), not reached with the word vectors of the paper (F 0.57).** The paper leaves out details, so this is a comparison and not an exact reproduction.

The paper is: Benno Stein and Michael Busch, [Density-based Cluster Algorithms in Low-dimensional and High-dimensional Applications](https://downloads-cf.webis.de/publications/papers/stein_2005c.pdf), 2005. The experiment is in section 3.2.

## What "optimal" can mean

### Local optimum: provable

A row moves only if another cluster attracts it more than its own cluster. The weights are symmetric, so each move increases the total weight inside the clusters. This total has an upper limit and the weights are integers, so the moves must end. At the end, no single row can improve its attraction by a move.

The loop also stops after 200 passes. Only then could a row still want to move. The runs so far needed 31 passes or fewer.

Each result contains its own evidence. This query must return 0:

```sql
SELECT count(*)
FROM (SELECT majorclust(embedding) OVER (ORDER BY page_id) AS m FROM articles) c
WHERE (m).next_attraction > (m).attraction + 1e-9;
```

In the experiment below, it was 0 in all 60 runs with 1,000 rows each.

### Global optimum: the wrong target

The total weight inside the clusters has a simple maximum: one cluster with all rows. So the best value of this sum is not the best clustering. The algorithm is useful because it stops at a local optimum before that.

*Modularity* is a common score for the clusters of a graph that does not have this problem. The Louvain algorithm searches for a high modularity. MajorClust does not, but it comes close on the same graph (tf-idf vectors, `t = 0.3`):

| Draw | MajorClust | Louvain | Topics chosen by people |
|---|---|---|---|
| 0 | 0.777 | 0.794 | 0.718 |
| 1 | 0.785 | 0.810 | 0.726 |
| 2 | 0.777 | 0.800 | 0.737 |
| 3 | 0.780 | 0.803 | 0.734 |
| 4 | 0.790 | 0.804 | 0.736 |

MajorClust reaches 97% to 98% of Louvain. Louvain is a heuristic too, so this is not a proof.
The last column is important: the topics chosen by people have the **lowest** score. A better graph score does not mean better topics.

### Agreement with known topics: measurable

The F-measure compares the clusters with topics that people assigned. 1 is a perfect match. This is the measure of the paper, and it needs labelled data.

## The experiment of the paper

The paper uses Reuters-21578: 10 topics with 100 documents each, where each document has only one topic. The documents become tf-idf word vectors. MajorClust reaches **F = 0.72**. The paper calls values above 0.7 "certainly good".

We repeated this with five random draws:

| Method | Vectors | Mean F | Min to max | Clusters |
|---|---|---|---|---|
| **MajorClust, published in the paper** | tf-idf | **0.72** | | |
| Rule of the paper, `t = 0.3` | tf-idf | 0.46 | 0.43 to 0.48 | 308 |
| Rule of the paper, `t = 0.15` | tf-idf | 0.66 | 0.62 to 0.72 | 70 |
| `majorclust()`, default settings | tf-idf | 0.57 | 0.52 to 0.60 | 153 |
| k-means, with the correct number of clusters given | tf-idf | 0.72 | 0.66 to 0.77 | 10 |
| Rule of the paper, `t = 0.3` | embeddings | 0.18 | 0.18 to 0.18 | 1 |
| Raw similarity, `t = 0.3`, at most 30 neighbours | embeddings | 0.82 | not recorded | 14 |
| **`majorclust()`, default settings** | embeddings | **0.78** | 0.75 to 0.82 | 19 |
| `majorclust()`, `0.22, 100` (best of 6 settings) | embeddings | 0.82 | 0.78 to 0.84 | 16 |
| k-means, with the correct number of clusters given | embeddings | 0.82 | 0.77 to 0.86 | 10 |

`majorclust()` and the row with 30 raw neighbours ran in PostgreSQL 19. The rule of the paper and k-means ran in Python. The embeddings come from `qwen3-embedding:0.6b`.

```mermaid
xychart-beta
    title "Mean F-measure, Reuters-21578 (10 topics x 100 documents)"
    x-axis ["Published 2005", "Ours, tf-idf", "Paper rule, embed.", "Ours, embed.", "k-means, embed."]
    y-axis "F-measure" 0 --> 1
    bar [0.72, 0.57, 0.18, 0.78, 0.82]
```

### What this shows

1. **The limit of neighbours is the change that makes embeddings work here.** The original rule puts all 1,000 documents into one cluster, because about 35% of all pairs have a raw similarity above 0.3. That is approximately 345 edges for each document, and only 100 documents share its topic. With `max_neighbors = 30`, the same raw similarities give 0.82.
   **Centring did not help in this experiment:** 0.78 with it, 0.82 without it. It helps for the results of a vector search with some models, where all rows are similar. See [search results](evaluation.md#search-results).
2. **The better result comes from the embeddings, not from a better algorithm.** On tf-idf vectors, the default settings are worse than the published value.
3. **We did not reproduce 0.72 with the rule of the paper.** At `t = 0.3` most documents stay alone. The paper does not name its 10 topics or its exact tf-idf formula. We used the 10 largest topics.
4. **k-means is slightly better, but it knows the answer to one question.** It was given the correct number of clusters. `majorclust()` finds 19, because it splits some topics. For example, it splits `sugar` and `ship` into two clusters each.
5. **Twice the spread is not a universal rule.** On tf-idf vectors it gives a threshold of 0.316 and F 0.37, which is worse than the default. For dense embeddings it is an upper limit, see [embedding-models.md](embedding-models.md#step-3-set-the-threshold).

### The influence of the row order

The result depends a little on the order of the rows. 20 random orders of the first draw gave F from 0.78 to 0.85, with a mean of 0.81. A fixed `ORDER BY` with a unique column makes the result repeatable, but it does not select the best order.

## Limits

- The five draws come from the same pool of 130 documents for each topic. They share many documents, so the real variation is larger than the table shows.
- The embedding model is from 2025 and Reuters-21578 is public. The model may have seen these texts during its training.
- The settings `0.22, 100` were selected on this data. Do not read 0.82 as the expected quality on your data.
- The paper also compares run times on two-dimensional data. We did not repeat that part.
- One embedding model was used here. For other models, see [evaluation.md](evaluation.md).

## Repeat it

```bash
make sample              # installs the extension and downloads the embedding model
eval/reuters/run.sh      # downloads the corpus, then prints all numbers of this page
```

The first run embeds about 1,600 documents, which takes several minutes on a CPU. Later runs use the saved embeddings.
[`reuters.py`](../eval/reuters/reuters.py) prepares the data and the baselines, and [`score.sql`](../eval/reuters/score.sql) runs `majorclust()`.
The corpus is for research. The script downloads it from the [UCI repository](https://archive.ics.uci.edu/dataset/137/reuters+21578+text+categorization+collection), and this project does not contain it.
