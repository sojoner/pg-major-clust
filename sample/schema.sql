CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_major_clust;
DROP TABLE IF EXISTS articles;
CREATE TABLE articles (
    page_id    bigint PRIMARY KEY,
    label      text NOT NULL,      -- known topic, to check the clusters
    title      text NOT NULL,
    body       text NOT NULL,
    embedding  vector NOT NULL
);
