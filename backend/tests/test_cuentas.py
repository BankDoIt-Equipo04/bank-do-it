import sqlite3
from contextlib import closing
from io import BytesIO

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app.datos_demo import preparar, ruta_demo
from app.main import app


@pytest.fixture
def api(tmp_path):
    ruta = tmp_path / "cuentas.sqlite3"
    preparar(ruta)
    app.dependency_overrides[ruta_demo] = lambda: ruta
    try:
        with TestClient(app) as cliente:
            yield cliente, ruta
    finally:
        app.dependency_overrides.pop(ruta_demo)


def crear(cliente, alias, saldo):
    datos = {"alias": alias, "password": "Solo-para-prueba"}
    registro = cliente.post("/auth/registro", json={**datos, "saldo_inicial": saldo})
    assert registro.status_code == 201
    login = cliente.post("/auth/login", json=datos)
    assert login.status_code == 200
    assert login.json()["usuario_id"] == registro.json()["usuario_id"]
    return f"/usuarios/{registro.json()['usuario_id']}", {"Authorization": "Bearer " + login.json()["access_token"]}


def test_dos_cuentas_y_sus_fotos(api):
    cliente, _ = api
    a, ha = crear(cliente, "equipo_a", "1000.00")
    b, hb = crear(cliente, "equipo_b", "250.00")
    datos = {"partido_id": 101, "seleccion": "Local", "monto": "100", "cuota": "2"}
    cab = {"Idempotency-Key": "prueba"}
    registro = cliente.post(a + "/apuestas", headers={**ha, **cab}, json=datos)
    assert registro.status_code == 201
    apuesta = f"/apuestas/{registro.json()['apuesta']['id']}"
    foto = BytesIO()
    Image.new("RGB", (2, 2)).save(foto, format="PNG")
    assert cliente.put(a + apuesta + "/recuerdo", headers=ha, content=foto.getvalue()).status_code == 204
    assert cliente.get(a + apuesta + "/recuerdo", headers=ha).content == foto.getvalue()

    for sufijo in ("/bankroll", "/historial", apuesta + "/recuerdo"):
        assert cliente.get(a + sufijo).status_code == 401
        assert cliente.get(a + sufijo, headers=hb).status_code == 404
    assert cliente.get(b + apuesta + "/recuerdo", headers=hb).status_code == 404
    assert cliente.put(a + apuesta + "/recuerdo", headers=hb, content=foto.getvalue()).status_code == 404
    assert cliente.put(a + apuesta + "/resultado", headers=hb, json={"resultado": "ganada"}).status_code == 404
    assert cliente.post(a + "/apuestas", headers={**hb, **cab}, json=datos).status_code == 404
    assert cliente.get(a + "/bankroll", headers=ha).json()["disponible"] == "900.00"
    assert cliente.get(b + "/bankroll", headers=hb).json()["disponible"] == "250.00"
    assert cliente.get(b + "/historial", headers=hb).json()["apuestas"] == []
    assert cliente.post("/auth/logout", headers=ha).status_code == 204
    assert cliente.get(a + "/bankroll", headers=ha).status_code == 401
    assert cliente.get(b + "/bankroll", headers=hb).status_code == 200


def test_credenciales_y_caducidad(api):
    cliente, ruta = api
    usuario, headers = crear(cliente, "Prueba", "0")
    datos = {"alias": "prueba", "password": "Solo-para-prueba"}
    assert cliente.post("/auth/registro", json={**datos, "saldo_inicial": "10"}).status_code == 409
    assert cliente.post("/auth/registro", json={**datos, "alias": "otro", "saldo_inicial": "-1"}).status_code == 422
    for alias in ("prueba", "no_existe"):
        res = cliente.post("/auth/login", json={"alias": alias, "password": "incorrecta"})
        assert res.status_code == 401
        assert res.json()["detail"] == "Alias o contraseña incorrectos."
    with closing(sqlite3.connect(ruta)) as db, db:
        assert db.execute("SELECT COUNT(*) FROM bankroll").fetchone() == (3,)
        sal, clave = db.execute("SELECT sal, clave_derivada FROM cuenta").fetchone()
        assert len(sal) == 16 and len(clave) == 32
        db.execute("UPDATE sesion SET vence = 0")
    assert cliente.get(usuario + "/bankroll", headers=headers).status_code == 401


def test_recuperacion_conserva_historial_y_revoca_acceso(api):
    cliente, ruta = api
    credenciales = {"alias": "RaulDemo", "password": "Solo-para-prueba"}
    registro = cliente.post("/auth/registro", json={**credenciales, "saldo_inicial": 50})
    codigo = registro.json()["codigo"]
    uid = registro.json()["usuario_id"]
    assert registro.headers["cache-control"] == "no-store"
    with closing(sqlite3.connect(ruta)) as db:
        assert len(db.execute("SELECT huella FROM recuperacion WHERE usuario_id=?", (uid,)).fetchone()[0]) == 32
    login = cliente.post("/auth/login", json=credenciales).json()
    headers = {"Authorization": "Bearer " + login["access_token"], "Idempotency-Key": "original"}
    base = f"/usuarios/{uid}"
    apuesta = {"partido_id": 101, "seleccion": "Local", "monto": 5, "cuota": 2}
    assert cliente.post(base + "/apuestas", json=apuesta, headers=headers).status_code == 201
    historial = cliente.get(base + "/historial", headers=headers).json()
    cambio = {"codigo": codigo.lower().replace("-", ""), "password": "Nueva-para-prueba"}
    res = cliente.post("/auth/recuperar", json=cambio)
    assert res.status_code == 200 and res.headers["cache-control"] == "no-store"
    assert res.json()["alias"] == credenciales["alias"] and res.json()["codigo"] != codigo
    assert cliente.post("/auth/recuperar", json=cambio).status_code == 400
    assert cliente.get(base + "/historial", headers=headers).status_code == 401
    assert cliente.post("/auth/login", json=credenciales).status_code == 401
    login = cliente.post("/auth/login", json={**credenciales, "password": cambio["password"]}).json()
    assert login["usuario_id"] == uid
    assert cliente.get(base + "/historial", headers={"Authorization": "Bearer " + login["access_token"]}).json() == historial


def test_cuenta_anterior_genera_y_renueva_codigo(api):
    cliente, ruta = api
    _, headers = crear(cliente, "antigua", 100)
    with closing(sqlite3.connect(ruta)) as db, db:
        db.execute("DELETE FROM recuperacion")
    clave = {"password": "Solo-para-prueba"}
    inicial = cliente.post("/auth/codigo", headers=headers, json=clave).json()["codigo"]
    assert cliente.post("/auth/codigo", headers=headers, json={"password": "incorrecta"}).status_code == 400
    actual = cliente.post("/auth/codigo", headers=headers, json=clave).json()["codigo"]
    assert inicial != actual
    assert cliente.post("/auth/recuperar", json={**clave, "codigo": inicial}).status_code == 400
    assert cliente.post("/auth/recuperar", json={**clave, "codigo": actual}).status_code == 200


def test_limite_de_recuperacion(api):
    cliente, _ = api
    for i in range(11):
        res = cliente.post("/auth/recuperar", json={"codigo": "incorrecto", "password": "Clave-de-prueba"})
        assert res.status_code == (400 if i < 10 else 429)
