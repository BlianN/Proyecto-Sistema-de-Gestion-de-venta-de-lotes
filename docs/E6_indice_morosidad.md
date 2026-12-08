# Entregable 6 · Índice parcial para el reporte de morosidad

## La consulta

`GET /morosidad` es el reporte diario de cobranza. Para cada venta atrasada muestra:

- la deuda vencida y los días de atraso;
- la lista en la que está: **ROJA** desde el primer día de atraso, **NEGRA** con más de 2 meses y **ABANDONO** con más de 5;
- la alerta de penalidad.

Su primer paso es encontrar las cuotas vencidas sin pagar:

```sql
SELECT c.id_venta, c.nro_cuota, c.fecha_vencimiento, c.monto
FROM   cuota c
WHERE  c.estado_cuota <> 'PAGADA'
  AND  c.fecha_vencimiento < CURRENT_DATE
```

## El problema

La tabla `cuota` crece unas 12 filas por cada venta, y casi todas terminan PAGADAS o todavía no vencen. Con 240 000 cuotas, solo 5 629 están vencidas y sin pagar, el 2,3 %. Sin índice, PostgreSQL lee la tabla completa y descarta el 97,7 % de las filas.

## El índice (`db/07_indices_m3.sql`)

```sql
CREATE INDEX ix_cuota_impagas_vencimiento
    ON cuota (fecha_vencimiento)
    INCLUDE (id_venta, nro_cuota, monto)
    WHERE estado_cuota <> 'PAGADA';
```

Por qué este índice y no otro:

| Decisión | Motivo |
|---|---|
| **Parcial** (`WHERE estado_cuota <> 'PAGADA'`) | Solo guarda las cuotas no pagadas, una minoría que se mantiene pequeña porque las cuotas salen del índice al pagarse. Mide 1,9 MB, frente a los 25 MB de la tabla. |
| **Ordenado por `fecha_vencimiento`** | La condición `fecha_vencimiento < CURRENT_DATE` es un rango: el índice va directo a las cuotas ya vencidas. |
| **`INCLUDE (id_venta, nro_cuota, monto)`** | La consulta toma esas columnas del propio índice, sin leer la tabla (*Index Only Scan*). |

## Evidencia: plan de ejecución antes y después

Se reproduce con la base recién creada:

```bash
docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/volumen_m3_cobranza.sql
docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/e6_explain_m3_morosidad.sql
```

El primer script crea 20 000 ventas, 240 000 cuotas y unos 210 000 recibos, y tarda alrededor de 30 segundos. El segundo borra el índice, ejecuta `EXPLAIN (ANALYZE, BUFFERS)`, crea el índice y lo vuelve a ejecutar. La salida completa está en [`evidencias/e6_m3_morosidad_explain.txt`](evidencias/e6_m3_morosidad_explain.txt).

| | Antes (sin índice) | Después (con índice) |
|---|---|---|
| Cómo lee la tabla `cuota` | `Seq Scan on cuota`: lee las 240 092 filas y descarta 234 463 | `Index Only Scan using ix_cuota_impagas_vencimiento`: solo las 5 629 vencidas, con `Heap Fetches: 0` |
| Tiempo de esa lectura | 18,0 ms | **0,8 ms** (unas 23 veces menos) |
| Tiempo total de la consulta | 31,7 ms | **14,8 ms** (menos de la mitad) |
| Páginas leídas en toda la consulta | 20 102 | 16 923 |

El tiempo que queda después del índice es la búsqueda de los pagos de cada cuota vencida. Esa búsqueda ya usa el índice `ix_pago_cuota_cuota` del módulo 3.

En cada PC los milisegundos cambian. Lo que se compara es el tipo de lectura de la tabla `cuota` (Seq Scan contra Index Only Scan) y la proporción entre los tiempos. El script desactiva JIT y el paralelismo solo durante la medición, para que la comparación sea repetible.

Para volver a la base normal: `docker compose down -v` y luego `docker compose up --build`.
