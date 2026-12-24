"""Print COPY rows (set, page_id, embedding) for one entry of SETS. Usage: python3 eval/embed.py SET"""
import json
import pathlib
import sys
import urllib.request

URL = "http://127.0.0.1:11435/api/embed"
BATCH = 50
SAMPLE = pathlib.Path(__file__).parent.parent / "sample" / "articles.tsv"

# set name -> (Ollama model, text before each input)
SETS = {
    "qwen3": ("qwen3-embedding:0.6b", ""),
    "qwen3+instruct": ("qwen3-embedding:0.6b", "Instruct: Identify the topic of the given text\nQuery:"),
    "gemma": ("embeddinggemma:300m", ""),
    "gemma+clustering": ("embeddinggemma:300m", "task: clustering | query: "),
    "gemma+document": ("embeddinggemma:300m", "title: none | text: "),
    "nomic": ("nomic-embed-text:v1.5", ""),
    "nomic+clustering": ("nomic-embed-text:v1.5", "clustering: "),
    "nomic+document": ("nomic-embed-text:v1.5", "search_document: "),
    "mxbai": ("mxbai-embed-large:335m", ""),
    "minilm": ("all-minilm:33m", ""),
    "granite": ("granite-embedding:30m", ""),
}

name = sys.argv[1]
model, prefix = SETS[name]
rows = [line.split("\t") for line in SAMPLE.read_text(encoding="utf-8").splitlines()]
for start in range(0, len(rows), BATCH):
    batch = rows[start : start + BATCH]
    texts = [f"{prefix}{title}\n{body}" for _, _, title, body in batch]
    body = json.dumps({"model": model, "input": texts}).encode()
    request = urllib.request.Request(URL, body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(request) as response:
        embeddings = json.load(response)["embeddings"]
    for (page_id, *_), embedding in zip(batch, embeddings, strict=True):
        print(name, page_id, json.dumps(embedding), sep="\t")
