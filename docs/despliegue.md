# Despliegue de BANKDOIT con Docker Compose

Guía del #89. Cada equipo levanta solo lo que le corresponde a su rol, reutilizando los archivos de composición del repositorio. Las contraseñas y llaves van en archivos `.env` que Git ignora; cada carpeta tiene su `.env.example`.

## Roles y archivos

| Rol | Equipo | Archivo de composición | Qué levanta |
| --- | --- | --- | --- |
| Nodo A | PC de escritorio de Luis | `database/distribuido/docker-compose.yml` (perfil `nodo-a`) | Primario impar, réplica par y el catálogo |
| Nodo B | Laptop de Luis | `database/distribuido/docker-compose.yml` (perfil `nodo-b`) | Primario par y réplica impar |
| Monitoreo (opcional) | Junto a los nodos | `database/distribuido/docker-compose.yml` (perfil `monitoreo`) | Exportadores, Prometheus y Grafana |
| Servicios | Equipo que atiende a la app | `backend/compose.yaml` | API FastAPI en modo PostgreSQL |
| Análisis | Equipo de análisis | `analytics/compose.yaml` y el perfil `analitica` de `backend/compose.yaml` | MongoDB y el proceso que publica los conteos globales |

Los nodos se comunican por Tailscale con TLS obligatorio. La API llega a los nodos por sus IP de Tailscale y valida sus certificados (`verify-full`).

## 1. Nodos de PostgreSQL

Detalle completo en [database/distribuido/README.md](../database/distribuido/README.md#despliegue-real-en-dos-equipos).

```powershell
cd database\distribuido
copy .env.example .env               # completar contraseñas, llaves, BIND_IP, RED_CIDR y API_ORIGEN_CIDR
.\generar_certificados.ps1           # solo una vez; ca.key se queda fuera de los nodos
docker compose --profile nodo-a up -d        # en la PC
docker compose --profile nodo-b up -d        # en la laptop
docker exec <contenedor> bash /scripts/20_acceso_api.sh   # en los 4 contenedores, primero los primarios
```

## 2. API (equipo de servicios)

La imagen se construye desde `backend/Dockerfile`:
- **Base:** `python:3.13-slim`, fijada por digest.
- **Usuario:** corre sin privilegios (uid 10001).
- **Salud:** tiene `HEALTHCHECK` sobre `/health`.

El compose agrega estas protecciones:
- sistema de archivos de solo lectura
- sin capacidades de Linux
- `no-new-privileges`
- publicación solo en `127.0.0.1`

```powershell
cd backend
copy .env.example .env               # DSN de los dos primarios, contraseña de bankdoit_api y MongoDB
docker compose up -d --build
curl http://127.0.0.1:8000/health
```

| Variable | Para qué | Ejemplo |
| --- | --- | --- |
| `BANKDOIT_PG_IMPAR_DSN` | Primario del fragmento impar | `host=nodo-a.bankdoit hostaddr=100.99.43.35 port=5441 dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=/certs/ca.crt` |
| `BANKDOIT_PG_PAR_DSN` | Primario del fragmento par | `host=nodo-b.bankdoit hostaddr=100.108.222.106 port=5451 ...` |
| `BANKDOIT_PG_PASSWORD` | Contraseña del rol `bankdoit_api` (obligatoria) | La de `BANKDOIT_API_PASSWORD` en el `.env` de los nodos |
| `MONGODB_URI` | MongoDB de análisis | `mongodb://host.docker.internal:27017` |
| `BANKDOIT_CA` | Ruta local de `ca.crt`; se monta en `/certs/ca.crt` | `../database/distribuido/certs/ca.crt` |
| `API_BIND`, `API_PUERTO` | Dónde se publica la API | `127.0.0.1`, `8000` |

`host=` es el nombre del certificado y `hostaddr=` la IP de Tailscale, porque los certificados no incluyen las IP de Tailscale. La IP de Tailscale del equipo de servicios debe estar en `API_ORIGEN_CIDR` de los dos nodos.

## 3. Análisis

```powershell
cd analytics
docker compose up -d                                # MongoDB solo en 127.0.0.1:27017
cd ..\backend
docker compose run --rm analitica                   # lee los dos primarios y publica el corte en MongoDB
```

`analitica` usa la misma imagen que la API. Termina al publicar, así que se puede programar (por ejemplo cada hora) con el Programador de tareas de Windows. Para los resúmenes del CSV sintético y la extracción seudonimizada siguen disponibles `analytics/procesar.py` y `analytics/extraer_postgres.py`.

## 4. Todo en una sola computadora

Para ensayar o presentar con la simulación de los dos nodos, `compose.local.yaml` une la API a las redes de Docker de los nodos y de MongoDB, y los encuentra por nombre:

```powershell
cd database\distribuido; .\levantar_y_probar.ps1; .\configurar_acceso_api.ps1
cd ..\..\analytics; docker compose up -d
cd ..\backend
docker compose -f compose.yaml -f compose.local.yaml up -d --build
docker compose -f compose.yaml -f compose.local.yaml run --rm analitica
```

## 5. Verificación

`backend/probar_despliegue.ps1` hace todo lo anterior sobre la simulación y comprueba:
1. que el contenedor quede `healthy` y responda `/health`
2. una **operación en PostgreSQL** (registro, inicio de sesión, apuesta y saldo, con la apuesta en el primario de su fragmento)
3. una **consulta a MongoDB** (el proceso analítico publica el corte y `/resultados/globales` lo devuelve)
4. que el contenedor no corra como root, tenga el sistema de archivos de solo lectura y no tenga capacidades

Resultado en [evidencia_despliegue.md](../database/distribuido/evidencia/evidencia_despliegue.md). La CI construye la imagen en cada cambio.
