export PG_MAJOR ?= 19
EMBED_MODEL ?= qwen3-embedding:0.6b
TABLE ?= articles
COLUMN ?= embedding
DB ?= majorclust
DIMS ?=
# The embeddings of the sample, one file for each model. Delete it to embed again.
CACHE := sample/.embeddings-$(subst :,_,$(EMBED_MODEL)).tsv

EXEC := docker compose exec -T postgres
PSQL := $(EXEC) psql -X -q -v ON_ERROR_STOP=1 -U postgres

.PHONY: help up install sample test lifecycle psql image down analyze
help: ## Show this help message
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-10s %s\n", $$1, $$2}'

up: ## Start PostgreSQL (localhost:5434) and the embedding model server (localhost:11435)
	docker compose up -d --build --wait

# Remove the old library first: overwriting a file that a session has loaded can crash the server.
install: up ## Compile the extension from the working copy and install it
	$(EXEC) sh -c 'rm -f "$$(pg_config --pkglibdir)/pg_major_clust.so" && cargo pgrx install --release --pg-config /usr/bin/pg_config'

sample: install $(CACHE) ## Load sample/articles.tsv with embeddings into the table "articles", check the clusters
	$(PSQL) -d majorclust -f sample/schema.sql
	$(PSQL) -d majorclust -c 'COPY articles FROM STDIN' < $(CACHE)
	$(PSQL) -d majorclust -f sample/index.sql -f tests/sample.sql

# Embedding takes much longer than the rest of "make sample", so it runs only when the input changes.
$(CACHE): sample/articles.tsv sample/embed.py | up
	docker compose exec -T embedder ollama pull $(EMBED_MODEL)
	python3 sample/embed.py $(EMBED_MODEL) > $@.tmp
	mv $@.tmp $@

analyze: up ## Report dimensions, spread and thresholds of an embedding column (TABLE, COLUMN, DB, DIMS)
	$(PSQL) -d $(DB) -v tbl=$(TABLE) -v col=$(COLUMN) $(if $(DIMS),-v dims=$(DIMS)) -f sample/analyze.sql

test: install ## Run the unit tests and the SQL tests
	$(EXEC) sh -c 'rustc --edition 2024 --test src/cluster.rs -o /tmp/cluster_test && /tmp/cluster_test -q'
	$(PSQL) -c 'DROP DATABASE IF EXISTS majorclust_test' -c 'CREATE DATABASE majorclust_test'
	$(PSQL) -d majorclust_test -f tests/majorclust.sql

lifecycle: ## Test install, pgvector upgrade, dump, restore and removal in a separate container
	tests/lifecycle.sh

psql: up ## Open psql in the development database
	docker compose exec postgres psql -U postgres majorclust

image: ## Build the image pg-major-clust:pg19, without the Rust toolchain
	docker build --target runtime --build-arg PG_MAJOR=$(PG_MAJOR) -t pg-major-clust:pg$(PG_MAJOR) .

down: ## Stop the containers and keep the data
	docker compose down
