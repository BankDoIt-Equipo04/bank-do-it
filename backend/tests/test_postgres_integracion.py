"""Prueba #33. Requiere dos fragmentos con catálogo 101 y escribe cuentas de prueba."""
import os
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from app.main import app

pytestmark = pytest.mark.skipif(os.getenv("BANKDOIT_BACKEND") != "postgres",
                                reason="Requiere el entorno de integración PostgreSQL")


def test_apuestas_en_ambos_fragmentos():
    from app.postgres import conexion
    cliente = TestClient(app)
    paridades = set()
    for _ in range(2):
        datos = {"alias": "prueba_" + uuid4().hex, "password": uuid4().hex}
        registro = cliente.post("/auth/registro", json={**datos, "saldo_inicial": 1000})
        assert registro.status_code == 201, registro.text
        uid = registro.json()["usuario_id"]
        paridades.add(uid % 2)
        login = cliente.post("/auth/login", json=datos)
        assert login.status_code == 200, login.text
        headers = {"Authorization": "Bearer " + login.json()["access_token"], "Idempotency-Key": "apuesta-100"}
        ruta = f"/usuarios/{uid}"
        apuesta = {"partido_id": 101, "seleccion": "Local", "monto": 100, "cuota": 2, "origen": "App A"}
        primera = cliente.post(ruta + "/apuestas", json=apuesta, headers=headers)
        segunda = cliente.post(ruta + "/apuestas", json=apuesta, headers=headers)
        assert primera.status_code == 201, primera.text
        assert segunda.status_code == 200, segunda.text
        assert primera.json() == segunda.json()
        historial = cliente.get(ruta + "/historial", headers=headers).json()
        assert len(historial["apuestas"]) == 1
        assert historial["bankroll"] == {"disponible": "900.00", "en_juego": "100.00"}
        assert historial["apuestas"][0]["origen"] == "App A"
        for deporte, cantidad in [("Fútbol", 1), ("Fútbol americano", 0)]:
            vista = cliente.get(ruta + "/historial", headers=headers,
                                params={"origen": "App A", "deporte": deporte}).json()
            assert len(vista["apuestas"]) == cantidad
            assert vista["bankroll"] == historial["bankroll"]
        conflicto = cliente.post(ruta + "/apuestas", json={**apuesta, "origen": "App B"}, headers=headers)
        assert conflicto.status_code == 409
        with conexion(uid) as db:
            assert db.execute("SELECT nombre FROM fragmento_local").fetchone()["nombre"] == (
                "impar" if uid % 2 else "par")
        apuesta_id = primera.json()["apuesta"]["id"]
        resuelta = cliente.put(f"{ruta}/apuestas/{apuesta_id}/resultado",
                               headers=headers, json={"resultado": "ganada"})
        assert resuelta.status_code == 200, resuelta.text
        assert resuelta.json()["bankroll"] == {"disponible": "1100.00", "en_juego": "0.00"}
        resultados = cliente.get(ruta + "/resultados", headers=headers).json()
        assert resultados["bankroll"] == resuelta.json()["bankroll"]
        assert resultados["evolucion"][-1]["total"] == "1100.00"
        assert resultados["ganancia_neta"] == "100.00"
        assert resultados["roi_por_deporte"][0]["roi_porcentaje"] == "100.00"
        assert resultados["rachas"]["maxima_ganadora"] == 1
        password = uuid4().hex
        renovado = cliente.post("/auth/codigo", headers=headers, json=datos)
        assert renovado.status_code == 200
        assert cliente.post("/auth/recuperar", json={"codigo": registro.json()["codigo"], "password": password}).status_code == 400
        cambio = {"codigo": renovado.json()["codigo"], "password": password}
        recuperada = cliente.post("/auth/recuperar", json=cambio)
        assert recuperada.json()["alias"] == datos["alias"]
        assert cliente.post("/auth/recuperar", json=cambio).status_code == 400
        assert cliente.post("/auth/login", json=datos).status_code == 401
        nueva = cliente.post("/auth/login", json={**datos, "password": password}).json()
        assert nueva["usuario_id"] == uid
        acceso = {"Authorization": "Bearer " + nueva["access_token"]}
        assert cliente.get(ruta + "/resultados", headers=acceso).json() == resultados
        assert cliente.post("/auth/logout", headers=acceso).status_code == 204
        assert cliente.get(ruta + "/historial", headers=headers).status_code == 401
    assert paridades == {0, 1}


def test_seguridad_login_y_auditoria_postgres(monkeypatch):
    """Ensayo real del #97: sesión válida, denegaciones y bloqueo temporal."""
    import sqlite3
    from contextlib import closing
    from types import SimpleNamespace

    from app import seguridad

    reloj = SimpleNamespace(time=lambda: 1000)
    monkeypatch.setattr(seguridad, "time", reloj)
    cliente = TestClient(app)
    datos = {"alias": "seg_" + uuid4().hex, "password": uuid4().hex}
    registro = cliente.post("/auth/registro", json={**datos, "saldo_inicial": 100})
    assert registro.status_code == 201, registro.text
    uid = registro.json()["usuario_id"]
    login = cliente.post("/auth/login", json=datos)
    assert login.status_code == 200, login.text
    token = login.json()["access_token"]
    headers = {"Authorization": "Bearer " + token}
    assert cliente.get(f"/usuarios/{uid}/bankroll", headers=headers).status_code == 200
    assert cliente.get(f"/usuarios/{uid + 1}/bankroll", headers=headers).status_code == 404
    assert cliente.get("/admin/cuentas", headers=headers).status_code == 403
    for _ in range(9):
        assert cliente.post("/auth/login", json={**datos, "password": "incorrecta"}).status_code == 401
    bloqueado = cliente.post("/auth/login", json=datos)
    assert bloqueado.status_code == 429
    assert bloqueado.headers["retry-after"] == "600"
    # Reiniciar el componente no borra el contador.
    app.state.seguridad = seguridad.RegistroSeguridad(app.state.seguridad.ruta)
    assert cliente.post("/auth/login", json=datos).status_code == 429
    reloj.time = lambda: 1600
    assert cliente.post("/auth/login", json=datos).status_code == 200
    with closing(sqlite3.connect(app.state.seguridad.ruta)) as db:
        filas = db.execute("SELECT evento, estado, alias FROM evento").fetchall()
    assert ("acceso_denegado", 404, None) in filas
    assert ("acceso_denegado", 403, None) in filas
    assert any(f[0] == "acceso_limitado" for f in filas)
    assert any(f[0] == "autenticacion_exitosa" and f[1] == 200 for f in filas)
    assert datos["password"] not in str(filas) and token not in str(filas)


def test_movimientos_y_presupuesto_en_ambos_fragmentos():
    from app.postgres import conexion

    cliente = TestClient(app)
    cuentas = []
    for _ in range(2):
        datos = {"alias": "mov_" + uuid4().hex, "password": uuid4().hex}
        registro = cliente.post("/auth/registro", json={**datos, "saldo_inicial": 100})
        assert registro.status_code == 201, registro.text
        login = cliente.post("/auth/login", json=datos)
        assert login.status_code == 200, login.text
        cuentas.append((registro.json()["usuario_id"], {"Authorization": "Bearer " + login.json()["access_token"]}))
    assert {uid % 2 for uid, _ in cuentas} == {0, 1}

    for (uid, acceso), (_, ajeno) in (cuentas, cuentas[::-1]):
        ruta = f"/usuarios/{uid}/bankroll"
        cabeceras = {**acceso, "Idempotency-Key": "aporte"}
        aporte = {"tipo": "aportacion", "monto": "25.00"}
        primera = cliente.post(ruta + "/movimientos", json=aporte, headers=cabeceras)
        repetida = cliente.post(ruta + "/movimientos", json=aporte, headers=cabeceras)
        assert primera.status_code == 201, primera.text
        assert repetida.status_code == 200, repetida.text
        assert primera.json() == repetida.json()
        assert cliente.post(ruta + "/movimientos", json={**aporte, "monto": "30.00"},
                            headers=cabeceras).status_code == 409

        retiro = {"tipo": "retiro", "monto": "10.00"}
        operacion = {**acceso, "Idempotency-Key": "retiro"}
        assert cliente.post(ruta + "/movimientos", json={**retiro, "monto": "126.00"},
                            headers=operacion).status_code == 409
        assert cliente.post(ruta + "/movimientos", json=retiro, headers=operacion).status_code == 201
        assert cliente.post(ruta + "/movimientos", json=retiro,
                            headers={**ajeno, "Idempotency-Key": "ajeno"}).status_code == 404

        limite = cliente.put(ruta + "/presupuesto", json={"limite": "50.00"}, headers=acceso)
        assert limite.status_code == 200, limite.text
        assert limite.json() == {"limite_centavos": 5000, "usado_centavos": 0}
        vista = cliente.get(ruta + "/movimientos", headers=acceso)
        assert vista.status_code == 200, vista.text
        assert vista.json()["bankroll"]["disponible"] == "115.00"
        assert vista.json()["ganancia_deportiva"] == "0.00"
        assert [fila["tipo"] for fila in vista.json()["movimientos"]] == [
            "retiro", "aportacion", "saldo_inicial"
        ]
        with conexion(uid) as db:
            fila = db.execute("SELECT nombre FROM fragmento_local").fetchone()
            assert fila["nombre"] == ("impar" if uid % 2 else "par")
            saldo = db.execute("SELECT saldo_disponible FROM consultar_bankroll(%s)", (uid,)).fetchone()
            assert saldo["saldo_disponible"] == 115
        sin_limite = cliente.put(ruta + "/presupuesto", json={"limite": None}, headers=acceso)
        assert sin_limite.status_code == 200, sin_limite.text
        assert sin_limite.json()["limite_centavos"] is None
