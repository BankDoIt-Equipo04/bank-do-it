import pytest

from app.main import app
from app.seguridad import RegistroSeguridad


@pytest.fixture(autouse=True)
def seguridad_aislada(tmp_path):
    # Aislar el almacenamiento, sin desactivar las protecciones en las pruebas.
    anterior = app.state.seguridad
    app.state.seguridad = RegistroSeguridad(tmp_path / "seguridad.sqlite3")
    try:
        yield
    finally:
        app.state.seguridad = anterior
