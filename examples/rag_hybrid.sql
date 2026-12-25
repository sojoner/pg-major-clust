-- Hybrid search (BM25 + vector) with clusters, for a RAG application. Needs pg_search and the
-- table "articles" with a BM25 index on (page_id, title, body) and an HNSW index on embedding.
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_major_clust;

-- The candidates: the top rows of both searches, merged with reciprocal rank fusion.
CREATE OR REPLACE FUNCTION hybrid_search(query text, query_embedding vector, pool int DEFAULT 100)
RETURNS TABLE (page_id bigint, rank bigint, score float8) LANGUAGE sql STABLE AS $$
    WITH bm25 AS (
        SELECT a.page_id, row_number() OVER (ORDER BY pdb.score(a.page_id) DESC, a.page_id) AS rank
        FROM articles a WHERE a.title ||| query OR a.body ||| query
        ORDER BY pdb.score(a.page_id) DESC, a.page_id LIMIT pool
    ), vec AS (
        SELECT v.page_id, row_number() OVER (ORDER BY v.distance, v.page_id) AS rank
        FROM (SELECT a.page_id, a.embedding <=> query_embedding AS distance
              FROM articles a ORDER BY a.embedding <=> query_embedding LIMIT pool) v
    ), fused AS (
        SELECT h.page_id, sum(1.0::float8 / (60 + h.rank)) AS score
        FROM (SELECT * FROM bm25 UNION ALL SELECT * FROM vec) h GROUP BY h.page_id
    )
    SELECT f.page_id, row_number() OVER (ORDER BY f.score DESC, f.page_id), f.score
    FROM fused f ORDER BY 2 LIMIT pool
$$;

-- The candidates with their cluster. The setting belongs to this function only.
CREATE OR REPLACE FUNCTION hybrid_clusters(query text, query_embedding vector, pool int DEFAULT 100)
RETURNS TABLE (page_id bigint, rank bigint, score float8, cluster_id int, cluster_size int, share float8)
LANGUAGE sql STABLE SET majorclust.threshold = 0.10 AS $$
    SELECT c.page_id, c.rank, c.score, (c.m).cluster_id, (c.m).cluster_size, (c.m).share
    FROM (SELECT h.page_id, h.rank, h.score, majorclust(a.embedding) OVER (ORDER BY h.page_id) AS m
          FROM hybrid_search(query, query_embedding, pool) h JOIN articles a USING (page_id)) c
$$;
