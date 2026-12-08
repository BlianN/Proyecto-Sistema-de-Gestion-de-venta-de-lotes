# Entregable 8 · Módulo híbrido con JSONB: auditoría de cambios

## Qué resuelve

La inmobiliaria necesita saber **qué cambió, cuándo y desde qué valor**. Por ejemplo, quién bajó un precio, cuándo se anuló un recibo o cómo pasó un lote de DISPONIBLE a RESERVADO.

Hoy eso se pierde en el Excel, porque cada edición sobrescribe el dato anterior. La tabla `auditoria` (`db/05_auditoria_jsonb.sql`) guarda automáticamente cada `INSERT`, `UPDATE` y `DELETE` de las tablas que mueven dinero o cambian el estado del negocio: `venta`, `pago`, `lote`, `precio_lote` y `sueldo`.

## El diseño

```sql
CREATE TABLE auditoria (
    id_auditoria   BIGSERIAL PRIMARY KEY,
    tabla          VARCHAR(40) NOT NULL,
    operacion      VARCHAR(6)  NOT NULL,   -- INSERT, UPDATE o DELETE
    clave          JSONB NOT NULL,         -- {"id_venta": 5}
    datos_antes    JSONB,                  -- la fila completa antes del cambio
    datos_despues  JSONB,                  -- la fila completa después del cambio
    cambios        JSONB,                  -- en UPDATE: {"estado_lote": {"antes": "DISPONIBLE", "despues": "RESERVADO"}}
    usuario_bd     VARCHAR(63) NOT NULL DEFAULT current_user,
    fecha_hora     TIMESTAMP   NOT NULL DEFAULT clock_timestamp()
);
```

- **Un solo trigger para todas las tablas:** `fn_auditoria()` convierte la fila con `to_jsonb(OLD)` y `to_jsonb(NEW)`. En un `UPDATE` calcula solo los campos que cambiaron, con `jsonb_each`, y no registra los `UPDATE` que no cambian nada. Recibe como argumentos los nombres de la clave primaria, por ejemplo `fn_auditoria('id_venta')`.
- **Inmutable:** otro trigger impide modificar o borrar el historial.
- **Se puede apagar en cargas masivas:** con `SET LOCAL auditoria.desactivada = 'on'`, como en los scripts de volumen del entregable 6.
- **Cuatro índices:**

| Índice | Tipo | Para qué consulta |
|---|---|---|
| `ix_auditoria_clave` | GIN `jsonb_path_ops` | `clave @> '{"id_venta": 11}'` |
| `ix_auditoria_datos_despues` | GIN `jsonb_path_ops` | `datos_despues @> '{"estado_recibo": "ANULADO"}'` |
| `ix_auditoria_cambios` | GIN | `cambios ? 'estado_lote'` |
| `ix_auditoria_tabla_fecha` | B-tree | Listados por tabla y fecha |

## Por qué JSONB y no el modelo relacional

| | Modelo relacional | JSONB (lo implementado) |
|---|---|---|
| Tablas de historial | Una por cada tabla auditada (`venta_historial`, `pago_historial`, …), con sus mismas columnas | **Una sola** tabla para las cinco |
| Triggers | Uno distinto por tabla, que nombra cada columna | **Una sola función** genérica |
| Si una tabla gana una columna | Hay que cambiar su tabla de historial y su trigger | **Nada:** la nueva columna aparece sola en el JSON |
| "¿Qué campos cambiaron?" | Comparar columna por columna | Ya está en `cambios`, solo con lo que cambió |
| Buscar por un valor dentro del registro | Una consulta distinta por tabla y columna | `@>` sobre cualquier campo, con índice GIN |

La auditoría es un dato **semi-estructurado**: cada tabla tiene columnas distintas, y el registro solo se lee y se busca, nunca se actualiza. Para eso JSONB es más simple y flexible. Los datos del negocio (ventas, pagos, lotes) siguen en tablas relacionales, con sus `CHECK` y claves foráneas. Por eso el proyecto es **híbrido**.

## Endpoints (`api/app/routers/auditoria.py`)

| Endpoint | Operador JSONB | Ejemplo |
|---|---|---|
| `GET /auditoria` | — | Últimos cambios, filtrando por tabla, operación y fechas |
| `GET /auditoria/resumen` | — | Cantidad de cambios por tabla y operación (`GROUP BY`) |
| `GET /auditoria/historial/{tabla}/{id}` | `@>` | `/auditoria/historial/lote/7`: el lote 7 se creó y pasó de DISPONIBLE a RESERVADO |
| `GET /auditoria/cambios-de-campo?tabla=lote&campo=estado_lote` | `?`, `->`, `->>` | Cada cambio de estado de los lotes, con su valor antes y después |
| `GET /auditoria/buscar?contiene={"estado_recibo":"ANULADO"}` | `@>` | Los recibos anulados |
| `GET /auditoria/{id}` | — | Un cambio en detalle |

Ejemplo real de `GET /auditoria/historial/lote/7`, después de vender ese lote al contado:

```json
{
  "tabla": "lote", "clave": {"id_lote": 7}, "cambios_registrados": 2,
  "historial": [
    {"operacion": "INSERT", "datos_creados": {"id_lote": 7, "estado_lote": "DISPONIBLE", "...": "..."}},
    {"operacion": "UPDATE", "cambios": {"estado_lote": {"antes": "DISPONIBLE", "despues": "RESERVADO"}}}
  ]
}
```

## Cómo probarlo

1. Levantar el proyecto. Los datos de prueba ya generan unos 150 registros de auditoría.
2. Hacer cambios desde `/docs`. Por ejemplo, `PUT /lotes/8/precio`, `POST /ventas/registrar` o `PUT /pagos/{id}/anular`.
3. Consultarlos con los endpoints de la sección **Auditoría (JSONB)**.
