"""Cuentas y apuestas del entorno distribuido (#33)."""
import hashlib
import os
import secrets
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from typing import Annotated

import psycopg
from fastapi import APIRouter, Depends, HTTPException, Request, Response
from psycopg.rows import dict_row
from pydantic import AwareDatetime, BaseModel, Field
from pathlib import Path
from tempfile import NamedTemporaryFile

from fastapi.responses import FileResponse
from starlette.concurrency import run_in_threadpool

from .recuerdos import MAX_BYTES, validar_imagen

from .apuestas import (
    Clave,
    Identificador,
    NuevaApuesta,
    Origen,
    Resolucion,
    filtrar_apuestas,
)
from .cuentas import (
    DURACION_SEGUNDOS,
    ESQUEMA_HTTP,
    Credenciales,
    Portador,
    Recuperar,
    Registro,
    derivar,
    huella,
    huella_codigo,
    limitar,
    nuevo_codigo,
    origen_intento,
    tarjeta,
)
from .movimientos import LimiteSemanal, Operacion
from .resultados import resultados_personales
from .seguridad import limitar_login

cuentas_pg = APIRouter(prefix="/auth", tags=["Cuentas"])
admin_pg = APIRouter(prefix="/admin", tags=["Administración"])
ERRORES = {
    "partido_duplicado": 409, "equipos_invalidos": 422,
    "administrador_requerido": 403, "sesion_invalida": 401,
    "alias_duplicado": 409, "cuenta_no_activa": 403, "usuario_inexistente": 404,
    "apuesta_inexistente": 404, "partido_inexistente": 404, "partido_no_disponible": 409,
    "movimiento_invalido": 422,
    "saldo_insuficiente": 409, "clave_reutilizada": 409, "resultado_en_conflicto": 409,
}


@contextmanager
def conexion(usuario_id=None):
    nodo = "PAR" if usuario_id is not None and usuario_id % 2 == 0 else "IMPAR"
    dsn = os.environ.get(f"BANKDOIT_PG_{nodo}_DSN")
    if usuario_id is None:
        dsn = os.environ.get("BANKDOIT_PG_DIRECTORIO_DSN") or dsn
    if not dsn:
        raise HTTPException(503, "Falta configurar la conexión a PostgreSQL.")
    try:
        with psycopg.connect(dsn, password=os.environ.get("BANKDOIT_PG_PASSWORD"),
                             row_factory=dict_row, connect_timeout=5) as db:
            yield db
    except psycopg.errors.RaiseException as error:
        mensaje = error.diag.message_primary
        if mensaje not in ERRORES:
            raise
        raise HTTPException(ERRORES[mensaje], mensaje) from error
    except psycopg.OperationalError as error:
        raise HTTPException(503, "PostgreSQL no está disponible.") from error


@cuentas_pg.post("/registro", status_code=201)
def registrar(datos: Registro, response: Response):
    sal = secrets.token_bytes(16)
    clave = derivar(datos.password, sal)
    with conexion() as db:
        try:
            with db.transaction():
                uid = db.execute("SELECT registrar_cuenta(%s,%s,%s) AS id",
                                 (datos.alias, sal, clave)).fetchone()["id"]
            alias = datos.alias
        except psycopg.errors.RaiseException as error:
            if error.diag.message_primary != "alias_duplicado":
                raise
            cuenta = db.execute("SELECT * FROM buscar_cuenta(%s)", (datos.alias,)).fetchone()
            if (cuenta["estado"] != "pendiente" or not secrets.compare_digest(
                    derivar(datos.password, cuenta["sal"]), cuenta["clave_derivada"])):
                raise HTTPException(409, "El alias ya está registrado.") from error
            uid, alias = cuenta["usuario_id"], cuenta["alias"]
            clave = cuenta["clave_derivada"]
            sal = cuenta["sal"]
    with conexion(uid) as db:
        marca = hashlib.sha256(clave).hexdigest()
        db.execute("SELECT asegurar_usuario_api(%s,%s,%s,%s)", (uid, alias, marca, datos.saldo_inicial))
    with conexion() as db:
        codigo = nuevo_codigo()
        db.execute("SELECT activar_cuenta(%s)", (uid,))
        if not db.execute("SELECT guardar_codigo(%s,%s,%s,true) AS alias", (uid, sal, huella_codigo(codigo))).fetchone()["alias"]:
            raise HTTPException(409, "Vuelve a iniciar sesión.")
    return {"usuario_id": uid, **tarjeta(response, alias, codigo)}


@cuentas_pg.post("/login")
def iniciar(datos: Credenciales, response: Response, request: Request):
    limitar_login(request, datos.alias)
    with conexion() as db:
        cuenta = db.execute("SELECT * FROM buscar_cuenta(%s)", (datos.alias,)).fetchone()
        if cuenta:
            db.execute("SELECT pg_advisory_xact_lock(%s::bigint)", (cuenta["usuario_id"],))
            cuenta = db.execute("SELECT * FROM buscar_cuenta(%s)", (datos.alias,)).fetchone()
        candidato = derivar(datos.password, cuenta["sal"] if cuenta else bytes(16))
        if not cuenta or not secrets.compare_digest(candidato, cuenta["clave_derivada"]):
            raise HTTPException(401, "Alias o contraseña incorrectos.")
        token = secrets.token_urlsafe(32)
        vence = datetime.now(UTC) + timedelta(seconds=DURACION_SEGUNDOS)
        db.execute("SELECT crear_sesion(%s,%s,%s)", (huella(token), cuenta["usuario_id"], vence))
    response.headers["Cache-Control"] = "no-store"
    return {"usuario_id": cuenta["usuario_id"], "alias": cuenta["alias"], "access_token": token,
            "rol": cuenta["rol"], "token_type": ESQUEMA_HTTP, "expires_in": DURACION_SEGUNDOS}


def sesion(credencial: Portador):
    if credencial:
        digest = huella(credencial.credentials)
        with conexion() as db:
            uid = db.execute("SELECT validar_sesion(%s) AS id", (digest,)).fetchone()["id"]
        if uid is not None:
            return uid, digest
    raise HTTPException(401, "Inicia sesión.", headers={"WWW-Authenticate": "Bearer"})


SesionPG = Annotated[tuple, Depends(sesion)]


def limitar_pg(request):
    with conexion() as db:
        intentos = db.execute("SELECT contar_recuperacion(%s) AS total", (origen_intento(request),)).fetchone()["total"]
    limitar(intentos)


@cuentas_pg.post("/recuperar")
def recuperar(datos: Recuperar, request: Request, response: Response):
    limitar_pg(request)
    codigo = nuevo_codigo()
    sal = secrets.token_bytes(16)
    with conexion() as db:
        alias = db.execute("SELECT recuperar_cuenta(%s,%s,%s,%s) AS alias",
                           (huella_codigo(datos.codigo.get_secret_value()), huella_codigo(codigo),
                            sal, derivar(datos.password, sal))).fetchone()["alias"]
        if not alias:
            raise HTTPException(400, "Código de recuperación inválido o ya utilizado.")
    return tarjeta(response, alias, codigo)


@cuentas_pg.post("/codigo")
def renovar_codigo(datos: Credenciales, actual: SesionPG, request: Request, response: Response):
    limitar_pg(request)
    with conexion() as db:
        cuenta = db.execute("SELECT * FROM buscar_cuenta(%s)", (datos.alias,)).fetchone()
        if not cuenta or cuenta["usuario_id"] != actual[0] or not secrets.compare_digest(
                derivar(datos.password, cuenta["sal"]), cuenta["clave_derivada"]):
            raise HTTPException(400, "La contraseña actual es incorrecta.")
        codigo = nuevo_codigo()
        alias = db.execute("SELECT guardar_codigo(%s,%s,%s,false) AS alias",
                           (actual[0], cuenta["sal"], huella_codigo(codigo))).fetchone()["alias"]
        if not alias:
            raise HTTPException(409, "Vuelve a iniciar sesión.")
    return tarjeta(response, alias, codigo)


@admin_pg.get("/cuentas")
def listar_cuentas(actual: SesionPG):
    with conexion() as db:
        return db.execute("SELECT alias, estado FROM listar_cuentas_admin(%s)", (actual[1],)).fetchall()


@admin_pg.get("/equipos")
def catalogo_equipos(actual: SesionPG):
    with conexion() as db:
        # Autorizar con la misma función del directorio que protege las cuentas.
        db.execute("SELECT exigir_administrador(%s)", (actual[1],))
        equipos = db.execute(
            "SELECT e.equipo_id, e.nombre, d.deporte_id, d.nombre AS deporte "
            "FROM equipo e JOIN deporte d USING (deporte_id) ORDER BY d.nombre, e.nombre"
        ).fetchall()
        return {"equipos": equipos}


class NuevoPartido(BaseModel):
    deporte_id: int = Field(gt=0, le=32767)
    equipo_local_id: int = Field(gt=0, le=2**63 - 1)
    equipo_visitante_id: int = Field(gt=0, le=2**63 - 1)
    fecha_hora: AwareDatetime


@admin_pg.post("/partidos", status_code=201)
def crear_partido(datos: NuevoPartido, actual: SesionPG):
    with conexion() as db:
        return db.execute(
            "SELECT crear_partido_admin(%s,%s::smallint,%s,%s,%s) AS partido_id",
            (actual[1], datos.deporte_id, datos.equipo_local_id, datos.equipo_visitante_id, datos.fecha_hora),
        ).fetchone()


@cuentas_pg.post("/logout", status_code=204)
def cerrar(actual: SesionPG):
    with conexion() as db:
        db.execute("SELECT cerrar_sesion(%s)", (actual[1],))
    return Response(status_code=204)


def titular(usuario_id: Identificador, actual: SesionPG, request: Request):
    if actual[0] != usuario_id:
        request.state.evento_seguridad = "acceso_denegado"
        raise HTTPException(404, "Recurso inexistente.")


apuestas_pg = APIRouter(prefix="/usuarios/{usuario_id}", tags=["Apuestas"],
                        dependencies=[Depends(titular)])

def carpeta_recuerdos() -> Path:
    ruta = os.environ.get("BANKDOIT_RECUERDOS_DIR")
    if not ruta:
        raise HTTPException(503, "Falta configurar el almacenamiento de recuerdos.")
    return Path(ruta)


@apuestas_pg.get("/apuestas/{apuesta_id}/recuerdo")
def leer_recuerdo(usuario_id: Identificador, apuesta_id: Identificador):
    with conexion(usuario_id) as db:
        foto = db.execute(
            "SELECT * FROM leer_recuerdo_api(%s, %s)",
            (usuario_id, apuesta_id),
        ).fetchone()

    headers = {"Cache-Control": "private, no-store"}
    if foto is None:
        return Response(status_code=204, headers=headers)

    archivo = carpeta_recuerdos() / foto["ruta_objeto"]
    if not archivo.is_file():
        raise HTTPException(503, "La imagen no está disponible.")
    return FileResponse(archivo, media_type=foto["tipo_mime"], headers=headers)


def guardar_recuerdo(usuario_id: int, apuesta_id: int, datos: bytes):
    tipo = validar_imagen(datos)
    carpeta = carpeta_recuerdos()
    huella_foto = hashlib.sha256(datos).hexdigest()
    nombre = f"{usuario_id}-{apuesta_id}-{huella_foto}"

    with conexion(usuario_id) as db:
        db.execute(
            "SELECT * FROM leer_recuerdo_api(%s, %s)",
            (usuario_id, apuesta_id),
        )
        carpeta.mkdir(parents=True, exist_ok=True)
        destino = carpeta / nombre
        if not destino.is_file():
            temporal = None
            try:
                with NamedTemporaryFile(dir=carpeta, delete=False) as archivo:
                    temporal = Path(archivo.name)
                    archivo.write(datos)
                temporal.replace(destino)
            finally:
                if temporal is not None:
                    temporal.unlink(missing_ok=True)

        db.execute(
            "SELECT guardar_recuerdo_api(%s, %s, %s, %s, %s)",
            (usuario_id, apuesta_id, nombre, tipo, len(datos)),
        )


@apuestas_pg.put("/apuestas/{apuesta_id}/recuerdo", status_code=204)
async def adjuntar_recuerdo(
    usuario_id: Identificador, apuesta_id: Identificador, request: Request
):
    datos = bytearray()
    async for bloque in request.stream():
        if len(datos) + len(bloque) > MAX_BYTES:
            raise HTTPException(413, "El tamaño máximo es de 10 MB.")
        datos.extend(bloque)

    await run_in_threadpool(guardar_recuerdo, usuario_id, apuesta_id, bytes(datos))
    return Response(status_code=204)

def historial_db(db, uid):
    return db.execute("SELECT consultar_historial(%s) AS historial", (uid,)).fetchone()["historial"]


@apuestas_pg.get("/historial")
def historial(usuario_id: Identificador, origen: Origen | None = None, deporte: str | None = None):
    with conexion(usuario_id) as db:
        actual = historial_db(db, usuario_id)
        actual["apuestas"] = filtrar_apuestas(actual["apuestas"], actual["partidos"], origen, deporte)
        return actual


@apuestas_pg.get("/bankroll")
def consultar(usuario_id: Identificador):
    with conexion(usuario_id) as db:
        return saldos_pg(saldo_pg(db, usuario_id))


def saldo_pg(db, usuario_id):
    return db.execute("SELECT * FROM consultar_bankroll(%s)", (usuario_id,)).fetchone()


def saldos_pg(saldo):
    return {"disponible": format(saldo["saldo_disponible"], ".2f"),
            "en_juego": format(saldo["monto_en_juego"], ".2f")}


def presupuesto_pg(saldo):
    limite = saldo["limite_semanal"]
    return {"limite_centavos": None if limite is None else int(limite * 100),
            "usado_centavos": int(saldo["apostado_semana"] * 100)}


@apuestas_pg.get("/bankroll/movimientos")
def consultar_movimientos(usuario_id: Identificador):
    with conexion(usuario_id) as db:
        db.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        saldo = saldo_pg(db, usuario_id)
        filas = db.execute("SELECT * FROM consultar_movimientos_api(%s) ORDER BY id DESC",
                           (usuario_id,)).fetchall()
        ganancia = sum(fila["cambio_disponible"] + fila["cambio_en_juego"]
                       for fila in filas if fila["apuesta_id"] is not None)
        for fila in filas:
            for campo in ("cambio_disponible", "cambio_en_juego"):
                fila[campo] = format(fila[campo], ".2f")
        return {"bankroll": saldos_pg(saldo), "presupuesto": presupuesto_pg(saldo),
                "ganancia_deportiva": format(ganancia, ".2f"), "movimientos": filas}


@apuestas_pg.post("/bankroll/movimientos", status_code=201)
def registrar_movimiento(usuario_id: Identificador, datos: Operacion, clave: Clave, response: Response):
    with conexion(usuario_id) as db:
        movimiento = db.execute("SELECT * FROM registrar_movimiento_api(%s, %s, %s, %s)",
                                (usuario_id, datos.tipo, datos.monto, clave)).fetchone()
        if movimiento["repetido"]:
            response.status_code = 200
        return {"movimiento_id": movimiento["id"], "bankroll": saldos_pg(saldo_pg(db, usuario_id))}


@apuestas_pg.put("/bankroll/presupuesto")
def cambiar_limite(usuario_id: Identificador, datos: LimiteSemanal):
    with conexion(usuario_id) as db:
        db.execute("SELECT cambiar_limite_api(%s, %s)", (usuario_id, datos.limite))
        return presupuesto_pg(saldo_pg(db, usuario_id))


def respuesta(historial, apuesta_id):
    apuesta = next(a for a in historial["apuestas"] if a["id"] == apuesta_id)
    return {"apuesta": apuesta, "bankroll": historial["bankroll"]}


@apuestas_pg.post("/apuestas", status_code=201)
def apostar(usuario_id: Identificador, datos: NuevaApuesta, clave: Clave, response: Response):
    with conexion(usuario_id) as db:
        fila = db.execute("SELECT * FROM registrar_apuesta(%s,%s,%s,%s,%s,%s,%s)",
                          (usuario_id, clave, datos.partido_id, datos.seleccion,
                           datos.monto, datos.cuota, datos.origen)).fetchone()
        actual = historial_db(db, usuario_id)
        resultado = respuesta(actual, fila["apuesta_id"])
        if fila["es_reenvio"]:
            if resultado["apuesta"]["origen"] != datos.origen:
                raise HTTPException(409, "clave_reutilizada")
            response.status_code = 200
        elif datos.exceso_aceptado is not None:
            presupuesto = actual["presupuesto"]
            limite = presupuesto["limite_centavos"]
            if limite is not None:
                exceso = presupuesto["usado_centavos"] - limite
                if exceso > datos.exceso_aceptado * 100:
                    raise HTTPException(409, {"exceso_centavos": exceso})
        return resultado


@apuestas_pg.put("/apuestas/{apuesta_id}/resultado")
def resolver(usuario_id: Identificador, apuesta_id: Identificador, datos: Resolucion):
    with conexion(usuario_id) as db:
        db.execute("SELECT * FROM resolver_apuesta(%s,%s,%s)", (usuario_id, apuesta_id, datos.resultado))
        return respuesta(historial_db(db, usuario_id), apuesta_id)


@apuestas_pg.get("/resultados")
def mis_resultados(usuario_id: Identificador, graficas: bool = False):
    with conexion(usuario_id) as db:
        filas = db.execute("SELECT * FROM movimientos_resultados(%s) ORDER BY movimiento_id", (usuario_id,)).fetchall()
    return resultados_personales(filas, graficas)
