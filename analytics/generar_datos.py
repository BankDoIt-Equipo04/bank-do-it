"""Genera el CSV sintético de apuestas de BANKDOIT de forma reproducible (#96).

Misma semilla y mismos parámetros = el mismo archivo, byte por byte. Produce las
mismas columnas que ``datos/BANKDOIT_apuestas_100000.csv``, así que lo procesan
``procesar.py`` (resúmenes en MongoDB) y ``cargar_postgres.py`` (fragmentos de
PostgreSQL) sin cambios.

Qué simula:
  - 1,000 usuarios (10001-11000) y 1,200 partidos (20000-21199) de tres deportes:
    Fútbol y Fútbol americano (catálogo del sistema) y Baloncesto, que queda
    fuera del catálogo para probar ese filtro de la limpieza.
  - Cada partido tiene un ganador; una apuesta gana si eligió a ese equipo y
    pierde si no, y una pequeña parte se anula. Los partidos de las últimas
    30 horas siguen sin resultado (apuestas pendientes).
  - Cada apuesta se registra entre 1 minuto y ~4 días antes del partido y se
    resuelve 3 horas después de que empieza.
  - Errores intencionales, en la misma proporción que el CSV original, para
    que la limpieza tenga qué descartar: 0.2 % de filas duplicadas, 0.1 % de
    montos inválidos (0.00 y negativos) y 0.1 % de estados desconocidos.

Uso:
    python generar_datos.py                                  # 100,000 filas, semilla 2026
    python generar_datos.py --registros 250000 --semilla 7 --salida datos/otro.csv
Solo usa la biblioteca estándar.
"""
import argparse
import csv
import hashlib
import random
from datetime import datetime, timedelta, timezone
from pathlib import Path

EQUIPOS = {
    "Fútbol": ["Club Centro", "Club Norte", "Club Oriente", "Club Sur"],
    "Fútbol americano": ["Águilas", "Búfalos", "Cuervos", "Osos"],
    "Baloncesto": ["Halcones", "Lobos", "Tigres", "Toros"],
}
COLUMNAS = ["apuesta_id", "usuario_id", "partido_id", "clave_operacion", "deporte", "equipo_local",
            "equipo_visitante", "fecha_partido", "seleccion", "monto", "cuota", "estado", "origen",
            "registrada_en", "resuelta_en"]
ORIGENES = ["", "App A", "App B"]
INICIO = datetime(2026, 6, 19, tzinfo=timezone.utc)
FIN = datetime(2026, 11, 27, 5, tzinfo=timezone.utc)
SIN_RESULTADO = timedelta(hours=30)       # partidos recientes: apuestas pendientes
PROB_ANULADA = 0.025
TASA_DUPLICADAS = 0.002
TASA_MONTO_CERO = 0.0005
TASA_MONTO_NEGATIVO = 0.0005
TASA_ESTADO_DESCONOCIDO = 0.001


def iso(momento):
    return momento.isoformat()


def generar_partidos(azar, cantidad, primer_id):
    """Partidos únicos por (local, visitante, fecha), como exige uq_partido."""
    horas = int((FIN - INICIO).total_seconds() // 3600)
    partidos, usados = [], set()
    while len(partidos) < cantidad:
        deporte = azar.choice(list(EQUIPOS))
        local, visitante = azar.sample(EQUIPOS[deporte], 2)
        fecha = INICIO + timedelta(hours=azar.randint(0, horas))
        if (local, visitante, fecha) in usados:
            continue
        usados.add((local, visitante, fecha))
        con_resultado = fecha < FIN - SIN_RESULTADO
        partidos.append({"id": primer_id + len(partidos), "deporte": deporte, "local": local,
                         "visitante": visitante, "fecha": fecha,
                         "ganador": azar.choice([local, visitante]) if con_resultado else None})
    return partidos


def generar(registros, semilla, usuarios=1000, partidos=1200):
    azar = random.Random(semilla)
    catalogo = generar_partidos(azar, partidos, 20000)
    duplicadas = round(registros * TASA_DUPLICADAS)
    unicas = registros - duplicadas
    filas = []
    for n in range(1, unicas + 1):
        p = azar.choice(catalogo)
        seleccion = azar.choice([p["local"], p["visitante"]])
        registrada = p["fecha"] - timedelta(minutes=azar.randint(1, 6050))
        if p["ganador"] is None:
            estado, resuelta = "pendiente", ""
        else:
            if azar.random() < PROB_ANULADA:
                estado = "anulada"
            else:
                estado = "ganada" if seleccion == p["ganador"] else "perdida"
            resuelta = iso(p["fecha"] + timedelta(hours=3))
        filas.append({
            "apuesta_id": str(n), "usuario_id": str(10001 + azar.randrange(usuarios)),
            "partido_id": str(p["id"]), "clave_operacion": f"sim-{n:06d}", "deporte": p["deporte"],
            "equipo_local": p["local"], "equipo_visitante": p["visitante"], "fecha_partido": iso(p["fecha"]),
            "seleccion": seleccion, "monto": f"{azar.randint(10, 250)}.00",
            "cuota": f"{azar.randint(120, 375) / 100:.2f}", "estado": estado,
            "origen": azar.choice(ORIGENES), "registrada_en": iso(registrada), "resuelta_en": resuelta,
        })

    # Errores intencionales sobre filas distintas (sin tocar las que se duplican).
    errores = azar.sample(range(unicas), round(registros * (TASA_MONTO_CERO + TASA_MONTO_NEGATIVO
                                                           + TASA_ESTADO_DESCONOCIDO)))
    ceros = round(registros * TASA_MONTO_CERO)
    negativos = round(registros * TASA_MONTO_NEGATIVO)
    for i, indice in enumerate(errores):
        if i < ceros:
            filas[indice]["monto"] = "0.00"
        elif i < ceros + negativos:
            filas[indice]["monto"] = "-25.00"
        else:
            filas[indice]["estado"] = "desconocido"
    marcadas = set(errores)
    candidatas = [i for i in range(unicas) if i not in marcadas]
    filas.extend(dict(filas[i]) for i in azar.sample(candidatas, duplicadas))
    azar.shuffle(filas)
    return filas


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--registros", type=int, default=100_000)
    ap.add_argument("--semilla", type=int, default=2026)
    ap.add_argument("--salida", type=Path, default=Path(__file__).parent / "datos" / "BANKDOIT_apuestas_generado.csv")
    args = ap.parse_args()
    if args.registros < 1000:
        ap.error("--registros debe ser al menos 1000")

    filas = generar(args.registros, args.semilla)
    args.salida.parent.mkdir(parents=True, exist_ok=True)
    with open(args.salida, "w", encoding="utf-8-sig", newline="") as archivo:
        escritor = csv.DictWriter(archivo, fieldnames=COLUMNAS)   # CRLF, como el CSV original
        escritor.writeheader()
        escritor.writerows(filas)
    huella = hashlib.sha256(args.salida.read_bytes()).hexdigest()
    print(f"{len(filas)} filas · semilla {args.semilla} · {args.salida}")
    print(f"SHA-256 {huella}")


if __name__ == "__main__":
    main()
