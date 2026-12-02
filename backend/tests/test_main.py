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


def test_hsts_solo_con_https():
    # HTTPS de la API (#105): el navegador recuerda usar solo HTTPS.
    seguro = TestClient(app, base_url="https://testserver")
    assert seguro.get("/health").headers["Strict-Transport-Security"] == "max-age=31536000"
    assert "Strict-Transport-Security" not in client.get("/health").headers


def preflight(origen, metodo="POST"):
    return client.options("/auth/login", headers={
        "Origin": origen, "Access-Control-Request-Method": metodo,
        "Access-Control-Request-Headers": "content-type,authorization"})


def test_cors_permite_la_web_publicada():
    # #105: la versión web de GitHub Pages puede llamar a la API.
    response = preflight("https://bankdoit-equipo04.github.io")
    assert response.status_code == 200
    assert response.headers["access-control-allow-origin"] == "https://bankdoit-equipo04.github.io"


def test_cors_rechaza_otros_origenes():
    for origen in ("https://otro-sitio.example", "https://bankdoit-equipo04.github.io.evil.example",
                   "http://bankdoit-equipo04.github.io"):
        response = preflight(origen)
        assert "access-control-allow-origin" not in response.headers, origen


def test_cors_sigue_permitiendo_la_app_web():
    response = client.options("/health", headers={"Origin": "http://localhost:5173",
                                                  "Access-Control-Request-Method": "GET"})
    assert response.headers["access-control-allow-origin"] == "http://localhost:5173"