-- =====================================================================
-- ENTREGABLE 6: EXPLAIN ANTES Y DESPUÉS - ÍNDICE DE MOROSIDAD
-- =====================================================================
-- Ejecutar a mano (no corre al crear la base):
--   docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/e6_explain_m3_morosidad.sql
-- Requiere volumen_m3_cobranza.sql. Explicación: docs/E6_indice_morosidad.md

-- Solo en esta sesión: sin JIT ni procesos paralelos, que agregan un tiempo
-- variable que no depende del índice y ensucian la comparación.
SET jit = off;
SET max_parallel_workers_per_gather = 0;

\echo
\echo '=============================================================='
\echo ' Tamaño de la tabla cuota'
\echo '=============================================================='
SELECT COUNT(*)                                                         AS cuotas_total,
       COUNT(*) FILTER (WHERE estado_cuota <> 'PAGADA')                 AS no_pagadas,
       COUNT(*) FILTER (WHERE estado_cuota <> 'PAGADA'
                          AND fecha_vencimiento < CURRENT_DATE)         AS vencidas_sin_pagar
FROM   cuota;

\echo
\echo '=============================================================='
\echo ' ANTES: sin el índice ix_cuota_impagas_vencimiento'
\echo '=============================================================='
DROP INDEX IF EXISTS ix_cuota_impagas_vencimiento;
VACUUM ANALYZE cuota;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH saldos AS (
    SELECT c.id_venta, c.fecha_vencimiento,
           c.monto - COALESCE(pg.pagado, 0) AS saldo
    FROM   cuota c
    LEFT JOIN LATERAL (
           SELECT SUM(pc.monto_aplicado) AS pagado
           FROM   pago_cuota pc
           JOIN   pago p ON p.id_pago = pc.id_pago AND p.estado_recibo = 'EMITIDO'
           WHERE  pc.id_venta = c.id_venta AND pc.nro_cuota = c.nro_cuota
    ) pg ON TRUE
    WHERE  c.estado_cuota <> 'PAGADA'
      AND  c.fecha_vencimiento < CURRENT_DATE
)
SELECT s.id_venta, COUNT(*) AS cuotas_vencidas, SUM(s.saldo) AS deuda_vencida,
       MIN(s.fecha_vencimiento) AS vencida_desde
FROM   saldos s
WHERE  s.saldo > 0
GROUP  BY s.id_venta
ORDER  BY vencida_desde;

\echo
\echo '=============================================================='
\echo ' Se crea el índice parcial'
\echo '=============================================================='
CREATE INDEX ix_cuota_impagas_vencimiento
    ON cuota (fecha_vencimiento)
    INCLUDE (id_venta, nro_cuota, monto)
    WHERE estado_cuota <> 'PAGADA';
VACUUM ANALYZE cuota;

SELECT pg_size_pretty(pg_relation_size('cuota'))                        AS tamano_tabla,
       pg_size_pretty(pg_relation_size('ix_cuota_impagas_vencimiento'))  AS tamano_indice_parcial;

\echo
\echo '=============================================================='
\echo ' DESPUÉS: con el índice ix_cuota_impagas_vencimiento'
\echo '=============================================================='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH saldos AS (
    SELECT c.id_venta, c.fecha_vencimiento,
           c.monto - COALESCE(pg.pagado, 0) AS saldo
    FROM   cuota c
    LEFT JOIN LATERAL (
           SELECT SUM(pc.monto_aplicado) AS pagado
           FROM   pago_cuota pc
           JOIN   pago p ON p.id_pago = pc.id_pago AND p.estado_recibo = 'EMITIDO'
           WHERE  pc.id_venta = c.id_venta AND pc.nro_cuota = c.nro_cuota
    ) pg ON TRUE
    WHERE  c.estado_cuota <> 'PAGADA'
      AND  c.fecha_vencimiento < CURRENT_DATE
)
SELECT s.id_venta, COUNT(*) AS cuotas_vencidas, SUM(s.saldo) AS deuda_vencida,
       MIN(s.fecha_vencimiento) AS vencida_desde
FROM   saldos s
WHERE  s.saldo > 0
GROUP  BY s.id_venta
ORDER  BY vencida_desde;
