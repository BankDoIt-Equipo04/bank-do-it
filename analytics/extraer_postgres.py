"""Publica en MongoDB un corte de análisis con las apuestas reales de PostgreSQL (#62).

Lee los dos fragmentos con el rol de solo lectura ``bankdoit_analitica`` mediante
``extraer_apuestas_analitica()``, que entrega el usuario y la clave de operación
seudonimizados (HMAC con una llave que no vive en la base) y sin alias, fotos ni
saldos. Después reutiliza la limpieza y validación de ``procesar.py`` y guarda el
resumen con su hora de corte y ``origen = "postgresql"``.

Variables de entorno:
    BANKDOIT_PG_IMPAR_DSN, BANKDOIT_PG_PAR_DSN   mismas cadenas que usa la API
                                                 (el usuario se reemplaza por
                                                 bankdoit_analitica)
    BANKDOIT_ANALITICA_PASSWORD                  contraseña del rol de análisis
    MONGODB_URI                                  MongoDB de análisis
"""
import argparse
import csv
import io
import json
import os
from pathlib import Path

import psycopg
from psycopg.conninfo import make_conninfo

from procesar import publicar, resumir

COLUMNAS = ["apuesta_id", "usuario_id", "partido_id", "clave_operacion", "deporte",
            "equipo_local", "equipo_visitante", "fecha_partido", "seleccion", "monto",
            "cuota", "estado", "origen", "registrada_en", "resuelta_en"]


def texto(valor):
    if valor is None:
        return ""
    if hasattr(valor, "isoformat"):
        return valor.isoformat()
    return str(valor)


def extraer():
    """Devuelve las filas de ambos fragmentos y cuántas aportó cada uno."""
    filas, por_fragmento = [], {}
    for variable in ("BANKDOIT_PG_IMPAR_DSN", "BANKDOIT_PG_PAR_DSN"):
        dsn = make_conninfo(os.environ[variable], user="bankdoit_analitica")
        with psycopg.connect(dsn, password=os.environ["BANKDOIT_ANALITICA_PASSWORD"],
                             connect_timeout=10) as conexion:
            fragmento = conexion.execute("SELECT nombre FROM fragmento_local").fetchone()[0]
            datos = conexion.execute("SELECT * FROM extraer_apuestas_analitica()").fetchall()
        por_fragmento[fragmento] = len(datos)
        filas.extend(datos)
    filas.sort(key=lambda fila: fila[0])
    return filas, por_fragmento


def a_csv(filas):
    salida = io.StringIO()
    escritor = csv.writer(salida, lineterminator="\n")
    escritor.writerow(COLUMNAS)
    for fila in filas:
        escritor.writerow([texto(v) for v in fila])
    return salida.getvalue().encode("utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--solo-validar", action="store_true", help="No publica en MongoDB.")
    parser.add_argument("--guardar-csv", type=Path, help="Guarda la extracción seudonimizada.")
    args = parser.parse_args()

    filas, por_fragmento = extraer()
    contenido = a_csv(filas)
    if args.guardar_csv:
        args.guardar_csv.parent.mkdir(parents=True, exist_ok=True)
        args.guardar_csv.write_bytes(contenido)
    resumen = resumir(contenido)
    print(json.dumps({"fragmentos": por_fragmento, "auditoria": resumen["auditoria"],
                      "por_deporte": resumen["por_deporte"]}, indent=2, ensure_ascii=False))
    if args.solo_validar:
        return
    identificador = publicar(resumen, contenido, "postgresql", "postgresql",
                             {"fragmentos": por_fragmento})
    print("Resumen guardado en bankdoit_analytics.resumenes:", identificador)


if __name__ == "__main__":
    main()
