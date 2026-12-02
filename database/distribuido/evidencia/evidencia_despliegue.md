# Evidencia: despliegue de la API y los servicios con Docker Compose (#89)

Generado por `backend/probar_despliegue.ps1` el 2026-12-02 11:12. API y proceso analítico con `backend/compose.yaml` + `compose.local.yaml`, nodos de PostgreSQL de la simulación (proyecto `bankdoit-ensayo`) y MongoDB de `analytics/compose.yaml`. Guía por rol: [docs/despliegue.md](../../../docs/despliegue.md).

Imagen `bankdoit-api:local`: 109 MB, base `python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7`.

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Arranque | El contenedor de la API queda healthy (HEALTHCHECK de la imagen) | healthy | ✔ |
| Arranque | GET /health desde el equipo anfitrión | activo · BANKDOIT | ✔ |
| PostgreSQL | Registro de una cuenta (directorio en el primario impar) | usuario 1008 | ✔ |
| PostgreSQL | Inicio de sesión | token de 43 caracteres | ✔ |
| PostgreSQL | Registrar una apuesta | apuesta 6 en el partido 42 | ✔ |
| PostgreSQL | El saldo refleja la apuesta | disponible 475.00 · en juego 25.00 | ✔ |
| PostgreSQL | La apuesta está en el primario de su fragmento (nodo-b-primario-par) | 1 fila | ✔ |
| MongoDB | El proceso analítico (mismo contenedor) publica el corte | Impar: 6 / Par: 3 / Total: 9 | ✔ |
| MongoDB | El corte "postgresql" está en bankdoit_analytics.resumenes | 9 apuestas | ✔ |
| MongoDB | GET /resultados/globales lee ese corte desde MongoDB | fuente postgresql · 9 apuestas · 2 deportes | ✔ |
| Contenedor | La API no corre como root | uid 10001 | ✔ |
| Contenedor | Sistema de archivos de solo lectura | touch: cannot touch '/app/prueba': Read-only file system | ✔ |
| Contenedor | Sin capacidades de Linux ni escalada de privilegios | [ALL] [no-new-privileges:true] | ✔ |
| Contenedor | La API se publica solo en 127.0.0.1 | 127.0.0.1:8100 | ✔ |
