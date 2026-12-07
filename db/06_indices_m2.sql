-- =====================================================================
-- ENTREGABLE 6: ÍNDICE DE BÚSQUEDA DE CLIENTES (MÓDULO 2)
-- =====================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE INDEX ix_persona_natural_nombre_trgm
    ON persona_natural
    USING gin ((nombres || ' ' || apellido_paterno || ' ' || COALESCE(apellido_materno, '')) gin_trgm_ops);

COMMIT;
