# BANKDOIT · imagen de la API (#89)
# Misma imagen para la API y para el proceso que publica los conteos
# globales en MongoDB (publicar_globales.py). Corre como usuario sin
# privilegios y en modo PostgreSQL (los dos fragmentos).
# Base fijada por digest para que cada construcción use la misma capa.
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    BANKDOIT_BACKEND=postgres

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY app ./app
COPY iniciar_postgres.py publicar_globales.py ./

RUN useradd --system --uid 10001 --no-create-home bankdoit
RUN mkdir /app/seguridad && chown bankdoit /app/seguridad && chmod 700 /app/seguridad
ENV BANKDOIT_SEGURIDAD_DB=/app/seguridad/eventos.sqlite3
RUN mkdir -m 700 /app/recuerdos && chown bankdoit /app/recuerdos
ENV BANKDOIT_RECUERDOS_DIR=/app/recuerdos
USER bankdoit

EXPOSE 8000
HEALTHCHECK --interval=15s --timeout=3s --start-period=15s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=2)"]
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
