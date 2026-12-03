# Evaluación de vulnerabilidades de BANKDOIT

Seguridad en Sistemas de Cómputo I, unidades I y V (#99). Responsable: Osvaldo Yair Serna Salazar. Complementa el [análisis de riesgos](analisis_riesgos.md).

## 1. Alcance

| Elemento | Incluido | Cómo |
| --- | --- | --- |
| Las cuatro instancias de PostgreSQL (simulación de dos nodos en la computadora de Osvaldo) | Sí | nmap en la red interna de Docker: todos los puertos TCP, versiones y TLS |
| API FastAPI en modo PostgreSQL, conectada a esa simulación | Sí | OWASP ZAP: escaneo pasivo y activo de todas las rutas del OpenAPI, con una sesión iniciada |
| Computadora de Osvaldo | Sí | nmap a sus IP de red local y de Tailscale, buscando los puertos del proyecto |
| Inicio de sesión de la API | Sí | 30 intentos fallidos seguidos para comprobar si hay bloqueo |
| Equipos de Luis (despliegue real) | No | Son equipos personales de otro integrante; el mismo script se puede correr apuntando a ellos con su autorización |
| Aplicación Flutter | No | Se evalúa a través de la API que consume |

**Reglas:** solo infraestructura propia y datos sintéticos, como piden los lineamientos. Herramientas en contenedores desechables: nmap 7.93 (paquete oficial de Debian sobre la imagen `postgres:16.4`) y OWASP ZAP (imagen oficial `ghcr.io/zaproxy/zaproxy:stable`). El escaneo se repite con [`probar_vulnerabilidades.ps1`](../../database/distribuido/probar_vulnerabilidades.ps1).

## 2. Hallazgos

| ID | Hallazgo | Herramienta | Severidad | Estado |
| --- | --- | --- | --- | --- |
| H1 | PostgreSQL aceptaba **TLS 1.2** con 30 cifrados sin secreto perfecto hacia adelante (`TLS_RSA_WITH_*`: si alguien obtiene la llave privada del servidor puede descifrar tráfico grabado) o en modo CBC | nmap `ssl-enum-ciphers` | Media | **Corregido** |
| H2 | La API no enviaba `X-Content-Type-Options: nosniff` (el navegador podía interpretar una respuesta con otro tipo de contenido) | OWASP ZAP (10021) | Baja | **Corregido** |
| H3 | La API no enviaba `Cross-Origin-Resource-Policy` (otro sitio podía incrustar sus respuestas) | OWASP ZAP (90004) | Baja | **Corregido** |
| H4 | **El inicio de sesión no tenía límite de intentos:** en el ensayo original, 30 contraseñas incorrectas seguidas respondieron 401 | Prueba manual | Media | Corregido en código por #97; verificar en el despliegue real ([guía](accesos.md)) |
| H5 | `/resultados/globales` responde **503** cuando MongoDB no está disponible | OWASP ZAP (100000) | Informativa | Aceptado: es el comportamiento esperado, sin detalles internos |
| H6 | La máquina virtual de Docker Desktop (`172.29.0.1`) expone `rpcbind` (111) dentro de la red de Docker | nmap | Informativa | Fuera del alcance: es parte de Docker Desktop y solo la ven los contenedores |
| H7 | El administrador y el replicador podían conectarse **sin TLS** | Captura con tcpdump y Wireshark (#77) | Alta | Corregido en #77 |
| H8 | El respaldo físico fallaba después de configurar el acceso de la API (archivo con dueño `root`) | Prueba de firmas (#76) | Media (disponibilidad) | Corregido en #76 |

**Sin hallazgos** en:
- **Inyección SQL**, inyección de comandos, XSS, XXE, inclusión de archivos, SSTI y las demás 118 reglas activas y pasivas de ZAP: ninguna falla. La API rechazó con 422 las entradas manipuladas, sin un solo error 500 ni traza de error en sus registros.
- **Autorización:** con la sesión de un usuario normal, las rutas de administración responden 403, y las de otro usuario no exponen datos.
- **Superficie de red:** cada instancia expone solo el puerto 5432 en la red interna, y ninguno de los 15 puertos del proyecto (PostgreSQL, API, MongoDB, Prometheus, Grafana y el exportador) está abierto en las IP de red local ni de Tailscale de la computadora. Todos los servicios se publican solo en `127.0.0.1`.
- **Certificados:** RSA de 2048 bits firmados por la CA del proyecto, con validez de un año.

## 3. Correcciones

| Hallazgo | Corrección | Archivos |
| --- | --- | --- |
| H1 | `ssl_min_protocol_version=TLSv1.3` en los primarios y en las réplicas. Todos los clientes (API con psycopg, réplicas, suscripción y exportador) ya negociaban TLS 1.3, así que nada deja de funcionar | `docker-compose.yml`, `init/replica.sh`, `probar_seguridad.ps1` |
| H2, H3 | Middleware que agrega `X-Content-Type-Options: nosniff` y `Cross-Origin-Resource-Policy: same-origin` a todas las respuestas. Esta política solo aplica a peticiones sin CORS; la app web usa CORS, así que no la afecta. Pruebas nuevas en `test_main.py` | `backend/app/main.py`, `backend/tests/test_main.py` |
| H4 | Límite persistente por alias y origen, 429 con Retry-After y bitácora sin secretos | `backend/app/seguridad.py`, pruebas unitarias y de integración de #97; [aplicación](accesos.md) |

**En el despliegue real:** las correcciones H1 requieren recrear los contenedores con `docker compose --profile nodo-a up -d` (o `nodo-b`) en cada equipo; los datos se conservan.

## 4. Verificación posterior

Después de las correcciones se levantó la simulación desde cero y se repitió todo el escaneo. Resultado en [evidencia_vulnerabilidades.md](../../database/distribuido/evidencia/evidencia_vulnerabilidades.md):

| Hallazgo | Antes | Después |
| --- | --- | --- |
| H1 | TLS 1.2 y 1.3; 30 cifrados `TLS_RSA` o CBC | Solo TLS 1.3 (3 cifrados AEAD, calificación A); 0 cifrados débiles |
| H2, H3 | 3 alertas de cabeceras faltantes en ZAP | 0 alertas de cabeceras (`nosniff` y `same-origin` presentes) |
| Fallas de ZAP | 0 FAIL, 118 reglas aprobadas | 0 FAIL, 120 reglas aprobadas; solo queda el 503 informativo de H5 |
| H4 | 30 intentos → 401×30 | Sin cambio en el ensayo original de #99. La remediación posterior #97 se verifica con las pruebas y el procedimiento de [accesos.md](accesos.md). |

Además pasaron, con la configuración nueva, el despliegue completo, las 41 comprobaciones de conexión de la API y la prueba de seguridad (`probar_seguridad.ps1`), que ahora exige TLS 1.3 en las cuatro instancias.

## 5. Cómo repetirlo

```powershell
cd database\distribuido
.\probar_vulnerabilidades.ps1                  # nmap + ZAP + fuerza bruta; deja la evidencia
.\probar_vulnerabilidades.ps1 -SinZap          # solo red y TLS (unos 2 minutos)
```

Los reportes completos (nmap en texto y ZAP en HTML, JSON y Markdown) quedan en `database\distribuido\escaneo\resultados\`, fuera del repositorio.
