-- =====================================================================
-- ENTREGABLE 7: TRANSACCIÓN DE PAGO EN SQL (COMMIT Y ROLLBACK)
-- =====================================================================
-- Ejecutar a mano (no corre al crear la base):
--   docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/transacciones/e7_pago_en_sql.sql
-- Explicación: docs/E7_transacciones.md

\set oficina '\'OFIC-MGG\''
\set venta 16
\set monto 500

\echo
\echo '--- Estado inicial ---'
SELECT codigo_oficina, ultimo_nro_recibo FROM oficina WHERE codigo_oficina = :oficina;
SELECT nro_cuota, monto, estado_cuota FROM cuota WHERE id_venta = :venta AND estado_cuota <> 'PAGADA'
ORDER BY nro_cuota LIMIT 2;

-- =====================================================================
\echo
\echo '=== CASO 1: pago correcto -> COMMIT ==='
-- =====================================================================
BEGIN;

-- 1. Siguiente número de recibo. El UPDATE bloquea la fila de la oficina hasta el
--    COMMIT: otro cajero de la misma oficina espera aquí y no puede tomar el mismo número.
UPDATE oficina SET ultimo_nro_recibo = ultimo_nro_recibo + 1
WHERE  codigo_oficina = :oficina
RETURNING ultimo_nro_recibo AS nro \gset
\echo 'Número de recibo tomado:' :nro

-- 2. Se bloquea la venta: dos pagos de la misma venta no se aplican a la vez.
SELECT id_venta, estado_venta FROM venta WHERE id_venta = :venta FOR UPDATE;

-- 3. El recibo.
INSERT INTO pago (codigo_oficina, nro_recibo, id_venta, fecha_hora, concepto, monto, medio_pago)
VALUES (:oficina, :nro, :venta, now(), 'CUOTA', :monto, 'EFECTIVO')
RETURNING id_pago \gset

-- 4. Se aplica a la cuota impaga más antigua (sin pasarse de su saldo).
INSERT INTO pago_cuota (id_pago, id_venta, nro_cuota, monto_aplicado)
SELECT :id_pago, c.id_venta, c.nro_cuota,
       LEAST(:monto, c.monto - COALESCE((SELECT SUM(pc.monto_aplicado)
                                         FROM   pago_cuota pc JOIN pago p ON p.id_pago = pc.id_pago
                                         WHERE  pc.id_venta = c.id_venta AND pc.nro_cuota = c.nro_cuota
                                           AND  p.estado_recibo = 'EMITIDO'), 0))
FROM   cuota c
WHERE  c.id_venta = :venta AND c.estado_cuota <> 'PAGADA'
ORDER  BY c.nro_cuota
LIMIT  1;

-- 5. Estado de las cuotas según lo pagado.
SELECT fn_recalcular_estado_cuotas(:venta);

COMMIT;

\echo '--- Después del COMMIT: el recibo y su aplicación quedaron guardados ---'
SELECT codigo_oficina, ultimo_nro_recibo FROM oficina WHERE codigo_oficina = :oficina;
SELECT p.codigo_oficina, p.nro_recibo, p.monto, pc.nro_cuota, pc.monto_aplicado
FROM   pago p JOIN pago_cuota pc ON pc.id_pago = p.id_pago
WHERE  p.id_pago = :id_pago;
SELECT nro_cuota, monto, estado_cuota FROM cuota WHERE id_venta = :venta AND estado_cuota <> 'PAGADA'
ORDER BY nro_cuota LIMIT 2;

-- =====================================================================
\echo
\echo '=== CASO 2: falla a mitad de la transacción -> ROLLBACK ==='
-- =====================================================================
\set ON_ERROR_STOP off
BEGIN;

UPDATE oficina SET ultimo_nro_recibo = ultimo_nro_recibo + 1
WHERE  codigo_oficina = :oficina
RETURNING ultimo_nro_recibo AS nro \gset
\echo 'Número de recibo tomado dentro de la transacción:' :nro

-- Transferencia sin cuenta ni número de operación: la viola el CHECK ck_pago_no_efectivo.
\echo 'El siguiente INSERT falla a propósito:'
INSERT INTO pago (codigo_oficina, nro_recibo, id_venta, fecha_hora, concepto, monto, medio_pago)
VALUES (:oficina, :nro, :venta, now(), 'CUOTA', :monto, 'TRANSFERENCIA');

-- La transacción quedó abortada: se deshace todo, incluido el UPDATE de la oficina.
ROLLBACK;
\set ON_ERROR_STOP on

\echo '--- Después del ROLLBACK: el correlativo volvió a su valor y no quedó recibo ---'
SELECT codigo_oficina, ultimo_nro_recibo FROM oficina WHERE codigo_oficina = :oficina;
SELECT COUNT(*) AS recibos_con_ese_numero FROM pago
WHERE  codigo_oficina = :oficina AND nro_recibo = :nro;
