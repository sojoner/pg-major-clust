-- Run in a database that has neither extension: pg_major_clust must depend on pgvector.
DO $$ BEGIN
    CREATE EXTENSION pg_major_clust;
    RAISE EXCEPTION 'pg_major_clust was installed without pgvector';
EXCEPTION WHEN undefined_object THEN
    ASSERT SQLERRM LIKE '%"vector" is not installed%', SQLERRM;
END $$;

-- CASCADE installs pgvector too. After that, pgvector cannot be removed alone.
CREATE EXTENSION pg_major_clust CASCADE;
DO $$ BEGIN
    DROP EXTENSION vector;
    RAISE EXCEPTION 'pgvector was removed while pg_major_clust needs it';
EXCEPTION WHEN dependent_objects_still_exist THEN NULL;
END $$;

-- Removal leaves nothing behind.
DROP EXTENSION pg_major_clust;
DO $$ BEGIN
    ASSERT NOT EXISTS (SELECT FROM pg_proc WHERE proname = 'majorclust'), 'function left behind';
    ASSERT NOT EXISTS (SELECT FROM pg_type WHERE typname = 'majorclust_result'), 'type left behind';
END $$;
DROP EXTENSION vector;

-- pgvector can be in a schema that is not in the search_path.
CREATE SCHEMA other;
CREATE EXTENSION vector SCHEMA other;
CREATE EXTENSION pg_major_clust;
DO $$ BEGIN
    ASSERT (SELECT count((m).cluster_id) = 2 FROM (
        SELECT majorclust(v::other.vector) OVER () AS m FROM (VALUES ('[1,0]'), ('[0,1]')) t(v)) r),
        'majorclust failed with pgvector in another schema';
END $$;
DROP EXTENSION pg_major_clust, vector;
DROP SCHEMA other;
