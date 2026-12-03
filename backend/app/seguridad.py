"""Límites y auditoría de la API (#97), independientes del backend de negocio.

SQLite local comparte los contadores entre workers y los conserva al reiniciar.
En Docker se monta /app/seguridad como volumen persistente; no usar una ruta NFS.
"""
import argparse
import hashlib
import json
import logging
import math
import os
import sqlite3
import time
from contextlib import closing, contextmanager
from pathlib import Path

from fastapi import HTTPException
from starlette.concurrency import run_in_threadpool
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import JSONResponse

LOG = logging.getLogger("uvicorn.error")
RUTA = Path(__file__).resolve().parents[1] / ".bankdoit-seguridad" / "eventos.sqlite3"
MAX_CONTADORES = 20_000
MAX_EVENTOS = 10_000
RETENCION = 30 * 24 * 3600
AUTH = {"/auth/login", "/auth/registro", "/auth/recuperar", "/auth/codigo"}


def huella(texto):
    return hashlib.sha256(texto.encode()).hexdigest()


def origen(request):
    # Uvicorn resuelve el proxy únicamente si está en FORWARDED_ALLOW_IPS.
    # Nunca leer X-Forwarded-For directamente: lo puede falsificar el cliente.
    return huella(request.client.host if request.client else "desconocido")


class RegistroSeguridad:
    def __init__(self, ruta=None):
        self.ruta = Path(ruta or os.environ.get("BANKDOIT_SEGURIDAD_DB", RUTA))

    @contextmanager
    def conexion(self):
        self.ruta.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with closing(sqlite3.connect(self.ruta, timeout=5)) as db:
            db.execute("PRAGMA busy_timeout=5000")
            db.execute("""CREATE TABLE IF NOT EXISTS limite (
                clave TEXT PRIMARY KEY, intentos INTEGER NOT NULL, vence REAL NOT NULL)""")
            db.execute("""CREATE TABLE IF NOT EXISTS evento (
                id INTEGER PRIMARY KEY, fecha REAL NOT NULL, evento TEXT NOT NULL,
                origen TEXT NOT NULL, alias TEXT, metodo TEXT NOT NULL,
                ruta TEXT NOT NULL, estado INTEGER NOT NULL)""")
            with db:
                yield db

    def consumir(self, reglas):
        """Reserva intentos atómicamente; devuelve segundos de espera o cero.

        Cuenta también accesos exitosos. Los rechazos no alargan el bloqueo.
        Cada regla es (clave, máximo, segundos); nunca contiene secretos.
        """
        ahora = time.time()
        with self.conexion() as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("DELETE FROM limite WHERE vence <= ?", (ahora,))
            espera = 0
            nuevos = 0
            for clave, maximo, _ in reglas:
                fila = db.execute("SELECT intentos, vence FROM limite WHERE clave=?", (clave,)).fetchone()
                if fila is None:
                    nuevos += 1
                elif fila[0] >= maximo:
                    espera = max(espera, math.ceil(fila[1] - ahora))
            # Evita crecimiento sin límite ante muchos orígenes/alias distintos.
            if db.execute("SELECT count(*) FROM limite").fetchone()[0] + nuevos > MAX_CONTADORES:
                espera = max(espera, 60)
            if espera:
                return espera
            for clave, _, segundos in reglas:
                db.execute("""INSERT INTO limite VALUES (?, 1, ?)
                    ON CONFLICT(clave) DO UPDATE SET intentos=intentos+1""", (clave, ahora + segundos))
        return 0

    def registrar(self, evento, origen, alias, metodo, ruta, estado):
        ahora = time.time()
        with self.conexion() as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("INSERT INTO evento (fecha, evento, origen, alias, metodo, ruta, estado) VALUES (?,?,?,?,?,?,?)",
                       (ahora, evento, origen, alias, metodo, ruta, estado))
            db.execute("DELETE FROM evento WHERE fecha < ?", (ahora - RETENCION,))
            db.execute("""DELETE FROM evento WHERE id <= (
                SELECT id FROM evento ORDER BY id DESC LIMIT 1 OFFSET ?)""", (MAX_EVENTOS,))


def limitar_login(request, alias):
    # Normalizar evita eludir el límite variando mayúsculas del mismo alias.
    request.state.alias_seguridad = huella(alias.strip().casefold())
    espera = request.app.state.seguridad.consumir([
        ("alias:" + request.state.alias_seguridad, 10, 600),
    ])
    if espera:
        raise HTTPException(429, "Demasiados intentos. Inténtalo más tarde.",
                            headers={"Retry-After": str(espera), "Cache-Control": "no-store"})


class SeguridadHTTP(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        # CORS maneja el preflight. El healthcheck no consume cupos de usuarios.
        if request.method == "OPTIONS" or (request.method == "GET" and request.url.path == "/health"):
            return await call_next(request)
        registro = request.app.state.seguridad
        ip = origen(request)
        reglas = [("peticiones:" + ip, 120, 60)]
        if request.method == "POST" and request.url.path.rstrip("/") in AUTH:
            reglas.append(("autenticacion:" + ip, 30, 600))
        try:
            espera = await run_in_threadpool(registro.consumir, reglas)
            if espera:
                respuesta = JSONResponse({"detail": "Demasiadas peticiones. Inténtalo más tarde."},
                                         status_code=429, headers={"Retry-After": str(espera),
                                                                  "Cache-Control": "no-store"})
            else:
                respuesta = await call_next(request)
        except (sqlite3.Error, OSError):
            LOG.error("seguridad: almacenamiento no disponible")
            return JSONResponse({"detail": "Control de acceso temporalmente no disponible."},
                                status_code=503, headers={"Cache-Control": "no-store", "Retry-After": "5"})

        estado = respuesta.status_code
        evento = getattr(request.state, "evento_seguridad", None)
        if estado == 429:
            evento = "acceso_limitado"
        elif estado in (401, 403):
            evento = "acceso_denegado"
        if request.method == "POST" and request.url.path.rstrip("/") in AUTH and estado != 429:
            evento = "autenticacion_exitosa" if 200 <= estado < 300 else "autenticacion_fallida"
        if evento:
            # Solo la plantilla de la ruta; nunca URL, query, body, token ni contraseña.
            ruta = getattr(request.scope.get("route"), "path", "sin_ruta")
            datos = (evento, ip, getattr(request.state, "alias_seguridad", None),
                     request.method, ruta, estado)
            try:
                await run_in_threadpool(registro.registrar, *datos)
            except (sqlite3.Error, OSError):
                # No convertir una operación ya confirmada en un error/reintento.
                LOG.error("seguridad: auditoria local no disponible; evento=%s", json.dumps(datos))
        return respuesta


def consultar():
    parser = argparse.ArgumentParser(description="Consulta local de la bitácora de seguridad (#97)")
    parser.add_argument("--ultimos", type=int, default=20)
    args = parser.parse_args()
    ruta = RegistroSeguridad().ruta.resolve()
    with closing(sqlite3.connect(ruta.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        for fila in db.execute("SELECT * FROM evento ORDER BY id DESC LIMIT ?", (max(1, min(args.ultimos, 1000)),)):
            print(json.dumps(dict(fila), ensure_ascii=False))


if __name__ == "__main__":
    consultar()
