"""Entregable 8: Auditoría de cambios guardada en JSONB.

La tabla auditoria la llena sola el trigger fn_auditoria (db/05_auditoria_jsonb.sql)
cada vez que se inserta, modifica o borra una venta, un pago, un lote, un precio o
un sueldo. Por eso aquí solo hay consultas: el historial no se edita.

Operadores JSONB usados:
  ->  / ->>   sacar un campo del JSON (como JSON / como texto)
  @>          "contiene": el JSON de la izquierda incluye al de la derecha (usa índice GIN)
  ?           "tiene la clave": el JSON tiene ese campo (usa índice GIN)
"""
import json
from datetime import date

from fastapi import APIRouter, HTTPException, Query

from app.db import consultar, consultar_uno, exigir

router = APIRouter()

T_AUDI = "Auditoría (JSONB)"

# Tablas auditadas y su clave primaria.
TABLAS = {
    "venta": "id_venta",
    "pago": "id_pago",
    "lote": "id_lote",
    "precio_lote": "id_precio",
    "sueldo": "id_sueldo",
}


def _validar_tabla(tabla: str | None) -> None:
    if tabla is not None and tabla not in TABLAS:
        raise HTTPException(422, f"Tabla no auditada. Opciones: {', '.join(TABLAS)}")


@router.get("/auditoria", tags=[T_AUDI], summary="Listar cambios registrados (más recientes primero)")
def listar_auditoria(tabla: str | None = Query(None, description="venta, pago, lote, precio_lote o sueldo"),
                     operacion: str | None = Query(None, description="INSERT, UPDATE o DELETE"),
                     desde: date | None = None, hasta: date | None = None,
                     limite: int = Query(50, ge=1, le=500), desplazamiento: int = Query(0, ge=0)):
    _validar_tabla(tabla)
    return consultar(
        """
        SELECT id_auditoria, tabla, operacion, clave, cambios, datos_antes, datos_despues,
               usuario_bd, fecha_hora
        FROM   auditoria
        WHERE  (%(tabla)s::varchar     IS NULL OR tabla = %(tabla)s)
          AND  (%(operacion)s::varchar IS NULL OR operacion = %(operacion)s)
          AND  (%(desde)s::date        IS NULL OR fecha_hora >= %(desde)s)
          AND  (%(hasta)s::date        IS NULL OR fecha_hora <  %(hasta)s::date + 1)
        ORDER  BY fecha_hora DESC, id_auditoria DESC
        LIMIT  %(limite)s OFFSET %(desplazamiento)s
        """,
        {"tabla": tabla, "operacion": operacion, "desde": desde, "hasta": hasta,
         "limite": limite, "desplazamiento": desplazamiento},
    )


@router.get("/auditoria/resumen", tags=[T_AUDI], summary="Cantidad de cambios por tabla y operación")
def resumen_auditoria():
    return consultar(
        """
        SELECT tabla, operacion, COUNT(*) AS cantidad,
               MIN(fecha_hora) AS primer_cambio, MAX(fecha_hora) AS ultimo_cambio
        FROM   auditoria
        GROUP  BY tabla, operacion
        ORDER  BY tabla, operacion
        """
    )


@router.get("/auditoria/historial/{tabla}/{id_registro}", tags=[T_AUDI],
            summary="Historial completo de un registro (clave @> JSON)")
def historial_registro(tabla: str, id_registro: int):
    """Ejemplo: /auditoria/historial/venta/11 muestra la creación de la venta 11 y
    cada cambio de estado, con los valores antes y después."""
    _validar_tabla(tabla)
    clave = json.dumps({TABLAS[tabla]: id_registro})
    filas = consultar(
        """
        SELECT id_auditoria, operacion, fecha_hora, usuario_bd, cambios,
               CASE WHEN operacion = 'INSERT' THEN datos_despues END AS datos_creados,
               CASE WHEN operacion = 'DELETE' THEN datos_antes   END AS datos_borrados
        FROM   auditoria
        WHERE  tabla = %s
          AND  clave @> %s::jsonb
        ORDER  BY fecha_hora, id_auditoria
        """,
        (tabla, clave),
    )
    if not filas:
        raise HTTPException(404, f"No hay historial para {tabla} {id_registro}")
    return {"tabla": tabla, "clave": json.loads(clave), "cambios_registrados": len(filas), "historial": filas}


@router.get("/auditoria/cambios-de-campo", tags=[T_AUDI],
            summary="Cada vez que cambió un campo: valor antes y después (cambios ? 'campo')")
def cambios_de_campo(tabla: str = Query(examples=["lote"]),
                     campo: str = Query(examples=["estado_lote"]),
                     limite: int = Query(100, ge=1, le=1000)):
    """Ejemplo: tabla=lote y campo=estado_lote lista cada cambio de estado de los lotes.
    Con columnas fijas haría falta una consulta distinta por cada campo; aquí el nombre
    del campo es un dato."""
    _validar_tabla(tabla)
    return consultar(
        """
        SELECT id_auditoria, fecha_hora, clave,
               cambios -> %(campo)s ->> 'antes'   AS valor_antes,
               cambios -> %(campo)s ->> 'despues' AS valor_despues
        FROM   auditoria
        WHERE  tabla = %(tabla)s
          AND  operacion = 'UPDATE'
          AND  cambios ? %(campo)s
        ORDER  BY fecha_hora DESC, id_auditoria DESC
        LIMIT  %(limite)s
        """,
        {"tabla": tabla, "campo": campo, "limite": limite},
    )


@router.get("/auditoria/buscar", tags=[T_AUDI],
            summary="Buscar registros cuyo contenido incluya un JSON (@>, usa el índice GIN)")
def buscar_auditoria(contiene: str = Query(description='JSON a buscar, ej. {"estado_venta": "ANULADA"}',
                                           examples=['{"estado_recibo": "ANULADO"}']),
                     en: str = Query("despues", pattern="^(antes|despues)$",
                                     description="Buscar en la fila de antes o de después del cambio"),
                     tabla: str | None = None,
                     limite: int = Query(100, ge=1, le=1000)):
    _validar_tabla(tabla)
    try:
        filtro = json.loads(contiene)
    except json.JSONDecodeError:
        raise HTTPException(422, "El parámetro 'contiene' no es un JSON válido")
    if not isinstance(filtro, dict):
        raise HTTPException(422, "El parámetro 'contiene' debe ser un objeto JSON: {\"campo\": valor}")

    columna = "datos_despues" if en == "despues" else "datos_antes"
    return consultar(
        f"""
        SELECT id_auditoria, tabla, operacion, clave, fecha_hora, {columna} AS datos
        FROM   auditoria
        WHERE  {columna} @> %(filtro)s::jsonb
          AND  (%(tabla)s::varchar IS NULL OR tabla = %(tabla)s)
        ORDER  BY fecha_hora DESC, id_auditoria DESC
        LIMIT  %(limite)s
        """,
        {"filtro": json.dumps(filtro), "tabla": tabla, "limite": limite},
    )


@router.get("/auditoria/{id_auditoria}", tags=[T_AUDI], summary="Ver un cambio")
def ver_auditoria(id_auditoria: int):
    fila = consultar_uno("SELECT * FROM auditoria WHERE id_auditoria = %s", (id_auditoria,))
    return exigir(fila, "Registro de auditoría", id_auditoria)
