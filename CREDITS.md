# Credits

## The algorithm

`pg_major_clust` is an implementation of MajorClust. The algorithm is the work of its authors, not of this project.

- **MajorClust:** Benno Stein and Oliver Niggemann, [On the Nature of Structure and its Identification](https://doi.org/10.1007/3-540-46784-X_13). In: *Graph-Theoretic Concepts in Computer Science* (WG 1999), LNCS 1665, pp. 122–134, Springer.
- **The description that this extension follows** (section 2.2) and the experiment that we repeat (section 3.2): Benno Stein and Michael Busch, [Density-based Cluster Algorithms in Low-dimensional and High-dimensional Applications](https://downloads-cf.webis.de/publications/papers/stein_2005c.pdf). In: *Second International Workshop on Text-Based Information Retrieval* (TIR 05), pp. 45–56, University of Koblenz-Landau, 2005.
- **Expected density,** which `restarts` uses: Benno Stein, Sven Meyer zu Eißen and Frank Wißbrock, *On Cluster Validity and the Information Need of Users*. In: *3rd IASTED International Conference on Artificial Intelligence and Applications* (AIA 03), pp. 216–221, ACTA Press, 2003. We took the formula from section 3.1 of Stein, Meyer zu Eißen and Potthast, [Syntax versus Semantics](https://webis.de/events/tir-06/tir06-papers-final/stein06-syntax-versus-semantics.pdf), 2006. Our version differs, see [how-it-works.md](docs/how-it-works.md#restarts).

## Software

The extension runs in [PostgreSQL](https://www.postgresql.org) (PostgreSQL License) and reads the vectors of [pgvector](https://github.com/pgvector/pgvector) (PostgreSQL License).

It is written in [Rust](https://www.rust-lang.org) with [pgrx](https://github.com/pgcentralfoundation/pgrx) 0.20.1 (MIT), its only direct dependency. These crates come with pgrx. [`Cargo.lock`](Cargo.lock) has the exact versions.

| Licence | Crates |
|---|---|
| MIT | `pgrx`, `pgrx-pg-sys`, `pgrx-sql-entity-graph`, `seahash`, `zmij` |
| MIT or Apache-2.0 | `bitflags`, `cee-scape`, `eyre`, `half`, `indenter`, `itoa`, `libc`, `once_cell`, `proc-macro2`, `quote`, `serde`, `serde_cbor`, `serde_core`, `serde_json`, `syn`, `thiserror` |
| Unlicense or MIT | `memchr` |
| MIT or Apache-2.0, and Unicode-3.0 | `unicode-ident` |

Tools for the sample, the examples and the evaluation. This repository does not contain them.

| Tool | Licence |
|---|---|
| [Ollama](https://github.com/ollama/ollama), [llama.cpp](https://github.com/ggml-org/llama.cpp) | MIT |
| [NumPy](https://numpy.org), [scikit-learn](https://scikit-learn.org), [NetworkX](https://networkx.org) | BSD-3-Clause |
| [NLTK](https://www.nltk.org) | Apache-2.0 |
| [irdb](https://github.com/sojoner/irdb), [Apache AGE](https://github.com/apache/age) | Apache-2.0 |
| [ParadeDB pg_search](https://github.com/paradedb/paradedb) | AGPL-3.0 |

## Embedding models

We measured these models. This repository does not contain them.

| Model | Licence |
|---|---|
| [Qwen3-Embedding-0.6B](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B) | Apache-2.0 |
| [bge-m3](https://huggingface.co/BAAI/bge-m3) | MIT |
| [nomic-embed-text-v1.5](https://huggingface.co/nomic-ai/nomic-embed-text-v1.5) | Apache-2.0 |
| [embeddinggemma-300m](https://huggingface.co/google/embeddinggemma-300m) | [Gemma terms](https://ai.google.dev/gemma/terms) |
| [mxbai-embed-large-v1](https://huggingface.co/mixedbread-ai/mxbai-embed-large-v1) | Apache-2.0 |
| [all-MiniLM-L6-v2](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2) | Apache-2.0 |
| [granite-embedding-30m-english](https://huggingface.co/ibm-granite/granite-embedding-30m-english) | Apache-2.0 |

## Data

- **Sample:** introductions of English [Wikipedia](https://en.wikipedia.org) articles, [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). See [README.md](README.md#sample-data).
- **Evaluation:** David D. Lewis, [Reuters-21578 Text Categorization Collection](https://archive.ics.uci.edu/dataset/137/reuters+21578+text+categorization+collection). The script downloads it. This repository does not contain it.
