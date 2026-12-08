-- =====================================================================
-- ENTREGABLE 6: EXPLAIN ANTES Y DESPUÉS - ÍNDICE DE BÚSQUEDA
-- =====================================================================
-- Ejecutar a mano (no corre al crear la base):
--   docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/e6_explain_m2_busqueda.sql
-- Requiere volumen_m2_personas.sql. Explicación: docs/E6_indice_busqueda_clientes.md

-- Solo en esta sesión: sin JIT ni procesos paralelos, que agregan un tiempo
-- variable que no depende del índice y ensucian la comparación.
SET jit = off;
SET max_parallel_workers_per_gather = 0;

\echo
\echo '=============================================================='
\echo ' Tamaño de la tabla persona_natural'
\echo '=============================================================='
SELECT COUNT(*) AS personas_naturales FROM persona_natural;

\echo
\echo '=============================================================='
\echo ' ANTES: sin el índice ix_persona_natural_nombre_trgm'
\echo '=============================================================='
DROP INDEX IF EXISTS ix_persona_natural_nombre_trgm;
VACUUM ANALYZE persona_natural;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT pn.id_persona,
       (pn.nombres || ' ' || pn.apellido_paterno || ' ' || COALESCE(pn.apellido_materno, '')) AS nombre_completo,
       pn.tipo_documento, pn.nro_documento, p.telefono, p.correo
FROM   persona_natural pn
JOIN   persona p ON p.id_persona = pn.id_persona
WHERE  (pn.nombres || ' ' || pn.apellido_paterno || ' ' || COALESCE(pn.apellido_materno, ''))
       ILIKE '%' || 'Quispe Mam' || '%'
ORDER  BY pn.apellido_paterno, pn.apellido_materno, pn.nombres
LIMIT  50;

\echo
\echo '=============================================================='
\echo ' Se crea el índice GIN de trigramas'
\echo '=============================================================='
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX ix_persona_natural_nombre_trgm
    ON persona_natural
    USING gin ((nombres || ' ' || apellido_paterno || ' ' || COALESCE(apellido_materno, '')) gin_trgm_ops);
VACUUM ANALYZE persona_natural;

SELECT pg_size_pretty(pg_relation_size('persona_natural'))                 AS tamano_tabla,
       pg_size_pretty(pg_relation_size('ix_persona_natural_nombre_trgm'))  AS tamano_indice;

\echo
\echo '=============================================================='
\echo ' DESPUÉS: con el índice ix_persona_natural_nombre_trgm'
\echo '=============================================================='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT pn.id_persona,
       (pn.nombres || ' ' || pn.apellido_paterno || ' ' || COALESCE(pn.apellido_materno, '')) AS nombre_completo,
       pn.tipo_documento, pn.nro_documento, p.telefono, p.correo
FROM   persona_natural pn
JOIN   persona p ON p.id_persona = pn.id_persona
WHERE  (pn.nombres || ' ' || pn.apellido_paterno || ' ' || COALESCE(pn.apellido_materno, ''))
       ILIKE '%' || 'Quispe Mam' || '%'
ORDER  BY pn.apellido_paterno, pn.apellido_materno, pn.nombres
LIMIT  50;
