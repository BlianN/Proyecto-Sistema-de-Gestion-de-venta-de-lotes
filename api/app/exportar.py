"""Exportación común de reportes a JSON, CSV o Excel.

La usan los reportes de morosidad (módulo 3) y de planilla (módulo 4):
cada reporte arma sus filas con SQL y llama a exportar() con el formato pedido.
"""
import csv
import io
from datetime import date, datetime
from decimal import Decimal

from fastapi.responses import StreamingResponse
from openpyxl import Workbook
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter

TIPO_EXCEL = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"


def exportar(filas: list[dict], columnas: dict[str, str], formato: str, nombre: str, *,
             titulo: str, parametros: list[tuple[str, object]], sumables: set[str] = frozenset()):
    """Devuelve las filas en el formato pedido.

    columnas:   {nombre de la columna en el SQL: encabezado que verá el usuario}, en orden.
    nombre:     nombre del archivo descargado, sin extensión.
    titulo:     nombre del reporte (hoja de parámetros del Excel).
    parametros: filtros usados, para dejarlos anotados en el Excel.
    sumables:   columnas que llevan total al pie en el Excel.
    """
    if formato == "csv":
        return _como_csv(filas, columnas, nombre)
    if formato == "xlsx":
        return _como_excel(filas, columnas, nombre, titulo, parametros, sumables)
    return {"parametros": dict(parametros), "total_filas": len(filas), "filas": filas}


def _como_csv(filas, columnas, nombre) -> StreamingResponse:
    buffer = io.StringIO()
    buffer.write("﻿")  # BOM: para que Excel abra bien las tildes
    escritor = csv.writer(buffer)
    escritor.writerow(columnas.values())
    for f in filas:
        escritor.writerow([f[c] for c in columnas])
    return StreamingResponse(
        iter([buffer.getvalue()]),
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{nombre}.csv"'},
    )


def _como_excel(filas, columnas, nombre, titulo, parametros, sumables) -> StreamingResponse:
    libro = Workbook()
    hoja = libro.active
    hoja.title = titulo[:31]                      # Excel admite hasta 31 caracteres
    claves = list(columnas)

    hoja.append(list(columnas.values()))
    for celda in hoja[1]:
        celda.font = Font(bold=True, color="FFFFFF")
        celda.fill = PatternFill("solid", fgColor="1F4E78")
        celda.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
    hoja.row_dimensions[1].height = 32

    for f in filas:
        hoja.append([float(f[c]) if isinstance(f[c], Decimal) else f[c] for c in claves])

    # Fila de totales con fórmulas de Excel.
    if filas and sumables:
        ultima = len(filas) + 1
        hoja.append(["TOTAL" if i == 0 else
                     (f"=SUM({get_column_letter(i + 1)}2:{get_column_letter(i + 1)}{ultima})"
                      if c in sumables else "")
                     for i, c in enumerate(claves)])
        for celda in hoja[ultima + 1]:
            celda.font = Font(bold=True)

    # Formato según el tipo de dato de cada columna, y ancho según el encabezado.
    for i, c in enumerate(claves, start=1):
        letra = get_column_letter(i)
        ejemplo = next((f[c] for f in filas if f[c] is not None), None)
        if isinstance(ejemplo, Decimal):
            formato = "#,##0.00"
        elif isinstance(ejemplo, (date, datetime)):
            formato = "dd/mm/yyyy"
        else:
            formato = None
        if formato:
            for celda in hoja[letra][1:]:
                celda.number_format = formato
        hoja.column_dimensions[letra].width = max(12, min(40, len(columnas[c]) + 4))
    hoja.freeze_panes = "A2"

    hoja_param = libro.create_sheet("Parámetros")
    for fila in [("Reporte", titulo), *parametros, ("Generado", date.today())]:
        hoja_param.append([fila[0], "Todos" if fila[1] is None else fila[1]])
    hoja_param.column_dimensions["A"].width = 30
    hoja_param.column_dimensions["B"].width = 34

    salida = io.BytesIO()
    libro.save(salida)
    salida.seek(0)
    return StreamingResponse(
        salida,
        media_type=TIPO_EXCEL,
        headers={"Content-Disposition": f'attachment; filename="{nombre}.xlsx"'},
    )
