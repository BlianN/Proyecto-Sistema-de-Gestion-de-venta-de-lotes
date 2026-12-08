"""Entregable 7 - Prueba de la transacción de pagos (POST /pagos/registrar).

Se ejecuta con la API levantada:
    docker compose exec api python pruebas/concurrencia_pagos.py

Comprueba las propiedades ACID del proceso crítico de cobranza:
  1. Aislamiento: N cajeros registran pagos AL MISMO TIEMPO en la misma oficina.
     El UPDATE de oficina.ultimo_nro_recibo bloquea la fila hasta el COMMIT, así
     que cada pago recibe un número distinto y consecutivo (sin huecos ni repetidos).
  2. Atomicidad: un pago que falla a mitad de la transacción (después de haber
     tomado el número de recibo) hace ROLLBACK: el correlativo no avanza y no
     queda ningún recibo a medias.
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
OFICINA = "OFIC-MGG"
CAJEROS = 20
MONTO = 10.0


def pedir(metodo: str, ruta: str, cuerpo: dict | None = None) -> tuple[int, dict | list]:
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    req = urllib.request.Request(API + ruta, data=datos, method=metodo,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def ultimo_recibo() -> int:
    return pedir("GET", f"/oficinas/{OFICINA}")[1]["ultimo_nro_recibo"]


def cantidad_pagos() -> int:
    return len(pedir("GET", f"/pagos?codigo_oficina={OFICINA}&limite=1000")[1])


def elegir_venta() -> tuple[int, float]:
    """Una venta en cuotas ACTIVA con deuda suficiente para todos los pagos de prueba."""
    for v in pedir("GET", "/ventas?estado=ACTIVA&modalidad=CUOTAS&limite=1000")[1]:
        saldo = pedir("GET", f"/estado-cuenta/{v['id_venta']}")[1]["saldo_pendiente"]
        if saldo >= CAJEROS * MONTO + 100:
            return v["id_venta"], saldo
    sys.exit("No hay una venta ACTIVA en cuotas con deuda suficiente. Recree la base: docker compose down -v")


def main() -> None:
    ok = True
    id_venta, saldo = elegir_venta()
    print(f"Venta de prueba: {id_venta} (saldo pendiente S/ {saldo:,.2f}) - oficina {OFICINA}\n")

    # ------------------------------------------------------------------ 1
    print(f"1. AISLAMIENTO: {CAJEROS} pagos simultáneos de S/ {MONTO} en la misma oficina")
    antes = ultimo_recibo()
    largada = threading.Barrier(CAJEROS)          # todos salen exactamente a la vez

    def cajero(_):
        largada.wait()
        return pedir("POST", "/pagos/registrar", {
            "codigo_oficina": OFICINA, "id_venta": id_venta, "concepto": "CUOTA",
            "monto": MONTO, "medio_pago": "EFECTIVO"})

    with ThreadPoolExecutor(CAJEROS) as ex:
        respuestas = list(ex.map(cajero, range(CAJEROS)))

    codigos = [c for c, _ in respuestas]
    numeros = sorted(r["pago"]["nro_recibo"] for c, r in respuestas if c == 201)
    esperados = list(range(antes + 1, antes + CAJEROS + 1))
    print(f"   Respuestas HTTP:        {sorted(set(codigos))}  ({codigos.count(201)} de {CAJEROS} aceptados)")
    print(f"   Recibos asignados:      {numeros}")
    print(f"   ¿Sin repetidos?         {'SÍ' if len(set(numeros)) == len(numeros) else 'NO'}")
    print(f"   ¿Consecutivos {antes + 1}..{antes + CAJEROS}?  {'SÍ' if numeros == esperados else 'NO'}")
    print(f"   Último recibo de la oficina: {antes} -> {ultimo_recibo()}")
    ok &= numeros == esperados and ultimo_recibo() == antes + CAJEROS

    # ------------------------------------------------------------------ 2
    print("\n2. ATOMICIDAD: pagos que fallan DESPUÉS de tomar el número de recibo")
    antes, pagos_antes = ultimo_recibo(), cantidad_pagos()
    casos = [
        ("monto mayor a la deuda (regla de negocio)", {"monto": 99999999, "medio_pago": "EFECTIVO"}),
        ("transferencia sin cuenta (CHECK ck_pago_no_efectivo)", {"monto": MONTO, "medio_pago": "TRANSFERENCIA"}),
    ]
    for nombre, extra in casos:
        codigo, cuerpo = pedir("POST", "/pagos/registrar", {
            "codigo_oficina": OFICINA, "id_venta": id_venta, "concepto": "CUOTA", **extra})
        motivo = cuerpo.get("detail") or cuerpo.get("detalle")
        print(f"   {nombre}: HTTP {codigo} - {motivo}")
        ok &= codigo == 422
    despues, pagos_despues = ultimo_recibo(), cantidad_pagos()
    print(f"   Último recibo: {antes} -> {despues}   ({'sin cambio: ROLLBACK correcto' if antes == despues else 'CAMBIÓ'})")
    print(f"   Recibos de la oficina: {pagos_antes} -> {pagos_despues}   "
          f"({'no quedó ninguno a medias' if pagos_antes == pagos_despues else 'QUEDARON RECIBOS'})")
    ok &= antes == despues and pagos_antes == pagos_despues

    print("\nRESULTADO:", "TODO CORRECTO" if ok else "HAY FALLOS")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
