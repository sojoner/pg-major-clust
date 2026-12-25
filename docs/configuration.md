# Configure pg_major_clust

You can set each option in a call, or as a PostgreSQL setting. Your tables and pgvector columns do not change.

## Settings

| Setting | Default | Parameter |
|---|---|---|
| `majorclust.similarity` | `cosine` | `similarity` |
| `majorclust.threshold` | 0, which means 0.18 for cosine | `threshold` |
| `majorclust.max_neighbors` | 30 | `max_neighbors` |
| `majorclust.centering` | 1 | `centering` |
| `majorclust.dimensions` | 0, which means all | `dimensions` |
| `majorclust.restarts` | 1 | `restarts` |
| `majorclust.max_rows` | 10000 | none |
| `majorclust.threads` | 4 | none |

[usage.md](usage.md) explains each option.

**The order:** a parameter in the call wins. If the call has no parameter, or NULL, the setting applies.

## Where to set them

| Scope | Command | Who can do it |
|---|---|---|
| All databases | `postgresql.conf`: `majorclust.restarts = 10` | Server administrator |
| One database | `ALTER DATABASE mydb SET majorclust.threshold = 0.1;` | Superuser, or the database owner (see below) |
| One role | `ALTER ROLE app SET majorclust.threads = 1;` | Superuser, or the role (see below) |
| One function | `CREATE FUNCTION ... SET majorclust.threshold = 0.1 AS ...` | See below |
| One session or transaction | `SET majorclust.threshold = 0.1;` or `SET LOCAL ...` | Each user |

PostgreSQL knows these settings only after it loaded the library in the session. Before that, a user who is not a superuser can use `SET`, but gets `permission denied` for a role or function setting. Call `majorclust()` one time first, or let the server load the library for each session:

```sql
ALTER DATABASE mydb SET session_preload_libraries = 'pg_major_clust';  -- superuser
```

No restart is necessary. A superuser does not need this step.

A view or function that calls `majorclust` without a parameter gives the result of the settings of the caller. To fix a value, give it in the call or in the `SET` clause of the function.

## One configuration for each vector column

A threshold depends on the model and the number of dimensions. If you have more than one vector column, give each search function its own settings:

```sql
CREATE FUNCTION search_clusters(q vector)
RETURNS TABLE (id bigint, cluster_id int)
LANGUAGE sql STABLE
SET majorclust.threshold = 0.10
SET majorclust.restarts = 10
AS $$
    SELECT c.id, (c.m).cluster_id
    FROM (SELECT h.id, majorclust(h.embedding) OVER (ORDER BY h.id) AS m
          FROM (SELECT id, embedding FROM documents ORDER BY embedding <=> q LIMIT 100) h) c
$$;
```

The settings apply inside the function only.

Write the model of each column into the database, so that nobody mixes two models:

```sql
COMMENT ON COLUMN documents.embedding IS 'qwen3-embedding:0.6b, no prefix, 1024 dimensions';
```

## Examples for embedding models

**The defaults were good for all seven models that we measured.** On the sample (500 English Wikipedia articles, no input prefix), the models differ in dimensions, not in the settings. F-measure 1 is perfect.

| Model | Column type | Spread | F-measure with defaults | 256 dimensions |
|---|---|---|---|---|
| `qwen3-embedding:0.6b` | `vector(1024)` | 0.095 | 0.96 | safe |
| `bge-m3` | `vector(1024)` | 0.096 | 0.98 | safe |
| `nomic-embed-text-v1.5` | `vector(768)` | 0.106 | 0.96 | safe |
| `embeddinggemma-300m` | `vector(768)` | 0.090 | 0.96 | safe |
| `mxbai-embed-large` | `vector(1024)` | 0.095 | 0.96 | safe |
| `all-minilm` | `vector(384)` | 0.107 | 0.94 | not measured |
| `granite-embedding:30m` | `vector(384)` | 0.099 | 0.96 | not measured |

"Safe" means that the F-measure fell by 0.025 or less. We measured `bge-m3` with llama.cpp. The values with all dimensions of the other models come from Ollama.

Full column, for broad selections (no settings necessary):

```sql
ALTER TABLE documents ADD COLUMN embedding vector(1024);     -- the dimensions of your model
CREATE INDEX ON documents USING hnsw (embedding vector_cosine_ops);
```

Search results, for broad topics. See [the measurements](usage.md#search-results-split-into-many-small-clusters):

```sql
ALTER FUNCTION search_clusters(vector) SET majorclust.threshold = 0.10;
```

Large selections, faster, with a model that permits shortened vectors:

```sql
ALTER FUNCTION search_clusters(vector) SET majorclust.dimensions = 256;
```

**Other models,** for example OpenAI models with 1536 dimensions: we did not measure them. Start with the defaults and check your column:

```bash
make analyze TABLE=documents COLUMN=embedding DB=mydb
```

**Other pgvector types:** `majorclust` reads `vector` only. Cast a `halfvec` column: `majorclust(embedding::vector)`.
