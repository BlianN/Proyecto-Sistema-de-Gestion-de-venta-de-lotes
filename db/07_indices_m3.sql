-- =====================================================================
-- ENTREGABLE 6: ÍNDICE DEL REPORTE DE MOROSIDAD (MÓDULO 3)
-- =====================================================================

BEGIN;

CREATE INDEX ix_cuota_impagas_vencimiento
    ON cuota (fecha_vencimiento)
    INCLUDE (id_venta, nro_cuota, monto)
    WHERE estado_cuota <> 'PAGADA';

COMMIT;
