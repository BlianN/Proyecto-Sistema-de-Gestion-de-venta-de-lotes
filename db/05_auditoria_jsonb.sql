-- =====================================================================
-- ENTREGABLE 8: AUDITORÍA DE CAMBIOS EN JSONB
-- =====================================================================

BEGIN;

CREATE TABLE auditoria (
    id_auditoria   BIGSERIAL     PRIMARY KEY,
    tabla          VARCHAR(40)   NOT NULL,
    operacion      VARCHAR(6)    NOT NULL,
    clave          JSONB         NOT NULL,     -- clave primaria del registro, ej. {"id_venta": 5}
    datos_antes    JSONB,                      -- fila antes del cambio (UPDATE y DELETE)
    datos_despues  JSONB,                      -- fila después del cambio (INSERT y UPDATE)
    cambios        JSONB,                      -- solo en UPDATE: {"campo": {"antes": x, "despues": y}}
    usuario_bd     VARCHAR(63)   NOT NULL DEFAULT current_user,
    fecha_hora     TIMESTAMP     NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT ck_auditoria_operacion CHECK (operacion IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT ck_auditoria_clave     CHECK (jsonb_typeof(clave) = 'object'),
    -- Cada operación guarda lo que le corresponde.
    CONSTRAINT ck_auditoria_datos CHECK (
           (operacion = 'INSERT' AND datos_antes IS NULL     AND datos_despues IS NOT NULL AND cambios IS NULL)
        OR (operacion = 'UPDATE' AND datos_antes IS NOT NULL AND datos_despues IS NOT NULL AND cambios IS NOT NULL)
        OR (operacion = 'DELETE' AND datos_antes IS NOT NULL AND datos_despues IS NULL     AND cambios IS NULL)
    )
);

-- Historial de un registro:   WHERE tabla = 'venta' AND clave @> '{"id_venta": 5}'
CREATE INDEX ix_auditoria_clave ON auditoria USING gin (clave jsonb_path_ops);
-- Buscar por contenido:       WHERE datos_despues @> '{"estado_venta": "ANULADA"}'
CREATE INDEX ix_auditoria_datos_despues ON auditoria USING gin (datos_despues jsonb_path_ops);
-- Qué campos cambiaron:       WHERE cambios ? 'estado_lote'
CREATE INDEX ix_auditoria_cambios ON auditoria USING gin (cambios);
-- Listados por tabla y fecha.
CREATE INDEX ix_auditoria_tabla_fecha ON auditoria (tabla, fecha_hora DESC);

-- ---------------------------------------------------------------------
-- fn_auditoria(): trigger genérico. Sirve para cualquier tabla.
-- Sus argumentos son los nombres de las columnas de la clave primaria,
-- por ejemplo fn_auditoria('id_venta').
-- Para cargas masivas (pruebas de rendimiento) se puede apagar en una
-- transacción con:  SET LOCAL auditoria.desactivada = 'on';
-- ---------------------------------------------------------------------
CREATE FUNCTION fn_auditoria() RETURNS trigger AS $$
DECLARE
    v_antes   JSONB;
    v_despues JSONB;
    v_fila    JSONB;
    v_clave   JSONB;
    v_cambios JSONB;
BEGIN
    IF current_setting('auditoria.desactivada', true) = 'on' THEN
        RETURN NULL;
    END IF;

    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_antes := to_jsonb(OLD);
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        v_despues := to_jsonb(NEW);
    END IF;
    v_fila := COALESCE(v_despues, v_antes);

    -- Clave primaria del registro, armada con los nombres recibidos como argumentos.
    SELECT jsonb_object_agg(col, v_fila -> col)
    INTO   v_clave
    FROM   unnest(TG_ARGV) AS col;

    IF TG_OP = 'UPDATE' THEN
        -- Solo los campos cuyo valor cambió.
        SELECT jsonb_object_agg(d.key, jsonb_build_object('antes', a.value, 'despues', d.value))
        INTO   v_cambios
        FROM   jsonb_each(v_despues) AS d
        JOIN   jsonb_each(v_antes)   AS a ON a.key = d.key
        WHERE  d.value IS DISTINCT FROM a.value;

        IF v_cambios IS NULL THEN
            RETURN NULL;      -- UPDATE que no cambió nada: no se registra
        END IF;
    END IF;

    INSERT INTO auditoria (tabla, operacion, clave, datos_antes, datos_despues, cambios)
    VALUES (TG_TABLE_NAME, TG_OP, v_clave, v_antes, v_despues, v_cambios);

    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

-- El historial no se edita ni se borra: solo se agregan filas.
CREATE FUNCTION fn_auditoria_inmutable() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'La auditoría no se puede modificar ni borrar (operación %)', TG_OP;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_auditoria_inmutable
    BEFORE UPDATE OR DELETE ON auditoria
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria_inmutable();

-- Tablas auditadas: las que mueven dinero o cambian el estado del negocio.
CREATE TRIGGER trg_auditoria_venta
    AFTER INSERT OR UPDATE OR DELETE ON venta
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria('id_venta');

CREATE TRIGGER trg_auditoria_pago
    AFTER INSERT OR UPDATE OR DELETE ON pago
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria('id_pago');

CREATE TRIGGER trg_auditoria_lote
    AFTER INSERT OR UPDATE OR DELETE ON lote
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria('id_lote');

CREATE TRIGGER trg_auditoria_precio_lote
    AFTER INSERT OR UPDATE OR DELETE ON precio_lote
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria('id_precio');

CREATE TRIGGER trg_auditoria_sueldo
    AFTER INSERT OR UPDATE OR DELETE ON sueldo
    FOR EACH ROW EXECUTE FUNCTION fn_auditoria('id_sueldo');

COMMIT;
