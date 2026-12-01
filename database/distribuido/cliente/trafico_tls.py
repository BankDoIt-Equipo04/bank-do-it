"""Genera tráfico de prueba hacia PostgreSQL para las capturas del #77.

Hace una conexión con el modo TLS indicado y ejecuta una consulta con una
marca reconocible, para después buscarla en la captura: si la conexión va
cifrada, la marca no aparece en los paquetes.

    python trafico_tls.py --host localhost --ip 127.0.0.1 --puerto 6441 \
        --usuario bankdoit_api --sslmode verify-full --ca certs/ca.crt \
        --marca MARCADOR_API

La contraseña se toma de PGPASSWORD. Imprime una línea JSON con el
resultado (conectó o no, versión de TLS y el error si lo hubo).
"""
import argparse
import json

import psycopg


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--host", default="localhost")
    ap.add_argument("--ip", default="127.0.0.1")
    ap.add_argument("--puerto", type=int, required=True)
    ap.add_argument("--usuario", required=True)
    ap.add_argument("--base", default="bankdoit")
    ap.add_argument("--sslmode", required=True)
    ap.add_argument("--ca")
    ap.add_argument("--marca", required=True)
    args = ap.parse_args()

    conninfo = (f"host={args.host} hostaddr={args.ip} port={args.puerto} dbname={args.base} "
                f"user={args.usuario} sslmode={args.sslmode} connect_timeout=10")
    if args.ca:
        conninfo += f" sslrootcert='{args.ca}'"
    resultado = {"usuario": args.usuario, "sslmode": args.sslmode}
    try:
        with psycopg.connect(conninfo) as con:
            fila = con.execute(
                "SELECT %s::text, (SELECT version FROM pg_stat_ssl WHERE pid = pg_backend_pid())",
                (args.marca,)).fetchone()
            resultado.update(conecto=True, eco=fila[0], tls=fila[1])
    except psycopg.Error as e:
        resultado.update(conecto=False, error=str(e).strip().splitlines()[0])
    print(json.dumps(resultado, ensure_ascii=False))


if __name__ == "__main__":
    main()
