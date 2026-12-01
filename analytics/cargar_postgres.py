"""Carga el CSV sintético de apuestas en los dos fragmentos de PostgreSQL (#73).

Reutiliza la limpieza de ``procesar.py`` (mismas reglas que el análisis) y
escribe con el usuario administrador en cada primario:

1. Catálogo (deportes, equipos y partidos) en el primario impar, que es su
   dueño; llega al fragmento par por la suscripción ``catalogo``.
2. En cada fragmento, los usuarios de su paridad con su bankroll, su
   ``saldo_inicial``, las apuestas y sus movimientos (``reserva`` al
   registrarse y ``liquidacion`` al resolverse), con las fechas del CSV.

Los usuarios sintéticos se guardan como ``usuario_id = 900000 + id del CSV``
(conserva la paridad y no choca con las cuentas reales del directorio, que
empiezan en 1001) y alias ``sim_<id>``. No tienen contraseña ni cuenta en el
directorio: no pueden iniciar sesión. El saldo inicial de cada uno cubre la
suma de sus apuestas, así que el saldo nunca queda negativo.

Repetir la carga no duplica nada: el catálogo usa ON CONFLICT y un fragmento
que ya tiene usuarios sintéticos se omite. Todo un fragmento se escribe en una
sola transacción (si algo falla no queda a medias).

Variables de entorno:
    BANKDOIT_PG_IMPAR_DSN, BANKDOIT_PG_PAR_DSN   cadenas de los primarios (el
                                                 usuario se reemplaza por el
                                                 administrador POSTGRES_USER)
    POSTGRES_USER, POSTGRES_PASSWORD             administrador de la base
"""
import argparse
import io
import json
import os
import time
from datetime import datetime
from decimal import ROUND_CEILING, Decimal
from pathlib import Path

import psycopg
from psycopg.conninfo import make_conninfo

from procesar import CSV, limpiar

DESPLAZAMIENTO = 900_000
SIN_CONTRASENA = "sintetico:sin-acceso:sin-contrasena"

CATALOGO_SQL = """
INSERT INTO equipo (deporte_id, nombre)
SELECT DISTINCT d.deporte_id, e.nombre
  FROM (SELECT deporte, equipo_local AS nombre FROM tmp_partido
        UNION SELECT deporte, equipo_visitante FROM tmp_partido) e
  JOIN deporte d ON d.nombre = e.deporte
ON CONFLICT DO NOTHING;

INSERT INTO partido (partido_id, deporte_id, equipo_local_id, equipo_visitante_id, fecha_hora, estado)
SELECT t.partido_id, d.deporte_id, l.equipo_id, v.equipo_id, t.fecha_hora, t.estado
  FROM tmp_partido t
  JOIN deporte d ON d.nombre = t.deporte
  JOIN equipo l ON l.deporte_id = d.deporte_id AND l.nombre = t.equipo_local
  JOIN equipo v ON v.deporte_id = d.deporte_id AND v.nombre = t.equipo_visitante
ON CONFLICT DO NOTHING;

-- Los partidos nuevos del administrador siguen después de los sintéticos.
SELECT setval(pg_get_serial_sequence('partido', 'partido_id'),
              greatest((SELECT max(partido_id) FROM partido),
                       (SELECT last_value FROM partido_partido_id_seq)));
"""

FRAGMENTO_SQL = """
INSERT INTO usuario (usuario_id, alias, hash_contrasena, rol, creado_en)
SELECT usuario_id, 'sim_' || (usuario_id - %(desplazamiento)s), %(sin_contrasena)s, 'usuario', desde
  FROM tmp_usuario ORDER BY usuario_id;

INSERT INTO bankroll (usuario_id) SELECT usuario_id FROM tmp_usuario ORDER BY usuario_id;

INSERT INTO movimiento (usuario_id, tipo, cambio_disponible, cambio_en_juego, creado_en)
SELECT usuario_id, 'saldo_inicial', saldo_inicial, 0, desde FROM tmp_usuario ORDER BY usuario_id;

INSERT INTO apuesta (usuario_id, partido_id, clave_operacion, seleccion, monto, cuota,
                     estado, origen, registrada_en, resuelta_en)
SELECT usuario_id, partido_id, clave_operacion, seleccion, monto, cuota,
       estado, origen, registrada_en, resuelta_en
  FROM tmp_apuesta ORDER BY registrada_en, clave_operacion;

INSERT INTO movimiento (usuario_id, apuesta_id, tipo, cambio_disponible, cambio_en_juego, creado_en)
SELECT a.usuario_id, a.apuesta_id, 'reserva', -a.monto, a.monto, a.registrada_en
  FROM apuesta a JOIN tmp_apuesta t USING (usuario_id, clave_operacion)
 ORDER BY a.registrada_en, a.apuesta_id;

-- Misma regla que resolver_apuesta().
INSERT INTO movimiento (usuario_id, apuesta_id, tipo, cambio_disponible, cambio_en_juego, creado_en)
SELECT a.usuario_id, a.apuesta_id, 'liquidacion',
       CASE a.estado WHEN 'ganada' THEN round(a.monto * a.cuota, 2)
                     WHEN 'anulada' THEN a.monto ELSE 0 END,
       -a.monto, a.resuelta_en
  FROM apuesta a JOIN tmp_apuesta t USING (usuario_id, clave_operacion)
 WHERE a.estado <> 'pendiente'
 ORDER BY a.resuelta_en, a.apuesta_id;
"""

CONTEO_SQL = """
SELECT (SELECT count(*) FROM usuario WHERE usuario_id >= %(d)s),
       (SELECT count(*) FROM apuesta WHERE usuario_id >= %(d)s),
       (SELECT count(*) FROM movimiento WHERE usuario_id >= %(d)s),
       (SELECT count(*) FROM conciliar_bankroll() WHERE NOT cuadra),
       pg_database_size(current_database())
"""


def preparar(datos):
    """Convierte las filas válidas en partidos, usuarios y apuestas."""
    datos = datos.copy()
    datos["usuario"] = datos.usuario_id.astype(int) + DESPLAZAMIENTO
    datos["partido"] = datos.partido_id.astype(int)
    auditoria = {}

    # Un partido debe ser el mismo en todas sus filas y no repetir
    # (local, visitante, fecha) con otro identificador (uq_partido).
    claves = ["deporte", "equipo_local", "equipo_visitante", "fecha_partido"]
    incoherentes = datos.groupby("partido")[claves].nunique().gt(1).any(axis=1)
    unicos = datos.drop_duplicates("partido")
    repetidos = unicos[unicos.duplicated(["equipo_local", "equipo_visitante", "fecha_partido"], keep=False)].partido
    mismos = unicos[unicos.equipo_local == unicos.equipo_visitante].partido
    malos = set(incoherentes[incoherentes].index) | set(repetidos) | set(mismos)
    auditoria["partidos_incoherentes"] = len(malos)
    auditoria["apuestas_de_partidos_incoherentes"] = int(datos.partido.isin(malos).sum())
    datos = datos[~datos.partido.isin(malos)]

    pendientes = set(datos.loc[datos.estado == "pendiente", "partido"])
    partidos = [(p, f.deporte, f.equipo_local, f.equipo_visitante, f.fecha_partido,
                 "programado" if p in pendientes else "finalizado")
                for p, f in datos.drop_duplicates("partido").set_index("partido").sort_index().iterrows()]

    usuarios = []
    for usuario, grupo in datos.groupby("usuario", sort=True):
        total = sum(Decimal(m) for m in grupo.monto)
        saldo = (total / 1000).to_integral_value(ROUND_CEILING) * 1000 + 1000
        desde = (datetime.fromisoformat(min(grupo.registrada_en)).replace(hour=0, minute=0, second=0)
                 .isoformat())
        usuarios.append((usuario, saldo, desde))

    apuestas = [(f.usuario, f.partido, f.clave_operacion, f.seleccion, f.monto, f.cuota, f.estado,
                 f.origen or None, f.registrada_en, f.resuelta_en or None)
                for f in datos.itertuples()]
    return partidos, usuarios, apuestas, auditoria


def copiar(cur, tabla, columnas, filas):
    with cur.copy(f"COPY {tabla} ({', '.join(columnas)}) FROM STDIN") as copia:
        for fila in filas:
            copia.write_row(fila)


def conectar(variable):
    dsn = make_conninfo(os.environ[variable], user=os.environ.get("POSTGRES_USER", "bankdoit"))
    return psycopg.connect(dsn, password=os.environ["POSTGRES_PASSWORD"], connect_timeout=15)


def cargar_catalogo(partidos):
    with conectar("BANKDOIT_PG_IMPAR_DSN") as con:
        if con.execute("SELECT nombre FROM fragmento_local").fetchone()[0] != "impar":
            raise SystemExit("BANKDOIT_PG_IMPAR_DSN no apunta al primario impar.")
        with con.cursor() as cur:
            cur.execute("CREATE TEMP TABLE tmp_partido (partido_id BIGINT, deporte TEXT, equipo_local TEXT,"
                        " equipo_visitante TEXT, fecha_hora TIMESTAMPTZ, estado TEXT) ON COMMIT DROP")
            copiar(cur, "tmp_partido", ["partido_id", "deporte", "equipo_local", "equipo_visitante",
                                        "fecha_hora", "estado"], partidos)
            cur.execute(CATALOGO_SQL)
            faltan = cur.execute("SELECT count(*) FROM tmp_partido t WHERE NOT EXISTS "
                                 "(SELECT 1 FROM partido p WHERE p.partido_id = t.partido_id)").fetchone()[0]
            if faltan:
                raise SystemExit(f"{faltan} partidos no se pudieron crear (choque con el catálogo existente).")


def esperar_catalogo(partidos, segundos=180):
    """El fragmento par recibe el catálogo por replicación lógica."""
    ids = [p[0] for p in partidos]
    with conectar("BANKDOIT_PG_PAR_DSN") as con:
        con.autocommit = True
        limite = time.monotonic() + segundos
        while True:
            n = con.execute("SELECT count(*) FROM partido WHERE partido_id = ANY(%s)", (ids,)).fetchone()[0]
            if n == len(ids):
                return
            if time.monotonic() > limite:
                raise SystemExit(f"El fragmento par solo recibió {n} de {len(ids)} partidos.")
            time.sleep(2)


def cargar_fragmento(variable, usuarios, apuestas):
    with conectar(variable) as con:
        nombre, resto = con.execute("SELECT nombre, resto FROM fragmento_local").fetchone()
        mios = {u for u, _, _ in usuarios if u % 2 == resto}
        antes = con.execute(CONTEO_SQL, {"d": DESPLAZAMIENTO}).fetchone()
        resultado = {"fragmento": nombre, "tamano_antes": antes[4]}
        if antes[0]:
            resultado.update(omitido=True, motivo="ya tenía usuarios sintéticos")
        else:
            inicio = time.monotonic()
            with con.cursor() as cur:
                cur.execute("CREATE TEMP TABLE tmp_usuario (usuario_id BIGINT, saldo_inicial NUMERIC(12,2),"
                            " desde TIMESTAMPTZ) ON COMMIT DROP")
                cur.execute("CREATE TEMP TABLE tmp_apuesta (usuario_id BIGINT, partido_id BIGINT,"
                            " clave_operacion TEXT, seleccion TEXT, monto NUMERIC(10,2), cuota NUMERIC(6,2),"
                            " estado TEXT, origen TEXT, registrada_en TIMESTAMPTZ, resuelta_en TIMESTAMPTZ)"
                            " ON COMMIT DROP")
                copiar(cur, "tmp_usuario", ["usuario_id", "saldo_inicial", "desde"],
                       [u for u in usuarios if u[0] in mios])
                copiar(cur, "tmp_apuesta", ["usuario_id", "partido_id", "clave_operacion", "seleccion", "monto",
                                            "cuota", "estado", "origen", "registrada_en", "resuelta_en"],
                       [a for a in apuestas if a[0] in mios])
                parametros = {"desplazamiento": DESPLAZAMIENTO, "sin_contrasena": SIN_CONTRASENA}
                for sentencia in FRAGMENTO_SQL.split(";"):
                    if sentencia.strip():
                        cur.execute(sentencia, parametros if "%(" in sentencia else None)
            con.commit()  # con réplica síncrona: confirma cuando la réplica lo aplicó
            resultado.update(omitido=False, segundos=round(time.monotonic() - inicio, 1))
        despues = con.execute(CONTEO_SQL, {"d": DESPLAZAMIENTO}).fetchone()
        resultado.update(usuarios=despues[0], apuestas=despues[1], movimientos=despues[2],
                         descuadres=despues[3], tamano_despues=despues[4],
                         esperados={"usuarios": len(mios),
                                    "apuestas": sum(1 for a in apuestas if a[0] in mios)})
        return resultado


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--csv", type=Path, default=CSV)
    parser.add_argument("--solo-validar", action="store_true", help="Limpia y prepara sin escribir.")
    args = parser.parse_args()

    datos, auditoria = limpiar(args.csv.read_bytes())
    partidos, usuarios, apuestas, extra = preparar(datos)
    auditoria.update(extra)
    informe = {"auditoria": auditoria, "partidos": len(partidos), "usuarios": len(usuarios),
               "apuestas": len(apuestas)}
    if not args.solo_validar:
        inicio = time.monotonic()
        cargar_catalogo(partidos)
        esperar_catalogo(partidos)
        informe["fragmentos"] = [cargar_fragmento(v, usuarios, apuestas)
                                 for v in ("BANKDOIT_PG_IMPAR_DSN", "BANKDOIT_PG_PAR_DSN")]
        informe["segundos_total"] = round(time.monotonic() - inicio, 1)
    print(json.dumps(informe, indent=2, ensure_ascii=False, default=str))


if __name__ == "__main__":
    main()
