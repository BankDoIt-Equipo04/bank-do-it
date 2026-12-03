"""Registro y sesiones para el bankroll personal."""
import hashlib
import secrets
import sqlite3
import time
from decimal import Decimal
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field, SecretStr, StringConstraints

from .apuestas import Identificador, Ruta, transaccion
from .seguridad import limitar_login

router = APIRouter(prefix="/auth", tags=["Cuentas"])
Alias = Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^[a-zA-Z0-9_.-]{3,40}$")]
Portador = Annotated[HTTPAuthorizationCredentials | None, Depends(HTTPBearer(auto_error=False))]
ESQUEMA_HTTP = "bearer"
DURACION_SEGUNDOS = 24 * 60 * 60


class Credenciales(BaseModel):
    alias: Alias
    password: SecretStr = Field(max_length=128)


class Registro(Credenciales):
    password: SecretStr = Field(min_length=8, max_length=128)
    saldo_inicial: Decimal = Field(ge=0, max_digits=10, decimal_places=2)


class Recuperar(BaseModel):
    codigo: SecretStr = Field(min_length=1, max_length=128)
    password: SecretStr = Field(min_length=8, max_length=128)


class ConfirmarClave(BaseModel):
    password: SecretStr = Field(min_length=1, max_length=128)


def nuevo_codigo():
    texto = secrets.token_hex(16).upper()
    return "-".join(texto[i:i + 4] for i in range(0, len(texto), 4))


def huella_codigo(codigo):
    return huella(codigo.strip().replace("-", "").replace(" ", "").upper())


def tarjeta(response, alias, codigo):
    response.headers["Cache-Control"] = "no-store"
    return {"alias": alias, "codigo": codigo}


def origen_intento(request):
    return huella(request.client.host if request.client else "local")


def limitar(intentos):
    if intentos > 10:
        raise HTTPException(429, "Demasiados intentos. Espera diez minutos.")


def derivar(password, sal):
    return hashlib.pbkdf2_hmac("sha256", password.get_secret_value().encode(), sal, 600_000)


def huella(token):
    return hashlib.sha256(token.encode()).digest()


@router.post("/registro", status_code=201)
def registrar(datos: Registro, ruta: Ruta, response: Response):
    codigo = nuevo_codigo()
    sal = secrets.token_bytes(16)
    clave = derivar(datos.password, sal)
    with transaccion(ruta, escritura=True) as db:
        if db.execute("SELECT 1 FROM cuenta WHERE alias = ?", (datos.alias,)).fetchone():
            raise HTTPException(409, "El alias ya está registrado.")
        usuario_id = db.execute("INSERT INTO bankroll (inicial) VALUES (?)",
                                (int(datos.saldo_inicial * 100),)).lastrowid
        db.execute("INSERT INTO cuenta (usuario_id, alias, sal, clave_derivada) VALUES (?, ?, ?, ?)",
                   (usuario_id, datos.alias, sal, clave))
        db.execute("INSERT INTO recuperacion VALUES (?, ?)", (usuario_id, huella_codigo(codigo)))
    return {"usuario_id": usuario_id, **tarjeta(response, datos.alias, codigo)}


@router.post("/login")
def iniciar(datos: Credenciales, ruta: Ruta, response: Response, request: Request):
    limitar_login(request, datos.alias)
    with transaccion(ruta) as db:
        cuenta = db.execute("SELECT * FROM cuenta WHERE alias = ?", (datos.alias,)).fetchone()
    # El alias desconocido también pasa por la derivación de contraseña.
    candidato = derivar(datos.password, cuenta["sal"] if cuenta else bytes(16))
    if cuenta is None or not secrets.compare_digest(candidato, cuenta["clave_derivada"]):
        raise HTTPException(401, "Alias o contraseña incorrectos.")
    ahora = int(time.time())
    token = secrets.token_urlsafe(32)
    with transaccion(ruta, escritura=True) as db:
        vigente = db.execute("SELECT sal FROM cuenta WHERE usuario_id=?", (cuenta["usuario_id"],)).fetchone()
        if vigente["sal"] != cuenta["sal"]:
            raise HTTPException(401, "Alias o contraseña incorrectos.")
        db.execute("DELETE FROM sesion WHERE vence <= ?", (ahora,))
        db.execute("INSERT INTO sesion (huella, usuario_id, vence) VALUES (?, ?, ?)",
                   (huella(token), cuenta["usuario_id"], ahora + DURACION_SEGUNDOS))
    response.headers["Cache-Control"] = "no-store"
    return {"usuario_id": cuenta["usuario_id"], "alias": cuenta["alias"],
            "access_token": token, "token_type": ESQUEMA_HTTP, "expires_in": DURACION_SEGUNDOS}


def sesion_actual(credencial: Portador, ruta: Ruta):
    if credencial:
        with transaccion(ruta) as db:
            sesion = db.execute("SELECT usuario_id, huella FROM sesion WHERE huella = ? AND vence > ?",
                                (huella(credencial.credentials), int(time.time()))).fetchone()
        if sesion:
            return sesion
    raise HTTPException(401, "Inicia sesión.", headers={"WWW-Authenticate": "Bearer"})


Sesion = Annotated[sqlite3.Row, Depends(sesion_actual)]


def exigir_titular(usuario_id: Identificador, sesion: Sesion, request: Request):
    if usuario_id != sesion["usuario_id"]:
        request.state.evento_seguridad = "acceso_denegado"
        raise HTTPException(404, "Recurso inexistente.")


@router.post("/logout", status_code=204)
def cerrar(ruta: Ruta, sesion: Sesion):
    with transaccion(ruta, escritura=True) as db:
        db.execute("DELETE FROM sesion WHERE huella = ?", (sesion["huella"],))
    return Response(status_code=204)

def limitar_sqlite(request, ruta):
    ventana = int(time.time()) // 600
    origen = origen_intento(request)
    with transaccion(ruta, escritura=True) as db:
        db.execute("DELETE FROM limite_recuperacion WHERE ventana <> ?", (ventana,))
        db.execute("""INSERT INTO limite_recuperacion VALUES (?, ?, 1)
                      ON CONFLICT(origen) DO UPDATE SET intentos=intentos+1""", (origen, ventana))
        intentos = db.execute("SELECT intentos FROM limite_recuperacion WHERE origen=?", (origen,)).fetchone()[0]
    limitar(intentos)


@router.post("/recuperar")
def recuperar(datos: Recuperar, request: Request, response: Response, ruta: Ruta):
    limitar_sqlite(request, ruta)
    anterior = huella_codigo(datos.codigo.get_secret_value())
    codigo = nuevo_codigo()
    with transaccion(ruta, escritura=True) as db:
        cuenta = db.execute("""SELECT usuario_id, alias FROM recuperacion JOIN cuenta USING(usuario_id)
                               WHERE huella=?""", (anterior,)).fetchone()
        if not cuenta:
            raise HTTPException(400, "Código de recuperación inválido o ya utilizado.")
        uid = cuenta["usuario_id"]
        sal = secrets.token_bytes(16)
        db.execute("UPDATE cuenta SET sal=?, clave_derivada=? WHERE usuario_id=?", (sal, derivar(datos.password, sal), uid))
        db.execute("UPDATE recuperacion SET huella=? WHERE usuario_id=?", (huella_codigo(codigo), uid))
        db.execute("DELETE FROM sesion WHERE usuario_id=?", (uid,))
    return tarjeta(response, cuenta["alias"], codigo)


@router.post("/codigo")
def renovar_codigo(datos: ConfirmarClave, request: Request, response: Response, ruta: Ruta, sesion: Sesion):
    limitar_sqlite(request, ruta)
    uid = sesion["usuario_id"]
    with transaccion(ruta, escritura=True) as db:
        cuenta = db.execute("SELECT * FROM cuenta WHERE usuario_id=?", (uid,)).fetchone()
        if not secrets.compare_digest(derivar(datos.password, cuenta["sal"]), cuenta["clave_derivada"]):
            raise HTTPException(400, "La contraseña actual es incorrecta.")
        codigo = nuevo_codigo()
        db.execute("""INSERT INTO recuperacion VALUES (?, ?) ON CONFLICT(usuario_id)
                      DO UPDATE SET huella=excluded.huella""", (uid, huella_codigo(codigo)))
    return tarjeta(response, cuenta["alias"], codigo)
