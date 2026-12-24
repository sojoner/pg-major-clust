#!/usr/bin/env bash
# Repeats docs/evaluation.md in the database "majorclust_eval". Needs "make install" first.
#   eval/run.sh load      download the models and embed the sample (once)
#   eval/run.sh           run all measurements and print the tables
#   eval/run.sh models    run one of them: check models sweep options topk example runtime
set -euo pipefail
cd "$(dirname "$0")/.."
psql() { docker compose exec -T postgres psql -X -q -v ON_ERROR_STOP=1 -P pager=off -U postgres "$@"; }

if [ "${1:-}" = load ]; then
    for model in qwen3-embedding:0.6b embeddinggemma:300m nomic-embed-text:v1.5 \
                 mxbai-embed-large:335m all-minilm:33m granite-embedding:30m; do
        docker compose exec -T embedder ollama pull $model >/dev/null 2>&1
    done
    psql -c 'DROP DATABASE IF EXISTS majorclust_eval' -c 'CREATE DATABASE majorclust_eval'
    psql -d majorclust_eval -f /src/eval/setup.sql
    cut -f1-4 sample/articles.tsv | psql -d majorclust_eval -c 'COPY articles FROM STDIN'
    for set in qwen3 qwen3+instruct gemma gemma+clustering gemma+document nomic nomic+clustering \
               nomic+document mxbai minilm granite; do
        SECONDS=0
        python3 eval/embed.py $set | psql -d majorclust_eval -c 'COPY embeddings FROM STDIN'
        echo "$set: $SECONDS s"
    done
    psql -d majorclust_eval -c 'ANALYZE'
    exit
fi

for part in ${1:-check models sweep options topk example runtime}; do
    echo "=== $part"
    if [ $part = check ]; then
        psql -d majorclust_eval -At -c "COPY (SELECT set, embedding FROM embeddings ORDER BY set) TO STDOUT" | python3 eval/check.py
        psql -d majorclust_eval -c 'SELECT set, round(spread(set)::numeric, 6) AS sql_spread FROM embeddings GROUP BY set ORDER BY set'
    else
        psql -d majorclust_eval -f /src/eval/$part.sql
    fi
done
