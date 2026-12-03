# Protección de accesos y bitácora (#97)

Responsable: Luis Fernando Barragán Medina. Código y pruebas asistidos por Codex.
Atiende R1 (fuerza bruta), R13 (saturación) y el hallazgo H4 de la evaluación de vulnerabilidades.

## Comportamiento

| Control | Límite | Alcance |
| --- | --- | --- |
| Login por alias | 10 intentos en 10 minutos | Compartido entre todos los orígenes; ignora diferencias de mayúsculas |
| Autenticación por origen | 30 peticiones en 10 minutos | Total de POST a login, registro, recuperar y renovar código |
| Peticiones generales por origen | 120 en 1 minuto | Todas excepto preflight OPTIONS y GET /health |

Son ventanas que comienzan con el primer intento. Se cuentan también los intentos exitosos para que una cuenta válida no permita reiniciar el cupo de un atacante. El intento 11 de un alias recibe **429** antes de consultar PostgreSQL o derivar la contraseña. La respuesta incluye `Retry-After` en segundos y `Cache-Control: no-store`; la web puede leer ese encabezado mediante CORS. Los intentos rechazados no prolongan la ventana. Una vez vencida, se permite volver a intentar.

El límite por alias es común aunque cambie la IP. El límite por origen reduce los intentos contra muchos alias distintos y el costo de registro/recuperación. El mensaje de login sigue siendo genérico, también para cuentas inexistentes. Un tercero puede provocar un bloqueo temporal de un alias conocido; esta limitación del bloqueo por cuenta se acota a diez minutos, sin extensión por rechazos. No sustituye protección de red contra ataques distribuidos.

## Almacenamiento y consulta

`app/seguridad.py` utiliza un SQLite **local de la API**, separado de los datos de negocio. Las cuentas, sesiones, apuestas y saldos siguen en el backend seleccionado. Esta decisión permite aplicar el mismo control a SQLite y PostgreSQL sin añadir un servicio ni migrar los nodos.

`BEGIN IMMEDIATE` reserva los cupos de manera atómica entre threads y workers que comparten el archivo. Los contadores sobreviven a reinicios. El alcance es una instalación de API en un equipo: para varias instancias en equipos distintos se requiere un almacén central; no montar este archivo por NFS ni copiarlo entre servidores activos.

- Ejecución local: `backend/.bankdoit-seguridad/eventos.sqlite3` (ignorado por Git).
- Docker: `/app/seguridad/eventos.sqlite3`, volumen `seguridad-api`, directorio del usuario sin privilegios de la imagen y permisos 700.
- Opcional sin Docker: `BANKDOIT_SEGURIDAD_DB` permite elegir una ruta persistente con escritura para el usuario de la API. En Windows, limitar la ACL de esa carpeta a ese usuario y a los administradores.

Se conservan hasta **10,000 eventos y 30 días**, aplicando la limpieza al escribir el siguiente evento. Los contadores vencidos se eliminan al consumir un cupo y se admiten como máximo 20,000 claves activas; al alcanzar el máximo se responde 429 temporalmente. SQLite reutiliza las páginas liberadas.

La bitácora incluye fecha Unix UTC, tipo de evento, huellas SHA-256 del origen y del alias (cuando el login ya validó su formato), método, plantilla de ruta y estado HTTP. Registra autenticaciones exitosas/fallidas, accesos denegados (401/403 y rechazos de titularidad 404) y bloqueos 429. No registra contraseñas, tokens, códigos de recuperación, cuerpos, query strings ni URLs completas. Las huellas sirven para correlacionar eventos; **no equivalen a anonimización irreversible**.

Desde `backend`, consultar sin exponer un endpoint nuevo:

```powershell
python -m app.seguridad --ultimos 20
# Si la API corre con Docker:
docker compose exec api python -m app.seguridad --ultimos 20
```

Si falla el almacén de límites, las peticiones protegidas reciben 503: no se desactiva silenciosamente la protección. Si falla la escritura de auditoría después de confirmar una operación, se conserva su respuesta y se emite un evento sin secretos en el log del servidor; no se devuelve un error que provoque repetir la operación. `/health` sigue siendo una comprobación básica del proceso, no de la escritura del almacén.

## Tailscale y dirección de origen

La aplicación usa `request.client.host`; **no confía directamente en `X-Forwarded-For`**. Uvicorn solo debe aceptar encabezados reenviados desde la dirección exacta del proxy controlado por el equipo.

- Tailscale Serve/Funnel y Uvicorn en el mismo Windows: la conexión normalmente llega desde `127.0.0.1`, valor confiable predeterminado de Uvicorn. Para otra dirección, establecer `FORWARDED_ALLOW_IPS` antes de iniciar Python.
- Tailscale en el anfitrión y API en Docker: la conexión puede llegar desde la puerta de enlace de Docker. Configurar **esa IP exacta observada** como `BANKDOIT_PROXY_CONFIABLES` en `backend/.env`; Compose la pasa como `FORWARDED_ALLOW_IPS`.
- No usar `*`, subredes de clientes ni direcciones tomadas del encabezado recibido. Mantener la publicación HTTP de Docker en `127.0.0.1` como ya hace el compose.
- Si el proxy no se reconoce, todos sus clientes comparten el cupo de su dirección. Antes de la evaluación, probar desde dos redes distintas y comprobar que los eventos tienen huellas de origen distintas. Si Funnel no entrega direcciones diferenciadas, conservar el límite por alias y ajustar la topología del proxy antes de atribuir un origen a cada visitante.

## Aplicación y verificación

En el equipo de la API, después de incorporar el PR, actualizar el código y reconstruir **solo el servicio API** desde `backend`:

```powershell
docker compose up -d --build api
docker compose logs --tail 40 api
```

Si se utiliza `compose.local.yaml` o `compose.https.yaml`, conservar los mismos `-f` del despliegue actual. Si se inicia con `python iniciar_postgres.py`, reiniciar ese proceso con el código actualizado. **No se requiere cambiar el esquema de PostgreSQL ni borrar volúmenes**; no usar `down -v`.

Pruebas desde `backend`:

```powershell
python -m pytest -q
python -m ruff check app tests
python -m bandit -q -r app
```

`tests/test_seguridad.py` prueba bloqueo y vencimiento, variantes de alias, origen con encabezado falso, CORS, healthcheck, persistencia, concurrencia, retención, falta de almacenamiento y ausencia de secretos. El caso unitario de PostgreSQL sustituye la conexión para comprobar que el intento bloqueado no llega a ella.

`tests/test_postgres_integracion.py` añade la verificación **contra PostgreSQL real**: registro y login, consulta del propio saldo, rechazo de otra cuenta y de administración, bloqueo, persistencia y nuevo login tras vencer la ventana. Se ejecuta en el job distribuido de GitHub Actions con los dos fragmentos y TLS; no se debe confundir con la prueba unitaria que sustituye la conexión.

Para confirmar el despliegue, usar un alias sintético nuevo y enviar 11 contraseñas incorrectas: deben observarse 10 respuestas 401 y una 429, con `Retry-After`. Consultar la bitácora y verificar también un login válido. Evitar usar la cuenta de un compañero para este ensayo. El script de vulnerabilidades ejecuta 30 intentos; ahora debe detectar bloqueo. Los escaneos activos pueden recibir 429 y requieren controlar su tasa para no confundir esos rechazos con cobertura completa del escáner.

La prueba de desbloqueo automatizada adelanta un reloj controlado; el despliegue real debe respetar los segundos de `Retry-After`. La integración del código y la validación en el equipo que publica la API son pasos distintos.
