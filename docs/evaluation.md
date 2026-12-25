# Evaluation

This page shows test runs of `majorclust()` in PostgreSQL. All cluster results on this page come from the extension itself.

**Short answer**

- The default settings found the 10 known topics with six embedding models from six vendors. The F-measure was 0.94 to 0.96, where 1.00 is best.
- The threshold rule of the [paper](how-it-works.md) (raw cosine similarity, 0.3) put all rows in one cluster for three of the six models. With `majorclust()`, one default works for all six.
- `2 x spread` is an **upper limit** for the threshold, not the best value. Lower values were as good or better. Higher values quickly broke the clusters into pieces.
- A top-200 search result takes about 4 ms to read and cluster. 10,000 rows take about 3 seconds.

## Setup

| Item | Value |
|---|---|
| Database | PostgreSQL 19, pgvector 1.0.0, in Docker |
| Extension | `pg_major_clust` 0.0.1, one thread |
| Hardware | Intel Core i9-13900HK laptop processor |
| Models | Ollama 0.40.21, in Docker |
| Data | [`sample/articles.tsv`](../sample/articles.tsv): the introductions of 500 Wikipedia articles, 50 for each of 10 topics |

The topics are album, asteroid, film, football, mountain, rail, river, school, species and village. They come from the Wikipedia categories. The extension never sees them.

Other programs also ran on this machine. Quality results do not depend on that. Run times do.

```mermaid
flowchart LR
    A[500 articles] --> B[Embedding model]
    B --> C[(vector column)]
    C --> D["majorclust() OVER ()"]
    D --> E[Cluster IDs]
    A --> F[Known topics]
    E --> G[F-measure]
    F --> G
```

### How to read the tables

The **F-measure** compares clusters with topics. For each topic, we take the cluster that matches best. The score of a topic is high if the cluster contains most of the topic and little else. The result is the mean over all topics. One cluster for everything gives 0.18 on this sample.

A cell such as `0.96 (11/0)` means: F-measure 0.96, 11 clusters, 0 of them with only one row (outliers).

The **spread** is the standard deviation of the similarity between pairs of rows, after the mean vector is subtracted. The [model guide](embedding-models.md#step-2-measure-the-spread) has the SQL.

## A test run

This is the result for `qwen3-embedding:0.6b` with the default settings. The representatives are the rows with the highest `attraction`.

| Cluster | Rows | Main topic | Share of topic | Representatives |
|---|---|---|---|---|
| 1 | 57 | rail | 86% | Seaford railway station, Melbourne; Tianbei station; Shari'ati Metro Station (Isfahan) |
| 2 | 52 | river | 96% | Coldwater River (Mississippi); Nanticoke River; River Worth |
| 3 | 51 | mountain | 98% | Piz Bernina; Chomolhari Kang; Blanca Peak |
| 4 | 50 | album | 100% | Double Take (Freddie Hubbard and Woody Shaw album); The Marshall Mathers LP; New Tattoo |
| 5 | 50 | film | 100% | Illusion (2004 film); Black Mama White Mama; Shoot the Moon |
| 6 | 50 | school | 100% | Philadelphia Mennonite High School; Notre Dame High School (Toronto); Bolton High School (Connecticut) |
| 7 | 49 | species | 100% | Caloptilia cuculipennella; Copelatus scaphites; Agrotis chretieni |
| 8 | 49 | football | 100% | Víctor Ibáñez; Hakim Mesbahi; Bertrand Traoré |
| 9 | 42 | village | 93% | Wielisławice, West Pomeranian Voivodeship; Piotrówek, Wrocław County; Brzeziny, Kościan County |
| 10 | 37 | asteroid | 100% | 6239 Minos; 22740 Rayleigh; 2228 Soyuz-Apollo |
| 11 | 13 | asteroid | 100% | NGC 3193; NGC 97; NGC 1637 |

Clusters 10 and 11 share one label, but cluster 11 contains galaxies. The label was too coarse, and the clusters show it. This also means that an F-measure of 1.00 is not a realistic target here.

## Does one threshold fit all models?

### The models give very different raw similarities

| Model | Dimensions | Raw mean | Raw SD | Pairs with raw similarity of 0.3 or more | Spread | 2 x spread |
|---|---|---|---|---|---|---|
| `qwen3-embedding:0.6b` | 1024 | 0.175 | 0.084 | 8.1% | 0.095 | 0.191 |
| `embeddinggemma:300m` | 768 | 0.123 | 0.083 | 4.4% | 0.090 | 0.180 |
| `nomic-embed-text:v1.5` | 768 | 0.464 | 0.065 | 99.9% | 0.106 | 0.213 |
| `mxbai-embed-large:335m` | 1024 | 0.332 | 0.072 | 64.5% | 0.095 | 0.191 |
| `all-minilm:33m` | 384 | 0.056 | 0.106 | 3.2% | 0.107 | 0.215 |
| `granite-embedding:30m` | 384 | 0.465 | 0.057 | 100.0% | 0.099 | 0.199 |

The raw mean goes from 0.06 to 0.47. A fixed raw threshold cannot fit all of these models. After the mean is subtracted, the spread is almost the same for all of them: 0.090 to 0.107. That is why one default threshold can work.

### Results for all 500 articles

| Model | Paper: raw, 0.3, all edges | Raw, 0.3, 30 neighbours | **Default: centred, 0.18, 30 neighbours** | Centred, 2 x spread, 30 neighbours |
|---|---|---|---|---|
| `qwen3-embedding` | 0.97 (10/0) | 0.97 (10/0) | **0.96 (11/0)** | 0.95 (11/0) |
| `embeddinggemma` | 0.89 (21/5) | 0.89 (21/5) | **0.96 (11/0)** | 0.96 (11/0) |
| `nomic-embed-text` | 0.18 (1/0) | 0.98 (10/0) | **0.96 (11/0)** | 0.91 (13/0) |
| `mxbai-embed-large` | 0.18 (1/0) | 0.96 (10/0) | **0.96 (11/0)** | 0.95 (12/0) |
| `all-minilm` | 0.79 (44/19) | 0.79 (44/19) | **0.94 (11/0)** | 0.94 (11/0) |
| `granite-embedding` | 0.18 (1/0) | 0.96 (10/0) | **0.96 (11/0)** | 0.96 (11/0) |

What this shows:

- The paper's threshold works for some models and fails for others. The paper used word-based vectors, not neural embeddings.
- The limit of 30 neighbours alone already repairs the collapse into one cluster on this sample. It does not repair the loss for `all-minilm` and `embeddinggemma`, and it does not repair [search results](#search-results).
- The default is the only column with 0.94 or more for all models.

### Is `2 x spread` the right rule?

The default of 0.18 comes from the rule `2 x spread` on earlier data (see [Earlier tests](#earlier-tests)). This is the first test on other models. We ran each model with multiples of its own spread:

| Threshold | `qwen3` | `gemma` | `nomic` | `mxbai` | `minilm` | `granite` | Mean F | Worst F |
|---|---|---|---|---|---|---|---|---|
| 0.5 x spread | 0.96 | 0.97 | 0.97 | 0.95 | 0.95 | 0.97 | 0.962 | 0.95 |
| 1 x spread | 0.96 | 0.97 | 0.97 | 0.95 | 0.95 | 0.97 | 0.962 | 0.95 |
| 1.5 x spread | 0.96 | 0.97 | 0.96 | 0.96 | 0.95 | 0.97 | 0.962 | 0.95 |
| **2 x spread** | 0.95 | 0.96 | 0.91 | 0.95 | 0.94 | 0.96 | **0.946** | **0.91** |
| 2.5 x spread | 0.90 | 0.91 | 0.86 | 0.84 | 0.83 | 0.91 | 0.875 | 0.83 |
| 3 x spread | 0.63 | 0.65 | 0.68 | 0.66 | 0.63 | 0.62 | 0.644 | 0.62 |
| 4 x spread | 0.28 | 0.36 | 0.38 | 0.27 | 0.25 | 0.24 | 0.297 | 0.24 |

```mermaid
xychart-beta
    title "Mean F-measure of six models"
    x-axis "Threshold as a multiple of the spread" ["0.5", "1", "1.5", "2", "2.5", "3", "3.5", "4"]
    y-axis "F-measure" 0 --> 1
    line [0.962, 0.962, 0.962, 0.946, 0.875, 0.644, 0.454, 0.297]
```

**The rule holds as a limit, but not as an optimum.** All six models are good up to about 2 x spread, and all six fall quickly after that. The position of this edge transfers between models. But `2 x spread` is already close to the edge, and 1 to 1.5 x spread was slightly better.

A second check used 20 random selections of 300 articles for each model. The fixed default of 0.18 had the same or a better mean F-measure than `2 x spread` for all six models. The largest difference was 0.971 against 0.938 for `nomic-embed-text`.

The same models with fixed thresholds:

| Threshold | 0.05 | 0.10 | 0.15 | **0.18** | 0.20 | 0.25 | 0.30 | 0.40 |
|---|---|---|---|---|---|---|---|---|
| Mean F | 0.962 | 0.962 | 0.962 | **0.957** | 0.940 | 0.826 | 0.635 | 0.299 |
| Worst F | 0.95 | 0.95 | 0.95 | **0.94** | 0.90 | 0.70 | 0.51 | 0.22 |

A threshold that is too low does little damage, because `max_neighbors` still limits the graph. Without that limit, 0.5 x spread fell to a worst F of 0.81.

### The spread depends on the rows that you measure

This sample has the same number of articles for each topic. It is not a random part of a real collection. We measured the spread again on parts of the sample. Each value is a mean over 10 combinations of topics:

| Model | 1 topic | 2 topics | 5 topics | 10 topics |
|---|---|---|---|---|
| `qwen3-embedding` | 0.096 | 0.147 | 0.114 | 0.095 |
| `embeddinggemma` | 0.098 | 0.145 | 0.111 | 0.090 |
| `nomic-embed-text` | 0.108 | 0.172 | 0.131 | 0.106 |
| `mxbai-embed-large` | 0.099 | 0.144 | 0.114 | 0.095 |
| `all-minilm` | 0.112 | 0.159 | 0.127 | 0.107 |
| `granite-embedding` | 0.096 | 0.152 | 0.119 | 0.099 |

With few different topics, the spread also measures the distance between the topics. Two topics would give `2 x spread` of about 0.29 to 0.34. The table above shows what 0.30 does to the full sample. So measure the spread on a broad, random sample.

## Settings and input

### Shortened vectors

We kept the first dimensions of each vector and normalized it again. The threshold is the default 0.18.

| Model | Full | 512 | 256 | 128 | 64 |
|---|---|---|---|---|---|
| `qwen3-embedding` (1024) | 0.96 | 0.97 | 0.96 | 0.95 | 0.92 |
| `embeddinggemma` (768) | 0.96 | 0.97 | 0.96 | 0.97 | 0.88 |
| `nomic-embed-text` (768) | 0.96 | 0.93 | 0.98 | 0.97 | 0.95 |
| `mxbai-embed-large` (1024) | 0.96 | 0.94 | 0.94 | **0.80** | **0.53** |

256 dimensions lost at most 0.02 on this sample. `mxbai-embed-large` lost much more below 256. Its spread rose from 0.095 to 0.151 at 64 dimensions, and different topics joined. There, `2 x spread` was better than the default: 0.90 instead of 0.80 for 128 dimensions, and 0.74 instead of 0.53 for 64.

### Text before the input

Some models expect a fixed text before each input, for example `clustering: `.

| Model and text | Spread | Default 0.18 | 1.5 x spread | 2 x spread |
|---|---|---|---|---|
| `qwen3`, none | 0.095 | 0.96 (11/0) | 0.96 (11/0) | 0.95 (11/0) |
| `qwen3`, instruction "Identify the topic of the given text" | 0.243 | **0.99 (10/0)** | 0.98 (12/1) | 0.98 (15/3) |
| `gemma`, none | 0.090 | 0.96 (11/0) | 0.97 (11/0) | 0.96 (11/0) |
| `gemma`, `title: none \| text: ` | 0.093 | 0.97 (11/0) | 0.98 (11/0) | 0.95 (12/0) |
| `gemma`, `task: clustering \| query: ` | 0.153 | 0.97 (11/0) | 0.97 (11/0) | 0.91 (15/1) |
| `nomic`, none | 0.106 | 0.96 (11/0) | 0.96 (11/0) | 0.91 (13/0) |
| `nomic`, `search_document: ` | 0.106 | 0.97 (11/0) | 0.97 (11/0) | 0.97 (13/1) |
| `nomic`, `clustering: ` | 0.134 | 0.96 (11/0) | 0.96 (11/0) | 0.92 (14/0) |

The special text changed the spread much more than it changed the result. The instruction for `qwen3` gave a small gain. The other differences are too small to matter on 500 rows.

### Two formats in one column

Here, every second article used another format or another model.

| Rows from A | Rows from B | F-measure | Clusters with rows from A **and** B |
|---|---|---|---|
| `qwen3` | `qwen3` | 0.96 | 11 of 11 |
| `qwen3` | `qwen3` with instruction | 0.76 | 2 of 18 |
| `qwen3` | `mxbai` (also 1024 dimensions) | 0.69 | **0 of 17** |
| `gemma`, `task: clustering` | `gemma`, `title: none` | 0.71 | **0 of 20** |
| `nomic`, `clustering: ` | `nomic`, `search_document: ` | 0.93 | 10 of 12 |

PostgreSQL gives no error, because the dimensions are equal. The clusters then show the format and not only the topic.

### `max_neighbors`

| Model | 5 | 10 | 20 | **30** | 50 | 100 | 1000 |
|---|---|---|---|---|---|---|---|
| `qwen3-embedding` | 0.67 (36/0) | 0.83 (19/0) | 0.94 (12/0) | **0.96 (11/0)** | 0.96 (11/0) | 0.96 (11/0) | 0.96 (11/0) |
| `embeddinggemma` | 0.60 (41/0) | 0.79 (19/0) | 0.94 (12/0) | **0.96 (11/0)** | 0.96 (11/0) | 0.96 (11/0) | 0.96 (11/0) |
| `nomic-embed-text` | 0.65 (40/0) | 0.80 (20/0) | 0.93 (12/0) | **0.96 (11/0)** | 0.98 (10/0) | 0.98 (10/0) | 0.98 (10/0) |
| `mxbai-embed-large` | 0.61 (44/0) | 0.78 (24/0) | 0.94 (12/0) | **0.96 (11/0)** | 0.95 (12/0) | 0.95 (12/0) | 0.95 (12/0) |
| `all-minilm` | 0.66 (37/0) | 0.88 (17/0) | 0.94 (12/0) | **0.94 (11/0)** | 0.96 (10/0) | 0.96 (10/0) | 0.96 (10/0) |
| `granite-embedding` | 0.59 (47/0) | 0.83 (22/0) | 0.95 (11/0) | **0.96 (11/0)** | 0.97 (10/0) | 0.97 (10/0) | 0.97 (10/0) |

Small values split the topics into parts. Above 30, little changes here, because each topic has only 50 rows.

## Search results

We used 50 articles as queries and clustered the 100 or 200 nearest articles. The spread comes from all 500 articles. Each cell shows the mean F-measure, the mean number of clusters, and the size of the largest cluster as a share of all rows.

**Top 200 of 500**

| Model | Paper: raw, 0.3, all edges | Raw, 0.3, 30 neighbours | **Default** |
|---|---|---|---|
| `qwen3-embedding` | 0.83, 7.7, 34% | 0.85, 7.9, 31% | **0.91, 12.2, 21%** |
| `embeddinggemma` | 0.90, 18.0, 23% | 0.90, 18.0, 23% | **0.88, 14.4, 19%** |
| `nomic-embed-text` | 0.25, 1.0, 100% | 0.66, 4.1, 42% | **0.92, 11.0, 22%** |
| `mxbai-embed-large` | 0.25, 1.0, 100% | 0.57, 3.4, 54% | **0.84, 13.2, 21%** |
| `all-minilm` | 0.80, 24.8, 26% | 0.80, 24.8, 26% | **0.90, 10.3, 24%** |
| `granite-embedding` | 0.26, 1.0, 100% | 0.66, 4.1, 44% | **0.91, 11.0, 23%** |

**Top 100 of 500**

| Model | Paper: raw, 0.3, all edges | Raw, 0.3, 30 neighbours | **Default** |
|---|---|---|---|
| `qwen3-embedding` | 0.75, 4.9, 61% | 0.75, 4.9, 60% | **0.70, 17.1, 21%** |
| `embeddinggemma` | 0.87, 11.9, 45% | 0.87, 11.9, 45% | **0.71, 17.9, 21%** |
| `nomic-embed-text` | 0.41, 1.0, 100% | 0.54, 1.6, 79% | **0.77, 11.4, 27%** |
| `mxbai-embed-large` | 0.39, 1.0, 100% | 0.49, 1.5, 81% | **0.68, 14.9, 22%** |
| `all-minilm` | 0.79, 14.8, 48% | 0.79, 14.8, 48% | **0.76, 11.1, 28%** |
| `granite-embedding` | 0.41, 1.0, 100% | 0.54, 1.6, 76% | **0.73, 14.3, 25%** |

The rows of a search result are all near the query, so they are all similar to each other. A raw threshold then finds one large cluster for many models. `majorclust()` subtracts the mean of the selection, so the differences inside the result remain.

This has a price. In a top-100 result, about half of the rows have the topic of the query. The default splits this half into smaller groups, for example into 17 clusters in total for `qwen3-embedding`. For three models, the raw threshold matched the known topics better on top 100. If you want to see the parts of one topic, the default does that. If you want one cluster for each broad topic, select more rows.

## Run time

These vectors are **synthetic**: 50 random centres plus noise. They measure the time only, not the quality. The values are the best of 2 to 5 runs, in milliseconds. "Read" is the same query without `majorclust()`.

| Rows | Read, 1024 dimensions | With `majorclust()` | Read, 256 dimensions | With `majorclust()` |
|---|---|---|---|---|
| 200 | 0.9 | 4.1 | 0.6 | 1.3 |
| 500 | 2.1 | 10.4 | 1.4 | 4.8 |
| 1,000 | 4.2 | 39.5 | 2.5 | 14.8 |
| 2,000 | 9.7 | 124 | 6.6 | 55.9 |
| 5,000 | 25.4 | 757 | 17.5 | 300 |
| 10,000 | 50.6 | 3,229 | 35.9 | 1,139 |

The time increases with the square of the number of rows. When other programs used the processor at the same time, one run with 10,000 rows took 11.7 seconds. The setting `majorclust.max_rows` stops selections above 10,000 rows.

`majorclust()` also works directly above an HNSW index scan. This is the plan for a top-200 search, shortened:

```text
WindowAgg (actual rows=200.00 loops=1)
  ->  Subquery Scan on h (actual rows=200.00 loops=1)
        ->  Limit (actual rows=200.00 loops=1)
              ->  Index Scan using synthetic_embedding_idx on synthetic (actual rows=200.00 loops=1)
```

We set `enable_seqscan = off` for this plan, because 10,000 rows are few and the planner can select a sequential scan.

**Check the number of rows from the index.** pgvector 1.0.0 continues the index scan until it finds 200 rows. With `hnsw.iterative_scan = off`, the same query clustered only 40 rows and gave no warning. 40 is the default of `hnsw.ef_search`.

## Earlier tests

The default settings were selected in early tests on data that is not in this repository. The tests on this page agree that the threshold 0.18 is safe, but they do not show that it is the best value.

## Search results: threshold and partial centring

Measured 2026-12-25 with the parameter `centering`. The defaults did not change.

**On the sample**, in the extension, with 100 searches: see the table in [usage.md](usage.md#search-results-split-into-many-small-clusters). `centering => 0` (raw similarity) with threshold 0.18 put almost all rows into one cluster: ARI 0.04 for 60 rows.

**On news texts**, with a Python copy of the algorithm that gave the same clusters as the Rust code on the sample. Data: 20 Newsgroups with 20 groups (2,000 documents) and Reuters (1,768 documents). These data were not used for tuning. ARI, mean of top 60, 100 and 200, each with 60 searches:

| Model | 20 Newsgroups: default, 0.10, 0.10 and 0.75 | Reuters: default, 0.10, 0.10 and 0.75 |
|---|---|---|
| `qwen3-embedding` | 0.20, 0.22, 0.21 | 0.29, 0.33, 0.40 |
| `bge-m3` | 0.18, 0.21, 0.14 | 0.26, 0.32, 0.36 |
| `nomic-embed-text` | 0.21, 0.21, 0.15 | 0.24, 0.27, 0.29 |
| `embeddinggemma` | 0.22, 0.26, 0.27 | 0.22, 0.28, 0.36 |

"0.10 and 0.75" is threshold 0.10 with `centering => 0.75`. The models ran in llama.cpp.

- Threshold 0.10 alone was better or equal in 7 of 8 cases, and 0.01 worse in one.
- `centering => 0.75` helped on Reuters. On 20 Newsgroups it was worse than the default for two models, and gave about 2 clusters.
- All values are low. These data are hard for every setting.

**Broad selections** do not gain reliably. On the four full sets, no value of `centering` was best everywhere. Thus the defaults stay.

These changes did not help: mutual neighbours, local scaling, other edge weights, and merging of small clusters.

**Other similarity measures.** For vectors of length 1, cosine, inner product and euclidean distance give the same order of raw pairs. With thresholds that link the same number of pairs, no measure was clearly better on the sample.

## Threshold and number of dimensions

Measured 2026-12-25 on the sample, with `cosine` in the extension. The spread increases when vectors are shortened. Does a threshold that increases with it give better clusters than the fixed 0.18?

The scaled threshold is `0.18 x spread of N dimensions / spread of all dimensions`. Each value is the mean F-measure of 10 random subsets of 300 rows.

| Model | 64: fixed, scaled | 128: fixed, scaled | 256: fixed, scaled | All dimensions |
|---|---|---|---|---|
| `bge-m3` | 0.56, 0.74 | 0.85, 0.86 | 0.93, 0.94 | 0.96 |
| `qwen3-embedding` | 0.78, 0.83 | 0.88, 0.90 | 0.94, 0.94 | 0.95 |
| `nomic-embed-text` | 0.84, 0.88 | 0.93, 0.95 | 0.95, 0.96 | 0.97 |
| `embeddinggemma` | 0.78, 0.79 | 0.93, 0.91 | 0.95, 0.92 | 0.95 |

The gain is large only with 64 dimensions, and no model reaches its result with all dimensions. Thus the extension does not scale the threshold.

These models ran in llama.cpp. `bge-m3` is not in the other tables of this page.

## Refinements of the algorithm

Measured 2026-12-25 on the sample, 20 Newsgroups and Reuters with four models, with a Python copy of the graph. Only the change that became `restarts` was also measured with the Rust code. "News" means data that were not used to select the idea, but we saw them.

| Idea | Result | Decision |
|---|---|---|
| Split clusters that are not connected | Such clusters almost never occur | Not added |
| Penalty for large clusters | Full selections better (+0.03), search results worse (-0.04) | Not added |
| Normalize the edge weights by the degree | Worse | Not added |
| Louvain (another algorithm) on the same graph | Full selections +0.06, search results equal, far fewer clusters | Not added, it is not MajorClust |
| Try several visit orders, keep the densest result | See below | Added as `restarts` |

`restarts => 10` against `restarts => 1`, change of ARI with the Rust code and threshold 0.18:

| Data | Full selections | Search results |
|---|---|---|
| Sample and 20 Newsgroups, 10 groups | +0.03 | +0.03 |
| News: 20 Newsgroups, 20 groups, and Reuters | 0.00 | +0.01 |

With threshold 0.10, the gain on the news data was zero. For the effect on stability, see [usage.md](usage.md#restarts).

## Limits

- One public sample with 500 rows and 10 clearly different topics. This is an easy task. Topics that overlap more will give lower values.
- The sample is balanced. Real collections have large and small topics.
- The labels come from Wikipedia categories and are approximate.
- English text only.
- Small models only. No large or hosted models were tested.
- Run times come from one machine, with synthetic vectors.
- Differences of 0.01 to 0.03 in the F-measure are within the variation of random selections. The standard deviation was 0.01 to 0.03.

## Repeat the tests

You need Docker, Python 3.12 or later, and about 2.4 GB for the models.

```bash
make install          # compile and install the extension
eval/run.sh load      # download six models and embed the sample: about 11 minutes here
eval/run.sh           # run all measurements: about 2 minutes
```

`load` deletes and creates the database `majorclust_eval`. Your other databases do not change.

You can run one part at a time:

| Command | Result |
|---|---|
| `eval/run.sh check` | The spread from SQL and from an independent Python calculation. All 11 pairs agree to 6 decimals. |
| `eval/run.sh models` | Similarity distribution, results for all rows, random selections, number of topics |
| `eval/run.sh sweep` | All thresholds |
| `eval/run.sh options` | Shortened vectors, text before the input, mixed formats, `max_neighbors` |
| `eval/run.sh topk` | Search results |
| `eval/run.sh example` | The test run with titles |
| `eval/run.sh runtime` | Run time and query plan |

**How we measured raw cosine with the extension.** `majorclust()` always subtracts the mean of the selection. For the raw columns, we also gave it the opposite of each vector. The mean is then zero, and the similarity between the original vectors stays the raw cosine. We did not count the opposite rows. See `score()` in [`eval/setup.sql`](../eval/setup.sql).
