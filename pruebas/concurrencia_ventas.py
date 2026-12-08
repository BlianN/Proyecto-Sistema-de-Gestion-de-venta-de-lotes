"""Entregable 7 - Prueba de la transacción de ventas: nadie vende dos veces el mismo lote.

Se ejecuta con la API levantada:
    docker compose exec api python pruebas/concurrencia_ventas.py

Diez asesores intentan vender EL MISMO lote AL MISMO TIEMPO (POST /ventas/registrar).
La transacción bloquea el lote con SELECT ... FOR UPDATE: el primero que lo toma
termina su venta y hace COMMIT; los demás esperan, ven que el lote ya no está
DISPONIBLE y su transacción hace ROLLBACK. Además, el índice único parcial
uq_venta_lote_activa impediría la doble venta aunque el bloqueo faltara.
Resultado esperado: 1 venta aceptada (201) y 9 rechazadas (409), y una sola venta
registrada para ese lote.
Solo usa la biblioteca estándar de Python (no hay que instalar nada).
"""
import json
import os
import sys
import threading
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

API = os.getenv("API_URL", "http://localhost:8000")
ASESORES = 10
CLIENTES = [1, 2, 3, 4, 5, 6, 7, 20, 21, 22]      # un cliente distinto por intento


def pedir(metodo: str, ruta: str, cuerpo: dict | None = None) -> tuple[int, dict | list]:
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    req = urllib.request.Request(API + ruta, data=datos, method=metodo,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def main() -> None:
    disponibles = [l for l in pedir("GET", "/lotes?estado=DISPONIBLE&limite=1000")[1]
                   if l["precio_vigente"] is not None]
    if not disponibles:
        sys.exit("No quedan lotes DISPONIBLES con precio. Recree la base: docker compose down -v")
    lote = disponibles[0]
    print(f"Lote en disputa: {lote['proyecto']}, manzana {lote['manzana']}, lote {lote['numero']} "
          f"(id {lote['id_lote']}, S/ {lote['precio_vigente']:,.2f})\n")

    print(f"{ASESORES} asesores intentan venderlo al mismo tiempo...")
    largada = threading.Barrier(ASESORES)

    def asesor(i):
        largada.wait()
        return i, pedir("POST", "/ventas/registrar", {
            "id_lote": lote["id_lote"], "codigo_oficina": "OFIC-CRDO", "modalidad": "CONTADO",
            "id_asesor": 1 + i % 5, "participantes": [{"id_persona": CLIENTES[i], "rol": "TITULAR"}]})

    with ThreadPoolExecutor(ASESORES) as ex:
        resultados = list(ex.map(asesor, range(ASESORES)))

    aceptadas = [(i, r) for i, (c, r) in resultados if c == 201]
    rechazadas = [(i, c, r) for i, (c, r) in resultados if c != 201]
    for i, r in aceptadas:
        print(f"   Asesor {i + 1}: VENDIDO -> venta {r['venta']['id_venta']} al cliente {CLIENTES[i]}")
    for i, c, r in rechazadas:
        print(f"   Asesor {i + 1}: HTTP {c} - {r.get('detail') or r.get('detalle')}")

    ventas_del_lote = [v for v in pedir("GET", "/ventas?limite=1000")[1]
                       if v["id_lote"] == lote["id_lote"] and v["estado_venta"] != "ANULADA"]
    estado = pedir("GET", f"/lotes/{lote['id_lote']}")[1]["estado_lote"]
    print(f"\n   Ventas aceptadas: {len(aceptadas)}   rechazadas: {len(rechazadas)}")
    print(f"   Ventas registradas para el lote: {len(ventas_del_lote)}   estado del lote: {estado}")

    ok = len(aceptadas) == 1 and len(ventas_del_lote) == 1 and all(c == 409 for _, c, _ in rechazadas)
    print("\nRESULTADO:", "TODO CORRECTO: no hubo doble venta" if ok else "HAY FALLOS")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
