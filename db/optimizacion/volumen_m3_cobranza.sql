-- =====================================================================
-- ENTREGABLE 6: VOLUMEN DE DATOS PARA EL REPORTE DE MOROSIDAD
-- =====================================================================
-- Ejecutar a mano (no corre al crear la base):
--   docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/volumen_m3_cobranza.sql
-- Crea 20 000 ventas en 12 cuotas (240 000 cuotas) y ~210 000 recibos. Tarda unos 30 s.
-- Para volver a la base normal: docker compose down -v

\timing on
BEGIN;

-- La auditoría (entregable 8) no registra esta carga masiva.
SET LOCAL auditoria.desactivada = 'on';

DO $$
DECLARE
    v_proyecto  INTEGER;
    v_sector    INTEGER;
BEGIN
    INSERT INTO proyecto (nombre, departamento, provincia, distrito, partida_registral, hectareas, estado)
    VALUES ('Volumen - pruebas de rendimiento', 'Arequipa', 'Arequipa', 'Mariano Melgar', 'P-VOLUMEN', 50, 'EN_VENTA')
    RETURNING id_proyecto INTO v_proyecto;

    INSERT INTO sector (id_proyecto, tipo_sector, nombre)
    VALUES (v_proyecto, 'ZONA', 'V')
    RETURNING id_sector INTO v_sector;

    -- 100 manzanas (V001 a V100) de 200 lotes cada una.
    INSERT INTO manzana (id_sector, codigo)
    SELECT v_sector, 'V' || lpad(n::text, 3, '0')
    FROM   generate_series(1, 100) AS n;

    INSERT INTO lote (id_manzana, numero, tipo_lote, estado_lote, area_m2, perimetro_m,
                      frente_m, fondo_m, lado_izq_m, lado_der_m)
    SELECT m.id_manzana, n, 'VENDIBLE', 'EN_CUOTAS', 150, 50, 10, 10, 15, 15
    FROM   manzana m
    CROSS  JOIN generate_series(1, 200) AS n
    WHERE  m.id_sector = v_sector
    ORDER  BY m.id_manzana, n;

    INSERT INTO precio_lote (id_lote, precio, fecha_inicio, motivo)
    SELECT l.id_lote, 40000, DATE '2025-01-01', 'Volumen de prueba'
    FROM   lote l JOIN manzana m ON m.id_manzana = l.id_manzana
    WHERE  m.id_sector = v_sector;

    -- Una venta en 12 cuotas por lote, vendidas entre enero de 2025 y agosto de 2026.
    CREATE TEMP TABLE vol_lote ON COMMIT DROP AS
    SELECT l.id_lote, ROW_NUMBER() OVER (ORDER BY l.id_lote) AS rn
    FROM   lote l JOIN manzana m ON m.id_manzana = l.id_manzana
    WHERE  m.id_sector = v_sector;
    ANALYZE vol_lote;

    INSERT INTO venta (id_lote, id_asesor, codigo_oficina, fecha_venta, modalidad, precio_lista,
                       descuento, inicial, plazo_meses, dia_pago, fecha_primera_cuota, estado_venta)
    SELECT x.id_lote,
           1 + x.rn % 5,
           (ARRAY['OFIC-CRDO', 'OFIC-LL', 'OFIC-MGG'])[1 + x.rn % 3],
           x.fecha_venta, 'CUOTAS', 40000, 0, 20000, 12, x.dia,
           (date_trunc('month', x.fecha_venta) + INTERVAL '1 month')::date + (x.dia - 1),
           'ACTIVA'
    FROM  (SELECT id_lote, rn,
                  DATE '2025-01-01' + (rn % 600)::int AS fecha_venta,
                  (1 + rn % 28)::int                  AS dia
           FROM   vol_lote) AS x;

    CREATE TEMP TABLE vol_venta ON COMMIT DROP AS
    SELECT v.id_venta, x.rn
    FROM   venta v JOIN vol_lote x ON x.id_lote = v.id_lote;
    ANALYZE vol_venta;

    -- Titular de cada venta (los clientes de prueba se repiten).
    INSERT INTO venta_participante (id_venta, id_persona, rol)
    SELECT id_venta, (ARRAY[1, 2, 3, 4, 5, 6, 7, 20, 21, 22, 23, 24])[1 + rn % 12], 'TITULAR'
    FROM   vol_venta;

    -- Cronogramas con la misma función que usa la API.
    PERFORM fn_generar_cronograma(id_venta) FROM vol_venta;

    -- Recibo de la inicial de cada venta.
    INSERT INTO pago (codigo_oficina, nro_recibo, id_venta, fecha_hora, concepto, monto, medio_pago)
    SELECT v.codigo_oficina,
           u.ultimo + ROW_NUMBER() OVER (PARTITION BY v.codigo_oficina ORDER BY v.fecha_venta, v.id_venta),
           v.id_venta, v.fecha_venta + TIME '11:00', 'INICIAL', v.inicial, 'EFECTIVO'
    FROM   venta v
    JOIN   vol_venta vv ON vv.id_venta = v.id_venta
    JOIN  (SELECT codigo_oficina, COALESCE(MAX(nro_recibo), 0) AS ultimo
           FROM oficina LEFT JOIN pago USING (codigo_oficina) GROUP BY codigo_oficina) u
           ON u.codigo_oficina = v.codigo_oficina;

    -- Un recibo por cada cuota ya vencida, salvo los morosos: 1 de cada 25 ventas
    -- dejó de pagar después de su cuota (rn mod 7).
    WITH ultimo AS (
        SELECT codigo_oficina, MAX(nro_recibo) AS ultimo FROM pago GROUP BY codigo_oficina
    ),
    a_pagar AS (
        SELECT c.id_venta, c.nro_cuota, c.monto, c.fecha_vencimiento, v.codigo_oficina,
               u.ultimo + ROW_NUMBER() OVER (PARTITION BY v.codigo_oficina
                                             ORDER BY c.fecha_vencimiento, c.id_venta, c.nro_cuota) AS nro
        FROM   cuota c
        JOIN   venta v      ON v.id_venta = c.id_venta
        JOIN   vol_venta vv ON vv.id_venta = c.id_venta
        JOIN   ultimo u     ON u.codigo_oficina = v.codigo_oficina
        WHERE  c.fecha_vencimiento <= CURRENT_DATE
          AND  NOT (vv.rn % 25 = 0 AND c.nro_cuota > vv.rn % 7)
    ),
    nuevos AS (
        INSERT INTO pago (codigo_oficina, nro_recibo, id_venta, fecha_hora, concepto, monto, medio_pago)
        SELECT codigo_oficina, nro, id_venta, fecha_vencimiento + TIME '10:00', 'CUOTA', monto, 'EFECTIVO'
        FROM   a_pagar
        RETURNING id_pago, codigo_oficina, nro_recibo
    )
    INSERT INTO pago_cuota (id_pago, id_venta, nro_cuota, monto_aplicado)
    SELECT n.id_pago, a.id_venta, a.nro_cuota, a.monto
    FROM   nuevos n
    JOIN   a_pagar a ON a.codigo_oficina = n.codigo_oficina AND a.nro = n.nro_recibo;

    -- Estados de las cuotas (en bloque, más rápido que una venta a la vez).
    UPDATE cuota c SET estado_cuota = 'PAGADA'
    FROM   pago_cuota pc
    WHERE  pc.id_venta = c.id_venta AND pc.nro_cuota = c.nro_cuota
      AND  c.id_venta IN (SELECT id_venta FROM vol_venta);

    UPDATE cuota c SET estado_cuota = 'VENCIDA'
    WHERE  c.estado_cuota = 'PENDIENTE' AND c.fecha_vencimiento < CURRENT_DATE
      AND  c.id_venta IN (SELECT id_venta FROM vol_venta);

    -- Ventas que ya pagaron las 12 cuotas: venta y lote CANCELADOS.
    UPDATE venta v SET estado_venta = 'CANCELADA'
    WHERE  v.id_venta IN (SELECT id_venta FROM vol_venta)
      AND  NOT EXISTS (SELECT 1 FROM cuota c WHERE c.id_venta = v.id_venta AND c.estado_cuota <> 'PAGADA');

    UPDATE lote l SET estado_lote = 'CANCELADO'
    FROM   venta v
    WHERE  v.id_lote = l.id_lote AND v.estado_venta = 'CANCELADA'
      AND  v.id_venta IN (SELECT id_venta FROM vol_venta);

    UPDATE oficina o
    SET    ultimo_nro_recibo = (SELECT COALESCE(MAX(p.nro_recibo), 0) FROM pago p
                                WHERE p.codigo_oficina = o.codigo_oficina);
END $$;

COMMIT;

ANALYZE;

SELECT 'venta' AS tabla, COUNT(*) AS filas FROM venta
UNION ALL SELECT 'cuota', COUNT(*) FROM cuota
UNION ALL SELECT 'cuotas no pagadas', COUNT(*) FROM cuota WHERE estado_cuota <> 'PAGADA'
UNION ALL SELECT 'cuotas vencidas sin pagar', COUNT(*) FROM cuota
          WHERE estado_cuota <> 'PAGADA' AND fecha_vencimiento < CURRENT_DATE
UNION ALL SELECT 'pago', COUNT(*) FROM pago
UNION ALL SELECT 'pago_cuota', COUNT(*) FROM pago_cuota;
