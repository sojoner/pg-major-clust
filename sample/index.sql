-- An HNSW index needs a column with fixed dimensions. They depend on the model.
DO $$ BEGIN
    EXECUTE format('ALTER TABLE articles ALTER COLUMN embedding TYPE vector(%s)',
                   (SELECT vector_dims(embedding) FROM articles LIMIT 1));
END $$;
CREATE INDEX ON articles USING hnsw (embedding vector_cosine_ops);
ANALYZE articles;
SELECT vector_dims(embedding) AS dimensions, count(*) AS articles FROM articles GROUP BY 1;
