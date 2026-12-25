# pg_major_clust

A PostgreSQL extension that clusters the rows of a query by their [pgvector](https://github.com/pgvector/pgvector) embeddings.
It adds one window function, `majorclust()`. Your query selects the rows, for example with a vector search.
Each row comes back with a cluster ID and similarity statistics. You do not choose the number of clusters.

**Status: alpha (0.0.4).** The function and its result fields can change. There is no upgrade path between alpha versions yet.

```sql
SELECT title, (m).cluster_id, (m).cluster_size, (m).share
FROM (
    SELECT title, majorclust(embedding) OVER (ORDER BY page_id) AS m
    FROM (
        SELECT page_id, title, embedding FROM articles
        ORDER BY embedding <=> (SELECT embedding FROM articles WHERE title = 'Callisto (moon)')
        LIMIT 200  -- keep LIMIT in the inner query
    ) hits
) c
ORDER BY (m).cluster_id, (m).attraction DESC;
```

The algorithm is MajorClust, by Benno Stein and Oliver Niggemann ([1999](https://doi.org/10.1007/3-540-46784-X_13)). The extension follows the description by Benno Stein and Michael Busch, [Density-based Cluster Algorithms in Low-dimensional and High-dimensional Applications](https://downloads-cf.webis.de/publications/papers/stein_2005c.pdf), 2005. [CREDITS.md](CREDITS.md) lists the sources and the software that the project uses.

## Start locally

You need Docker with Compose, `make` and Python 3. Everything else runs in containers.

```sh
make sample   # start PostgreSQL and an embedding model, compile the extension, load and cluster 500 articles
make psql     # try your own queries on the table "articles"
```

The first run downloads the images and the model, and compiles the toolchain. It takes several minutes.

| Command | What it does |
|---|---|
| `make install` | Compiles the extension from your working copy and installs it. Reconnect to use it. |
| `make test` | Unit tests and SQL tests |
| `make lifecycle` | Tests install, pgvector upgrade, dump, restore and removal in a separate container |
| `make image` | Builds `pg-major-clust:pg19`: PostgreSQL + pgvector + this extension, without the toolchain |
| `make down` | Stops the containers and keeps the data |

PostgreSQL listens on `localhost:5434` (user `postgres`, password `majorclust`, database `majorclust`).
The model server ([Ollama](https://ollama.com)) listens on `localhost:11435`. Both accept local connections only.

The setup uses the latest upstream images: PostgreSQL 19 with pgvector, and stable Rust.
Add `PG_MAJOR=18` to a command for PostgreSQL 18, and `EMBED_MODEL=<name>` to `make sample` for another Ollama model.

## Documentation

- [How it works](docs/how-it-works.md): the algorithm, the graph and the result fields
- [Installation](docs/install.md): install, upgrade, backup and removal
- [Usage](docs/usage.md): example queries with their output
- [Configuration](docs/configuration.md): settings, and examples for embedding models
- [RAG](docs/rag.md): clusters after BM25, vector and hybrid search
- [Embedding models](docs/embedding-models.md): choose the threshold for your model
- [Evaluation](docs/evaluation.md): quality and run time
- [Comparison with the paper](docs/paper-comparison.md): what is provable, and the Reuters experiment
- [Specification](SPEC.md)

## Sample data

`sample/articles.tsv` contains the first 600 characters (or fewer) of 500 Wikipedia articles: page ID, topic, title and text.
The text is from [Wikipedia](https://en.wikipedia.org) and has the licence [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
`https://en.wikipedia.org/?curid=<page ID>` opens the article and its list of authors.

## License

Apache License 2.0, see [LICENSE](LICENSE).

The license does not cover the Wikipedia texts in [`sample/articles.tsv`](sample/articles.tsv). They stay under CC BY-SA 4.0, see [Sample data](#sample-data).
