from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_health():
    response = client.get("/health")

    assert response.status_code == 200
    assert response.json()["estado"] == "activo"
    assert response.json()["proyecto"] == "BANKDOIT"


def test_cabeceras_de_seguridad():
    # Hallazgos de OWASP ZAP corregidos en el #99.
    for ruta in ("/health", "/no-existe"):
        response = client.get(ruta)
        assert response.headers["X-Content-Type-Options"] == "nosniff"
        assert response.headers["Cross-Origin-Resource-Policy"] == "same-origin"


def test_cors_sigue_permitiendo_la_app_web():
    response = client.options("/health", headers={"Origin": "http://localhost:5173",
                                                  "Access-Control-Request-Method": "GET"})
    assert response.headers["access-control-allow-origin"] == "http://localhost:5173"