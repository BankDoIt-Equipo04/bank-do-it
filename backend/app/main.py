import os

from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .apuestas import router
from .cuentas import exigir_titular
from .cuentas import router as cuentas
from .globales import router as globales
from .movimientos import router as movimientos
from .recuerdos import router as recuerdos
from .seguridad import RegistroSeguridad, SeguridadHTTP

app = FastAPI(
    title="BANKDOIT API",
    version="0.1.0",
    description="Sistema de gestión de apuestas deportivas simuladas"
)
app.state.seguridad = RegistroSeguridad()
# CORS se registra después para envolver también las respuestas 429/503.
app.add_middleware(SeguridadHTTP)

# CORS (#105): la versión web publicada en GitHub Pages y, para desarrollo,
# cualquier puerto de localhost. Otros orígenes se agregan sin tocar el código
# con BANKDOIT_CORS_ORIGENES (lista separada por comas).
ORIGENES_WEB = [o.strip() for o in os.environ.get(
    "BANKDOIT_CORS_ORIGENES", "https://bankdoit-equipo04.github.io").split(",") if o.strip()]

app.add_middleware(
    CORSMiddleware,
    allow_origins=ORIGENES_WEB,
    allow_origin_regex=r"http://(localhost|127\.0\.0\.1)(:[0-9]+)?",
    allow_methods=["GET", "POST", "PUT"],
    allow_headers=["Content-Type", "Idempotency-Key", "Authorization"],
    expose_headers=["Retry-After"],
)


# Cabeceras de seguridad en todas las respuestas (#99, hallazgos de OWASP ZAP):
# el navegador no adivina el tipo de contenido y no entrega las respuestas a
# páginas de otro origen que las pidan sin CORS (la política solo aplica a esas
# peticiones). La app web usa CORS, así que no la afecta.
@app.middleware("http")
async def cabeceras_seguridad(request, call_next):
    respuesta = await call_next(request)
    respuesta.headers.setdefault("X-Content-Type-Options", "nosniff")
    respuesta.headers.setdefault("Cross-Origin-Resource-Policy", "same-origin")
    # Con HTTPS (#105) el navegador recuerda usar solo HTTPS con la API.
    if request.url.scheme == "https":
        respuesta.headers.setdefault("Strict-Transport-Security", "max-age=31536000")
    return respuesta


if os.environ.get("BANKDOIT_BACKEND") == "postgres":
    from .postgres import admin_pg, apuestas_pg, cuentas_pg, sesion

    app.include_router(globales, dependencies=[Depends(sesion)])
    app.include_router(admin_pg)
    app.include_router(cuentas_pg)
    app.include_router(apuestas_pg)
else:
    from .cuentas import sesion_actual

    app.include_router(globales, dependencies=[Depends(sesion_actual)])
    app.include_router(cuentas)
    app.include_router(movimientos, dependencies=[Depends(exigir_titular)])
    app.include_router(router, dependencies=[Depends(exigir_titular)])
    app.include_router(recuerdos, dependencies=[Depends(exigir_titular)])


@app.get("/health")
def verificar_estado():
    return {
        "estado": "activo",
        "proyecto": "BANKDOIT",
        "empresa": "ROL Studios"
    }
