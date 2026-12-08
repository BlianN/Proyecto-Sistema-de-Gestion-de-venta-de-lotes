-- =====================================================================
-- ENTREGABLE 6: VOLUMEN DE DATOS PARA LA BÚSQUEDA DE CLIENTES
-- =====================================================================
-- Ejecutar a mano (no corre al crear la base):
--   docker compose exec db psql -U inmobiliaria -d inmobiliaria -f /docker-entrypoint-initdb.d/optimizacion/volumen_m2_personas.sql
-- Crea 100 000 personas naturales. Tarda unos segundos.
-- Para volver a la base normal: docker compose down -v

\timing on
BEGIN;

-- La auditoría (entregable 8) no registra esta carga masiva.
SET LOCAL auditoria.desactivada = 'on';

-- persona y persona_natural van en la misma transacción: el trigger diferido
-- revisa al COMMIT que cada persona tenga su fila de subtipo.
WITH nuevas AS (
    INSERT INTO persona (tipo_persona, direccion, telefono)
    SELECT 'N',
           'Calle ' || (1 + n % 400) || ' Nro ' || (1 + n % 900) || ', Arequipa',
           '9' || lpad(n::text, 8, '0')
    FROM   generate_series(1, 100000) AS n
    RETURNING id_persona
),
numeradas AS (
    SELECT id_persona, ROW_NUMBER() OVER (ORDER BY id_persona) AS n FROM nuevas
)
INSERT INTO persona_natural (id_persona, tipo_documento, nro_documento, nombres,
                             apellido_paterno, apellido_materno, nacionalidad)
SELECT id_persona,
       'DNI',
       (60000000 + n)::text,
       (ARRAY['Rosa', 'Carlos', 'Lucía', 'Miguel', 'Jorge', 'Ana', 'Pedro', 'Daniela', 'Luis',
              'Ricardo', 'Karla', 'Juan', 'Elsa', 'Patricia', 'Marco', 'Gladys', 'Silvia', 'Hugo',
              'Verónica', 'José', 'María', 'Fernando', 'Sofía', 'Andrés', 'Carmen', 'Raúl',
              'Diana', 'Óscar', 'Lourdes', 'Víctor'])[1 + n % 30],
       (ARRAY['Quispe', 'Mamani', 'Huamán', 'Condori', 'Flores', 'Paredes', 'Salas', 'Valdivia',
              'Choque', 'Cáceres', 'Mendoza', 'Béjar', 'Zevallos', 'Turpo', 'Vera', 'Tejada',
              'Ccama', 'Arce', 'Nina', 'Paz', 'Apaza', 'Chávez', 'Rivera', 'Gómez', 'Linares',
              'Núñez', 'Delgado', 'Pinto', 'Medina', 'Soto'])[1 + (n / 30) % 30],
       (ARRAY['Mamani', 'Quispe', 'Ccopa', 'Gutiérrez', 'Rondón', 'Cutipa', 'Apaza', 'Linares',
              'Huanca', 'Salinas', 'Núñez', 'Turpo', 'Delgado', 'Pinto', 'Huarca', 'Medina',
              'Soto', 'Ríos', 'Herrera', 'Torres', 'Ramos', 'Vargas', 'Castillo', 'Rojas',
              'Mendoza', 'Ccahuana', 'Llerena', 'Aguilar', 'Benavides', 'Zúñiga'])[1 + (n / 900) % 30],
       'Peruana'
FROM   numeradas;

COMMIT;

ANALYZE persona;
ANALYZE persona_natural;

SELECT COUNT(*) AS personas_naturales FROM persona_natural;
