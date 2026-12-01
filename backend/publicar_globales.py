"""Publica en MongoDB los agregados de los dos primarios configurados para la API."""
import os
from collections import Counter
from datetime import UTC, datetime

import psycopg
from pymongo import MongoClient

from iniciar_postgres import configurar


def leer_primario(fragmento):
    with psycopg.connect(os.environ[f"BANKDOIT_PG_{fragmento.upper()}_DSN"],
                         password=os.environ["BANKDOIT_PG_PASSWORD"], connect_timeout=5) as db:
        db.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
        identidad = db.execute("SELECT nombre, pg_is_in_recovery() FROM fragmento_local").fetchall()
        if identidad != [(fragmento, False)]:
            raise ValueError(f"La conexión {fragmento} debe apuntar al primario de ese fragmento.")
        return db.execute("SELECT * FROM resumen_global_fragmento()").fetchall()


def publicar():
    inicio = datetime.now(UTC)
    deportes = {}
    partidos = Counter()
    fragmentos = {}
    for fragmento in ("impar", "par"):
        filas = leer_primario(fragmento)
        fragmentos[fragmento] = sum(f[3] for f in filas)
        for deporte, partido, estado, cantidad, monto in filas:
            grupo = deportes.setdefault(deporte, {"deporte": deporte, "apuestas": 0,
                                                   "monto_centavos": 0, "por_estado": {}})
            grupo["apuestas"] += cantidad
            grupo["monto_centavos"] += monto
            if estado is not None:
                grupo["por_estado"][estado] = grupo["por_estado"].get(estado, 0) + cantidad
            if partido is not None:
                partidos[partido] += cantidad

    documento = {"_id": "postgresql", "fuente": "postgresql", "corte_utc": inicio,
                 "por_fragmento": fragmentos, "auditoria": {"validas": sum(fragmentos.values())},
                 "por_deporte": [deportes[d] for d in sorted(deportes)],
                 "por_partido": [{"partido_id": str(p), "apuestas": partidos[p]} for p in sorted(partidos)]}
    with MongoClient(os.getenv("MONGODB_URI", "mongodb://127.0.0.1:27017"),
                     serverSelectionTimeoutMS=10000) as cliente:
        # Si dos cargas se solapan, conserva la lectura que comenzó más tarde.
        cliente.bankdoit_analytics.resumenes.update_one(
            {"_id": "postgresql"}, [{"$replaceWith": {"$cond": [
                {"$gt": ["$corte_utc", inicio]}, "$$ROOT", {"$literal": documento}]}}], upsert=True)
    return fragmentos


if __name__ == "__main__":
    configurar()
    conteos = publicar()
    print(f"Impar: {conteos['impar']} | Par: {conteos['par']} | Total: {sum(conteos.values())}")
