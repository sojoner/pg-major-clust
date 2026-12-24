#!/usr/bin/env bash
# Repeats the Reuters experiment of the paper. Run "make sample" first: it installs the extension and the model.
set -euo pipefail
cd "$(dirname "$0")/../.."
docker run --rm --network host --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD/eval/reuters:/work" -w /work python:3-slim sh -c '
    [ -d data/lib ] || pip install -q --no-cache-dir --target data/lib numpy scikit-learn nltk networkx
    PYTHONPATH=data/lib python reuters.py'
docker compose exec -T postgres psql -X -q -v ON_ERROR_STOP=1 -U postgres -d majorclust -f eval/reuters/score.sql
