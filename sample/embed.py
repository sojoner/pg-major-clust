"""Print sample/articles.tsv with one more column: the embedding from the local model server."""
import json
import pathlib
import sys
import urllib.request

URL = "http://127.0.0.1:11435/api/embed"
BATCH = 32

model = sys.argv[1]
rows = pathlib.Path(__file__).with_name("articles.tsv").read_text(encoding="utf-8").splitlines()
for start in range(0, len(rows), BATCH):
    batch = rows[start : start + BATCH]
    texts = ["\n".join(row.split("\t")[2:4]) for row in batch]
    body = json.dumps({"model": model, "input": texts}).encode()
    request = urllib.request.Request(URL, body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(request) as response:
        embeddings = json.load(response)["embeddings"]
    if len(embeddings) != len(batch):
        sys.exit(f"got {len(embeddings)} embeddings for {len(batch)} rows")
    for row, embedding in zip(batch, embeddings):
        print(row, json.dumps(embedding), sep="\t")
    print(f"embedded {start + len(batch)}/{len(rows)}", file=sys.stderr)
