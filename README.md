# Sistema de Gestión de Venta de Lotes

API backend para gestionar la venta de lotes de una inmobiliaria de Arequipa: proyectos de urbanización, lotes y precios, clientes, separaciones, ventas al contado y en cuotas, cobranza con recibos por oficina, comisiones de asesores y sueldos del personal.

## Integrantes y módulos

- Escobar Aguilar Mijael Pol (BlianN)
- Anci alvarez Ian Lucian enoc
- Calancho Llerena Diego Miguel

| Integrante | Módulo | Tablas |
|---|---|---|
| Ian Luciana Enoc Anci Alvarez | 1. Proyectos y Lotes | proyecto, sector, manzana, lote, precio_lote |
| Diego Miguel Calancho Llerena | 2. Ventas | persona, persona_natural, persona_juridica, asesor, separacion, venta, venta_participante |
| Mijael Pol Escobar Aguilar | 3. Cobranza y Comisiones | oficina, cuenta_bancaria, cuota, pago, pago_cuota, comision, pago_comision |
| Ian Luciana Enoc Anci Alvarez | 4. Personal y Sueldos | empleado, sueldo, pago_sueldo |
| Diego Miguel Calancho Llerena | Reportes | ventas por proyecto y asesor, exportable a CSV y Excel |

## Requisitos

- [Docker Desktop](https://www.docker.com/products/docker-desktop/), abierto y en ejecución.
- [Git](https://git-scm.com/).

## Cómo levantar el proyecto

```bash
git clone https://github.com/BlianN/Proyecto-Sistema-de-Gestion-de-venta-de-lotes.git
cd Proyecto-Sistema-de-Gestion-de-venta-de-lotes
docker compose up --build
```
- **Base de datos:** `localhost:5433`, base `inmobiliaria`, usuario `inmobiliaria`, contraseña `inmobiliaria`.

Comandos útiles:

| Para | Comando |
|---|---|
| Detener | `Ctrl + C`, o `docker compose down` |
| Borrar la base y crearla de nuevo con los datos de prueba | `docker compose down -v` y luego `docker compose up --build` |
| Abrir una consola SQL | `docker compose exec db psql -U inmobiliaria -d inmobiliaria` |
| Levantar también pgAdmin (en <http://localhost:5050>) | `docker compose --profile herramientas up --build` |

## Cómo se crea la base de datos

La primera vez que arranca el contenedor `db`, PostgreSQL ejecuta en orden alfabético los scripts de la carpeta `db/`. Ese orden resuelve las dependencias entre módulos:

| Archivo | Contenido |
|---|---|
| `01_m1_proyectos_lotes.sql` | Tablas del módulo 1 |
| `02_m2_ventas.sql` | Tablas del módulo 2 y triggers de personas y ventas |
| `03_m3_cobranza.sql` | Tablas del módulo 3, la FK venta → oficina y las funciones `fn_generar_cronograma` y `fn_recalcular_estado_cuotas` |
| `04_m4_personal.sql` | Tablas del módulo 4 |
| `05_auditoria_jsonb.sql` | Entregable 8: tabla `auditoria` en JSONB, trigger genérico e índices GIN |
| `06_indices_m2.sql` | Entregable 6: índice de trigramas para buscar clientes por nombre |
| `07_indices_m3.sql` | Entregable 6: índice parcial de cuotas vencidas sin pagar |
| `11_datos_m1.sql` … `15_datos_m4.sql` | Datos de prueba: 5 proyectos, 35 lotes, 24 personas, 20 ventas, 92 cuotas, 55 recibos, etc. |

Para recrear la base sin Docker, se ejecutan los mismos archivos en ese orden con `psql -f`.

Las subcarpetas `db/optimizacion/` y `db/transacciones/` no se ejecutan solas: son las pruebas de los entregables 6 y 7, y se corren a mano (ver más abajo).

## Estructura

```
├── docker-compose.yml       PostgreSQL + API (+ pgAdmin opcional)
├── .env.example             Variables (puertos y credenciales)
├── db/                      Scripts SQL: tablas, restricciones, funciones, triggers, índices y datos
│   ├── optimizacion/        Volumen de datos y EXPLAIN antes/después (entregable 6)
│   └── transacciones/       La transacción de pago en SQL puro (entregable 7)
├── docs/                    Explicación y evidencias de los entregables 6, 7 y 8
├── pruebas/                 Pruebas de concurrencia (entregable 7)
└── api/
    ├── Dockerfile
    ├── requirements.txt     fastapi, uvicorn, psycopg (driver, sin ORM), openpyxl
    └── app/
        ├── main.py          Arranque; registra solo los routers de app/routers/
        ├── db.py            Conexión, transacciones (BEGIN/COMMIT/ROLLBACK) y errores
        ├── schemas/         Modelos de entrada de cada módulo
        └── routers/         Endpoints de cada módulo (SQL escrito a mano)
```

## Endpoints

Hay **CRUD completo de las 22 tablas** (listar, ver, crear, actualizar y eliminar). Los procesos que tocan 3 o más tablas en una sola transacción son:

| Endpoint | Módulo | Qué hace |
|---|---|---|
| `POST /proyectos/completo` | 1 | Crea el proyecto con sus sectores, manzanas, lotes y precios (inserción en cascada). Si falla un lote, se deshace todo. |
| `PUT /lotes/{id}/precio` | 1 | Cierra el precio vigente y registra el nuevo (historial de precios). |
| `POST /empleados/completo` | 4 | Contrata: persona + persona_natural + empleado + sueldo. |
| `PUT /empleados/{id}/sueldo` | 4 | Cierra el sueldo vigente y registra el nuevo. |
| `POST /separaciones/registrar` | 2 | Separa un lote: crea la separación y marca el lote como SEPARADO. |
| `POST /ventas/registrar` | 2 | Hace todo esto en una sola transacción:<br>• bloquea el lote y toma su precio vigente;<br>• inserta la venta y sus participantes;<br>• convierte la separación;<br>• cambia el estado del lote;<br>• genera el cronograma de cuotas. |
| `PUT /ventas/{id}/anular` | 2 | Anula una venta sin pagos, borra su cronograma y libera el lote. |
| `POST /pagos/registrar` | 3 | Hace todo esto en una sola transacción:<br>• emite el recibo con el correlativo de la oficina, bloqueado para que dos pagos simultáneos no repitan número;<br>• reparte el monto entre las cuotas más antiguas;<br>• actualiza los estados de las cuotas;<br>• si la venta queda pagada, cierra la venta y el lote. |
| `PUT /pagos/{id}/anular` | 3 | Anula un recibo y recalcula las cuotas, la venta y el lote. |
| `GET /estado-cuenta/{id_venta}` | 3 | Muestra el cronograma con lo pagado y el saldo de cada cuota. |

Reportes con `GROUP BY` y `HAVING`. Los tres se exportan con `formato=json`, `formato=csv` o `formato=xlsx` (Excel con fila de totales y hoja de parámetros):

| Endpoint | Módulo | Tablas que une | Qué agrupa | `HAVING` |
|---|---|---|---|---|
| `GET /reportes/ventas-por-asesor` | 2 | 8 | Ventas por proyecto y asesor: cantidad, monto vendido, descuentos y ticket promedio | Asesores con al menos `min_ventas` ventas |
| `GET /morosidad` | 3 | 8 | Cuotas vencidas por venta: deuda, días de atraso y lista ROJA (desde el primer día), NEGRA (más de 2 meses) o de ABANDONO (más de 5 meses) | Ventas con al menos `min_cuotas_vencidas` cuotas y `deuda_minima` |
| `GET /reportes/planilla` | 4 | 4 | Sueldos pagados por mes y oficina, comparados con el sueldo vigente | Oficinas cuyo total del mes llega a `monto_minimo` |

Otras consultas:

| Endpoint | Módulo | Qué hace |
|---|---|---|
| `GET /personas-naturales/buscar?texto=` | 2 | Busca clientes por parte del nombre. |
| `GET /auditoria/...` | 8 | Historial de cambios de un registro y búsquedas dentro del JSON (`@>`, `?`, `->>`). |

| Código | Cuándo |
|---|---|
| **409** | `UNIQUE` o `FOREIGN KEY` |
| **422** | `CHECK`, `NOT NULL` o reglas de los triggers |
| **404** | El registro no existe |

## Entregables 6, 7 y 8

| Entregable | Documentación | Cómo probarlo |
|---|---|---|
| 6. Optimización (índices) | [`docs/E6_indice_morosidad.md`](docs/E6_indice_morosidad.md)<br>[`docs/E6_indice_busqueda_clientes.md`](docs/E6_indice_busqueda_clientes.md) | Cargar el volumen de datos y ejecutar el `EXPLAIN` de antes y después, con los scripts de `db/optimizacion/` |
| 7. Transacciones (ACID) | [`docs/E7_transacciones.md`](docs/E7_transacciones.md) | `docker compose exec api python pruebas/concurrencia_pagos.py`<br>`docker compose exec api python pruebas/concurrencia_ventas.py` |
| 8. JSONB | [`docs/E8_auditoria_jsonb.md`](docs/E8_auditoria_jsonb.md) | Endpoints de la sección **Auditoría (JSONB)** en `/docs` |

Las evidencias obtenidas están en `docs/evidencias/`. Las pruebas agregan datos: para volver a la base original, `docker compose down -v` y luego `docker compose up --build`.
