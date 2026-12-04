from datetime import UTC, datetime
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient
from pymongo.errors import PyMongoError

from app import globales
from app.cuentas import sesion_actual
from app.main import app


@pytest.fixture
def cliente_globales(monkeypatch):
    mongo = MagicMock()
    resumenes = mongo.__enter__.return_value.bankdoit_analytics.resumenes
    monkeypatch.setattr(globales, "MongoClient", lambda *args, **kwargs: mongo)
    monkeypatch.setitem(app.dependency_overrides, sesion_actual, lambda: None)
    return TestClient(app), resumenes.find_one


@pytest.mark.parametrize("fuente", ["postgresql", "csv"])
def test_globales_devuelve_el_corte_disponible(cliente_globales, fuente):
    cliente, buscar = cliente_globales
    corte = {
        "corte_utc": datetime(2026, 12, 4, tzinfo=UTC),
        "auditoria": {"validas": 3},
        "por_deporte": [{"deporte": "Fútbol", "apuestas": 3}],
        "por_partido": [{"partido_id": 101, "apuestas": 3}],
    }
    buscar.side_effect = [corte] if fuente == "postgresql" else [None, corte]

    respuesta = cliente.get("/resultados/globales")

    assert respuesta.status_code == 200
    datos = respuesta.json()
    assert datos["fuente"] == fuente
    assert datos["total_apuestas"] == 3
    assert datos["por_deporte"] == corte["por_deporte"]
    assert datos["por_partido"] == corte["por_partido"]


def test_globales_sin_cortes_devuelve_conteos_vacios(cliente_globales):
    cliente, buscar = cliente_globales
    buscar.return_value = None

    respuesta = cliente.get("/resultados/globales")

    assert respuesta.status_code == 200
    assert respuesta.json() == {
        "fuente": None,
        "corte_utc": None,
        "total_apuestas": 0,
        "por_deporte": [],
        "por_partido": [],
    }


def test_globales_responde_503_si_mongo_no_esta_disponible(cliente_globales):
    cliente, buscar = cliente_globales
    buscar.side_effect = PyMongoError("sin conexión")

    respuesta = cliente.get("/resultados/globales")

    assert respuesta.status_code == 503
    assert respuesta.json()["detail"] == "MongoDB no está disponible."