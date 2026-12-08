# Entregable 6 · Índice de trigramas para buscar clientes por nombre

## La consulta

En la secretaría, cuando llega un cliente, se lo busca por una parte de su nombre: "Quispe Mam", "rosa quis". Eso hace `GET /personas-naturales/buscar?texto=...`:

```sql
SELECT ...
FROM   persona_natural pn
JOIN   persona p ON p.id_persona = pn.id_persona
WHERE  (pn.nombres || ' ' || pn.apellido_paterno || ' ' || COALESCE(pn.apellido_materno, ''))
       ILIKE '%' || 'Quispe Mam' || '%'
```

## El problema

Un `ILIKE '%texto%'`, con `%` al inicio, no puede usar un índice B-tree, porque el texto puede estar en cualquier parte del nombre. Con 100 000 clientes, PostgreSQL lee la tabla completa en cada búsqueda y descarta 99 899 filas para devolver 120.

## El índice (`db/06_indices_m2.sql`)

```sql
CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE INDEX ix_persona_natural_nombre_trgm
    ON persona_natural
    USING gin ((nombres || ' ' || apellido_paterno || ' ' || COALESCE(apellido_materno, '')) gin_trgm_ops);
```

Por qué este índice:

| Decisión | Motivo |
|---|---|
| **GIN de trigramas** (`pg_trgm`) | Parte cada nombre en grupos de 3 letras ("qui", "uis", "isp", …). Así encuentra las filas que contienen el texto buscado en cualquier posición, y sin importar mayúsculas. Un B-tree solo sirve para "empieza con". |
| **Sobre la expresión del nombre completo** | El texto puede ser parte del nombre, del primer apellido o del segundo. El índice guarda la misma expresión que usa el `WHERE`. Por eso el endpoint arma el nombre exactamente igual, en la constante `NOMBRE_COMPLETO` de `m2_ventas.py`. |
| **Mínimo 3 letras** | Un trigrama tiene 3 letras. Con menos, el índice no puede filtrar, así que el endpoint pide al menos 3. |

## Evidencia: plan de ejecución antes y después

Se reproduce con la base recién creada:

```bash
docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/volumen_m2_personas.sql
docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/e6_explain_m2_busqueda.sql
```

El primer script crea 100 000 personas naturales, con 27 000 combinaciones distintas de nombre y apellidos, y tarda unos segundos. El segundo borra el índice, ejecuta `EXPLAIN (ANALYZE, BUFFERS)`, crea el índice y lo vuelve a ejecutar. La salida completa está en [`evidencias/e6_m2_busqueda_explain.txt`](evidencias/e6_m2_busqueda_explain.txt).

| | Antes (sin índice) | Después (con índice) |
|---|---|---|
| Cómo lee `persona_natural` | `Seq Scan`: lee 100 019 filas y descarta 99 899 | `Bitmap Index Scan on ix_persona_natural_nombre_trgm`: va directo a las coincidencias |
| Tiempo total de la consulta | 64,3 ms | **1,9 ms** (unas 33 veces menos) |
| Páginas leídas | 1 407 | 401 |
| Tamaño | tabla de 8,2 MB | índice de 3,9 MB |

En cada PC los milisegundos cambian. Lo que se compara es el tipo de lectura (Seq Scan contra Bitmap Index Scan) y la proporción entre los tiempos. El script desactiva JIT y el paralelismo solo durante la medición, para que la comparación sea repetible.

Para volver a la base normal: `docker compose down -v` y luego `docker compose up --build`.
