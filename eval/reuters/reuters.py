"""Repeat the Reuters-21578 experiment of Stein & Busch (2005), section 3.2.

Prints the baselines and writes data/docs.tsv, which score.sql clusters in PostgreSQL.
"""
import collections, html, io, json, pathlib, re, tarfile, urllib.request, zipfile

import networkx as nx
import numpy as np
from nltk.stem import PorterStemmer
from sklearn.cluster import KMeans
from sklearn.feature_extraction.text import ENGLISH_STOP_WORDS, TfidfVectorizer

DATA = pathlib.Path(__file__).with_name("data")
CORPUS = "https://archive.ics.uci.edu/static/public/137/reuters+21578+text+categorization+collection.zip"
EMBED = "http://127.0.0.1:11435/api/embed"
MODEL = "qwen3-embedding:0.6b"
TOPICS, SIZE, POOL, DRAWS, BACKGROUND = 10, 100, 130, 5, 300


def read_corpus():
    """Documents with exactly one topic, without repeated texts: [(id, topic, text)]."""
    archive = DATA / "reuters.zip"
    if not archive.exists():
        archive.write_bytes(urllib.request.urlopen(CORPUS).read())
    tar = tarfile.open(fileobj=io.BytesIO(zipfile.ZipFile(archive).read("reuters21578.tar.gz")))
    docs, seen = [], set()
    for name in sorted(n for n in tar.getnames() if n.endswith(".sgm")):
        sgml = tar.extractfile(name).read().decode("latin-1")
        for m in re.finditer(r'<REUTERS[^>]*NEWID="(\d+)"[^>]*>(.*?)</REUTERS>', sgml, re.S):
            part = lambda tag: (re.search(f"<{tag}>(.*?)</{tag}>", m[2], re.S) or ["", ""])[1]
            topics = re.findall(r"<D>(.*?)</D>", part("TOPICS"))
            text = ". ".join(filter(None, (part("TITLE"), part("BODY"))))
            text = re.sub(r"[\x00-\x1f\s]+", " ", html.unescape(text)).strip()
            text = re.sub(r"(&#3;|Reuter)\s*$", "", text, flags=re.I).strip()
            if len(topics) == 1 and text and text not in seen:
                seen.add(text)
                docs.append((int(m[1]), topics[0], text))
    return docs


def embed(texts):
    """Embeddings of {id: text}, cached in data/embeddings.jsonl."""
    cache = DATA / "embeddings.jsonl"
    done = dict(map(json.loads, cache.open())) if cache.exists() else {}
    todo = [i for i in texts if i not in done]
    with cache.open("a") as out:
        for start in range(0, len(todo), 16):
            ids = todo[start : start + 16]
            body = json.dumps({"model": MODEL, "input": [texts[i][:1500] for i in ids]}).encode()
            request = urllib.request.Request(EMBED, body, {"Content-Type": "application/json"})
            for i, e in zip(ids, json.load(urllib.request.urlopen(request))["embeddings"], strict=True):
                done[i] = e
                out.write(json.dumps([i, e]) + "\n")
            print(f"embedded {start + len(ids)}/{len(todo)}", flush=True)
    return done


def two_spread(sample):
    x = sample[np.linalg.norm(sample, axis=1) > 0]
    x = x / np.linalg.norm(x, axis=1, keepdims=True)
    x = x - x.mean(0)
    x /= np.linalg.norm(x, axis=1, keepdims=True)
    return 2 * (x @ x.T)[np.triu_indices(len(x), 1)].std()


def f_measure(topics, labels):
    """For each topic the best F of all clusters, weighted with the size of the topic."""
    total = 0
    for t in set(topics):
        inside = topics == t
        total += inside.sum() * max(
            2 * (inside & (labels == c)).sum() / (inside.sum() + (labels == c).sum()) for c in set(labels[inside])
        )
    return total / len(topics)


def graph(similarity, t):
    w = np.where(similarity >= t, similarity, 0)
    np.fill_diagonal(w, 0)
    return w


def paper_majorclust(w, seed):
    """The algorithm of the paper: all edges, random order, random choice on a tie."""
    rng = np.random.default_rng(seed)
    labels = np.arange(len(w))
    for _ in range(200):
        changed = False
        for q in rng.permutation(len(w)):
            near = np.flatnonzero(w[q])
            if len(near) == 0:
                continue
            attraction = np.bincount(labels[near], w[q, near], len(w))
            best = attraction.max() - 1e-12
            if attraction[labels[q]] < best:
                labels[q] = rng.choice(np.flatnonzero(attraction >= best))
                changed = True
        if not changed:
            break
    return labels


def modularity(w, labels):
    return nx.community.modularity(nx.from_numpy_array(w), [set(np.flatnonzero(labels == c)) for c in set(labels)])


def main():
    DATA.mkdir(exist_ok=True)
    docs = read_corpus()
    topics = collections.defaultdict(list)
    for i, topic, _ in docs:
        topics[topic].append(i)
    text = {i: t for i, _, t in docs}
    rng = np.random.default_rng(99)
    largest = sorted(topics, key=lambda t: -len(topics[t]))[:TOPICS]
    pool = {t: [topics[t][j] for j in rng.permutation(len(topics[t]))[:POOL]] for t in largest}
    background = [docs[j][0] for j in rng.permutation(len(docs))[:BACKGROUND]]
    draws = []
    for d in range(DRAWS):
        rng = np.random.default_rng(d)
        draws.append([(i, t) for t in largest for i in np.array(pool[t])[rng.permutation(len(pool[t]))[:SIZE]].tolist()])
    print("topics:", ", ".join(largest))

    embeddings = embed({i: text[i] for i in dict.fromkeys([i for d in draws for i, _ in d] + background)})
    stemmer = PorterStemmer()
    words = lambda s: [stemmer.stem(w) for w in re.findall(r"[a-z]{2,}", s.lower()) if w not in ENGLISH_STOP_WORDS]
    results = collections.defaultdict(list)
    with (DATA / "docs.tsv").open("w") as out:
        for d, draw in enumerate(draws):
            truth = np.array([t for _, t in draw])
            tfidf = TfidfVectorizer(analyzer=words)
            x = tfidf.fit_transform([text[i] for i, _ in draw]).toarray()
            e = np.array([embeddings[i] for i, _ in draw])
            sets = {
                "tf-idf": (x, tfidf.transform([text[i] for i in background]).toarray()),
                "embedding": (e, np.array([embeddings[i] for i in background])),
            }
            for kind, (v, sample) in sets.items():
                spread = two_spread(sample)
                for (i, t), row in zip(draw, v, strict=True):
                    print(kind, d, i, t, spread, "[" + ",".join(f"{a:g}" for a in row) + "]", sep="\t", file=out)
                for t in (0.15, 0.3):
                    w = graph(v @ v.T, t)
                    labels = paper_majorclust(w, d)
                    results[f"{kind}: rule of the paper, t = {t}"].append((f_measure(truth, labels), len(set(labels))))
                labels = KMeans(TOPICS, n_init=3, random_state=d).fit_predict(v)
                results[f"{kind}: k-means with k = {TOPICS} given"].append((f_measure(truth, labels), TOPICS))
                if kind == "tf-idf":
                    w = graph(v @ v.T, 0.3)
                    found = max((nx.community.louvain_communities(nx.from_numpy_array(w), seed=s) for s in range(5)),
                                key=lambda c: nx.community.modularity(nx.from_numpy_array(w), c))
                    louvain = np.empty(len(draw), int)
                    for c, members in enumerate(found):
                        louvain[list(members)] = c
                    scores = (modularity(w, paper_majorclust(w, d)), modularity(w, louvain), modularity(w, truth))
                    print("draw %d modularity: MajorClust %.3f, Louvain %.3f, topics %.3f" % (d, *scores))
    print(f"{'method':46} mean F  min   max   clusters")
    for name, r in results.items():
        f, clusters = np.array(r).T
        print(f"{name:46} {f.mean():.2f}   {f.min():.2f}  {f.max():.2f}  {clusters.mean():.0f}")


main()
