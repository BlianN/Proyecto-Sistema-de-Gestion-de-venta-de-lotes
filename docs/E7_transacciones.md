# Entregable 7 · Gestión de transacciones (ACID)

## El proceso crítico: registrar un pago

`POST /pagos/registrar`, en `api/app/routers/m3_cobranza.py`, es la operación que mueve dinero. Toca hasta 7 tablas y escribe la transacción con SQL explícito:

```python
cur.execute("BEGIN")
try:
    # 1. UPDATE oficina SET ultimo_nro_recibo = ultimo_nro_recibo + 1 ... RETURNING
    # 2. SELECT ... FROM venta ... FOR UPDATE        (o la separación)
    # 3. INSERT INTO pago ...
    # 4. INSERT INTO pago_cuota ...  (reparte el monto entre las cuotas con saldo)
    #    SELECT fn_recalcular_estado_cuotas(...)
    # 5. UPDATE venta / UPDATE lote  (si con este pago la venta quedó pagada)
    cur.execute("COMMIT")
except Exception:
    cur.execute("ROLLBACK")
    raise
```

Un pago a medias sería grave: un recibo sin aplicar a sus cuotas, un número de recibo repetido o una venta marcada como pagada sin estarlo. Por eso todo el proceso es una sola unidad.

## Cómo se cumple cada propiedad ACID

| Propiedad | Cómo se cumple en el proyecto |
|---|---|
| **Atomicidad** | Si cualquier paso falla, `ROLLBACK` deshace todos, incluido el número de recibo ya tomado en el paso 1. Pasa lo mismo si falla una regla de negocio, un `CHECK` o un trigger. |
| **Consistencia** | Las reglas viven en la base y se revisan dentro de la transacción. Por ejemplo, `ck_pago_no_efectivo` (una transferencia necesita cuenta y número de operación), `ck_pago_arco` (un pago es de una venta o de una separación, no de ambas) y `uq_pago_recibo_oficina` (no se repite un recibo en la misma oficina). La API agrega las de cobranza, como no pagar más que la deuda o pagar al contado el saldo exacto. |
| **Aislamiento** | Dos bloqueos de fila evitan que dos transacciones choquen. El `UPDATE` de la oficina bloquea su correlativo de recibos hasta el `COMMIT`, así que un segundo cajero de la misma oficina espera su turno. El `SELECT … FOR UPDATE` de la venta impide que dos pagos de la misma venta se apliquen a la vez sobre las mismas cuotas. |
| **Durabilidad** | Después del `COMMIT`, PostgreSQL ya escribió el cambio en su registro de transacciones (WAL), así que el pago sobrevive aunque se apague el servidor. |

El registro de ventas, `POST /ventas/registrar`, sigue el mismo esquema. Bloquea el lote con `SELECT … FOR UPDATE`, y al `COMMIT` un trigger diferido revisa que la venta tenga exactamente un titular. Si no lo tiene, se deshace la venta completa.

## Evidencia

### 1. La transacción en SQL puro (`db/transacciones/e7_pago_en_sql.sql`)

Es el mismo proceso del endpoint, escrito paso a paso para verlo en `psql`:

```bash
docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/transacciones/e7_pago_en_sql.sql
```

- **Caso 1 → COMMIT:** el recibo N.º 11 de la oficina Miguel Grau queda guardado, y la cuota 4 de la venta 16 pasa a PARCIAL.
- **Caso 2 → ROLLBACK:** el correlativo sube a 12 dentro de la transacción. Luego el `INSERT` de una transferencia sin cuenta viola `ck_pago_no_efectivo`. Después del `ROLLBACK`, el correlativo vuelve a 11 y no existe ningún recibo 12.

Salida completa: [`evidencias/e7_pago_en_sql.txt`](evidencias/e7_pago_en_sql.txt).

### 2. Concurrencia de pagos (`pruebas/concurrencia_pagos.py`)

```bash
docker compose exec api python pruebas/concurrencia_pagos.py
```

- **Aislamiento:** 20 cajeros pagan **al mismo tiempo** en la misma oficina; una barrera hace que los 20 salgan juntos. Resultado: 20 de 20 aceptados, recibos 11 al 30, **sin repetidos ni huecos**.
- **Atomicidad:** dos pagos fallan después de tomar el número de recibo, uno por superar la deuda y otro por el `CHECK`. Resultado: el correlativo sigue en 30 y no queda ningún recibo a medias.

Salida: [`evidencias/e7_concurrencia_pagos.txt`](evidencias/e7_concurrencia_pagos.txt).

### 3. Concurrencia de ventas (`pruebas/concurrencia_ventas.py`, Diego)

```bash
docker compose exec api python pruebas/concurrencia_ventas.py
```

Diez asesores intentan vender **el mismo lote al mismo tiempo**. Resultado: 1 venta aceptada (201) y 9 rechazadas (409, "El lote no está disponible"), y una sola venta registrada para ese lote.

Aunque faltara el bloqueo, el índice único parcial `uq_venta_lote_activa` seguiría impidiendo la doble venta.

Salida: [`evidencias/e7_concurrencia_ventas.txt`](evidencias/e7_concurrencia_ventas.txt).

### 4. Ver el bloqueo con dos terminales (opcional, para la exposición)

Se abren dos terminales con `docker compose exec db psql -U inmobiliaria -d inmobiliaria`:

| Paso | Terminal A | Terminal B |
|---|---|---|
| 1 | `BEGIN;`<br>`UPDATE oficina SET ultimo_nro_recibo = ultimo_nro_recibo + 1 WHERE codigo_oficina = 'OFIC-MGG' RETURNING ultimo_nro_recibo;` → 11 | |
| 2 | | `BEGIN;`<br>la misma sentencia → **se queda esperando** |
| 3 | `COMMIT;` | se libera y devuelve **12**, no 11 |
| 4 | | `ROLLBACK;` (el correlativo queda en 11) |

Las pruebas agregan pagos y ventas. Para volver a la base original: `docker compose down -v` y luego `docker compose up --build`.
