import json
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app import postgres, seguridad
from app.datos_demo import preparar, ruta_demo
from app.main import app
from app.seguridad import RegistroSeguridad, SeguridadHTTP


@pytest.fixture
def cliente(tmp_path):
    ruta = tmp_path / "negocio.sqlite3"
    preparar(ruta)
    app.dependency_overrides[ruta_demo] = lambda: ruta
    try:
        with TestClient(app) as cliente:
            yield cliente
    finally:
        app.dependency_overrides.pop(ruta_demo)


def eventos(registro):
    with closing(sqlite3.connect(registro.ruta)) as db:
        db.row_factory = sqlite3.Row
        return [dict(f) for f in db.execute("SELECT * FROM evento ORDER BY id")]


@pytest.mark.parametrize("modo", ["sqlite", "postgres"])
def test_login_limita_antes_de_verificar_password(cliente, tmp_path, monkeypatch, modo):
    consultas = []
    if modo == "postgres":
        @contextmanager
        def sin_cuenta():
            consultas.append(1)
            yield SimpleNamespace(execute=lambda *a: SimpleNamespace(fetchone=lambda: None))
        monkeypatch.setattr(postgres, "conexion", sin_cuenta)
        pg = FastAPI()
        pg.state.seguridad = RegistroSeguridad(tmp_path / "pg-seguridad.sqlite3")
        pg.add_middleware(SeguridadHTTP)
        pg.include_router(postgres.cuentas_pg)
        cliente = TestClient(pg)

    reloj = SimpleNamespace(time=lambda: 1000)
    monkeypatch.setattr(seguridad, "time", reloj)
    for n in range(10):
        alias = "NO_EXISTE" if n % 2 else "no_existe"
        assert cliente.post("/auth/login", json={"alias": alias, "password": "incorrecta"}).status_code == 401
    # En PostgreSQL el 11.º intento no abre conexión ni deriva la contraseña.
    bloqueado = cliente.post("/auth/login", json={"alias": "no_existe", "password": "incorrecta"})
    assert bloqueado.status_code == 429
    assert bloqueado.headers["retry-after"] == "600"
    if modo == "postgres":
        assert len(consultas) == 10
    reloj.time = lambda: 1599
    assert cliente.post("/auth/login", json={"alias": "no_existe", "password": "incorrecta"}).headers["retry-after"] == "1"
    reloj.time = lambda: 1600
    assert cliente.post("/auth/login", json={"alias": "no_existe", "password": "incorrecta"}).status_code == 401


def test_ip_limita_alias_distintos_y_cabecera_falsa(cliente):
    # La validación 422 evita gastar PBKDF2 en este ensayo del límite por origen.
    for n in range(30):
        assert cliente.post("/auth/login", json={}, headers={"X-Forwarded-For": f"192.0.2.{n}"}).status_code == 422
    respuesta = cliente.post("/auth/login", json={}, headers={"X-Forwarded-For": "198.51.100.1"})
    assert respuesta.status_code == 429
    assert 1 <= int(respuesta.headers["retry-after"]) <= 600


def test_limite_general_cors_y_health(cliente):
    for _ in range(120):
        assert cliente.get("/no-existe").status_code == 404
    respuesta = cliente.get("/no-existe", headers={"Origin": "https://bankdoit-equipo04.github.io"})
    assert respuesta.status_code == 429
    assert respuesta.headers["access-control-allow-origin"] == "https://bankdoit-equipo04.github.io"
    assert "Retry-After" in respuesta.headers["access-control-expose-headers"]
    assert respuesta.headers["x-content-type-options"] == "nosniff"
    assert respuesta.headers["cache-control"] == "no-store"
    assert cliente.get("/health").status_code == 200
    assert cliente.options("/auth/login", headers={"Origin": "https://bankdoit-equipo04.github.io",
        "Access-Control-Request-Method": "POST"}).status_code == 200
    otro = TestClient(app, client=("192.0.2.1", 1234))
    assert otro.get("/no-existe").status_code == 404


def test_auditoria_exito_fallo_denegacion_sin_secretos(cliente):
    credenciales = {"alias": "Privado", "password": "Password-de-prueba"}
    assert cliente.post("/auth/registro", json={**credenciales, "saldo_inicial": 100}).status_code == 201
    login = cliente.post("/auth/login", json=credenciales).json()
    token = login["access_token"]
    cabecera = {"Authorization": "Bearer " + token}
    assert cliente.get(f"/usuarios/{login['usuario_id']}/bankroll", headers=cabecera).status_code == 200
    assert cliente.get("/usuarios/9999/bankroll?password=no_registrar_esto", headers=cabecera).status_code == 404
    assert cliente.get("/usuarios/9999/bankroll").status_code == 401
    assert cliente.post("/auth/login", json={**credenciales, "password": "Password-invalido"}).status_code == 401
    filas = eventos(app.state.seguridad)
    assert [f["evento"] for f in filas] == ["autenticacion_exitosa", "autenticacion_exitosa",
                                           "acceso_denegado", "acceso_denegado", "autenticacion_fallida"]
    assert filas[1]["alias"] == seguridad.huella("privado")
    assert filas[2]["ruta"] == "/usuarios/{usuario_id}/bankroll"
    contenido = json.dumps(filas)
    for secreto in (token, credenciales["password"], "Privado", "Password-invalido", "no_registrar_esto"):
        assert secreto not in contenido


def test_bloqueo_persiste_y_es_atomico_entre_instancias(tmp_path):
    ruta = tmp_path / "persistente.sqlite3"
    def intento(_):
        return RegistroSeguridad(ruta).consumir([("alias:prueba", 10, 600)])
    with ThreadPoolExecutor(max_workers=8) as pool:
        resultados = list(pool.map(intento, range(30)))
    assert resultados.count(0) == 10
    assert RegistroSeguridad(ruta).consumir([("alias:prueba", 10, 600)]) > 0


def test_alias_se_comparte_entre_origenes(cliente):
    app.state.seguridad.consumir([("alias:" + seguridad.huella("victima"), 1, 600)])
    # Completar los diez intentos permitidos a través del almacenamiento común.
    for _ in range(9):
        app.state.seguridad.consumir([("alias:" + seguridad.huella("victima"), 10, 600)])
    otro = TestClient(app, client=("203.0.113.2", 1234))
    assert otro.post("/auth/login", json={"alias": "VICTIMA", "password": "incorrecta"}).status_code == 429


def test_retencion_y_capacidad_acotadas(tmp_path, monkeypatch):
    registro = RegistroSeguridad(tmp_path / "limites.sqlite3")
    monkeypatch.setattr(seguridad, "MAX_EVENTOS", 3)
    monkeypatch.setattr(seguridad, "MAX_CONTADORES", 2)
    reloj = SimpleNamespace(time=lambda: 1000)
    monkeypatch.setattr(seguridad, "time", reloj)
    for _ in range(5):
        registro.registrar("acceso_limitado", "hash", None, "GET", "/ruta", 429)
    assert len(eventos(registro)) == 3
    assert registro.consumir([("a", 1, 60), ("b", 1, 60)]) == 0
    assert registro.consumir([("c", 1, 60)]) == 60
    reloj.time = lambda: 1060
    assert registro.consumir([("c", 1, 60)]) == 0
    reloj.time = lambda: 1000 + seguridad.RETENCION + 1
    registro.registrar("nuevo", "hash", None, "GET", "/ruta", 401)
    assert len(eventos(registro)) == 1


def test_almacenamiento_no_disponible_cierra_acceso_con_cors(cliente, monkeypatch):
    def falla(*_):
        raise sqlite3.OperationalError("detalle-interno-no-publicar")
    monkeypatch.setattr(app.state.seguridad, "consumir", falla)
    respuesta = cliente.post("/auth/login", json={}, headers={"Origin": "https://bankdoit-equipo04.github.io"})
    assert respuesta.status_code == 503
    assert "detalle-interno" not in respuesta.text
    assert respuesta.headers["access-control-allow-origin"] == "https://bankdoit-equipo04.github.io"


def test_fallo_auditoria_no_repite_operacion_confirmada(cliente, monkeypatch, caplog):
    def falla(*_):
        raise sqlite3.OperationalError("disco")
    monkeypatch.setattr(app.state.seguridad, "registrar", falla)
    respuesta = cliente.post("/auth/registro", json={"alias": "PruebaLog", "password": "Clave-secreta", "saldo_inicial": 0})
    assert respuesta.status_code == 201
    assert "auditoria local no disponible" in caplog.text
    assert "Clave-secreta" not in caplog.text
    assert "PruebaLog" not in caplog.text


def test_admin_denegado_queda_registrado(tmp_path):
    pg = FastAPI()
    pg.state.seguridad = RegistroSeguridad(tmp_path / "admin.sqlite3")
    pg.add_middleware(SeguridadHTTP)
    @pg.get("/admin/cuentas")
    def denegado():
        from fastapi import HTTPException
        raise HTTPException(403, "administrador_requerido")
    assert TestClient(pg).get("/admin/cuentas").status_code == 403
    assert eventos(pg.state.seguridad)[0]["evento"] == "acceso_denegado"
