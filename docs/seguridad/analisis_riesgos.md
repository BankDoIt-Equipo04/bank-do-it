# Análisis de riesgos de BANKDOIT (tríada CIA)

Seguridad en Sistemas de Cómputo I, unidad I (#78). Responsable: Osvaldo Yair Serna Salazar. Revisión: equipo ROL Studios.

Este documento identifica los **activos** del sistema, sus **puntos de vulnerabilidad**, las **amenazas** que los afectan y los **esquemas de defensa** que ya están implementados o que faltan. Usa la tríada **confidencialidad (C), integridad (I) y disponibilidad (D)** e incluye a la **inteligencia artificial como factor de riesgo**. Cada defensa marcada como implementada tiene una prueba reproducible en el repositorio.

## 1. Alcance y contexto

BANKDOIT registra apuestas deportivas **simuladas** (no mueve dinero real) y lleva el bankroll de cada usuario. Los datos son sintéticos o de prueba.

| Componente | Dónde corre | Tecnología |
| --- | --- | --- |
| Nodo A: primario impar y réplica par | PC de escritorio de Luis | PostgreSQL 16 en Docker |
| Nodo B: primario par y réplica impar | Laptop de Luis | PostgreSQL 16 en Docker |
| Red entre nodos | Internet, con túnel | Tailscale (WireGuard) |
| API | Equipo de servicios, `127.0.0.1:8000` | FastAPI + psycopg |
| Aplicación | Android, web y escritorio | Flutter |
| Análisis | Equipo de análisis, `127.0.0.1` | MongoDB 7 + pandas |
| Monitoreo | Junto a los nodos | postgres_exporter, Prometheus, Grafana |
| Código y CI | GitHub | GitHub Actions |

Postura CAP acordada: **consistencia sobre disponibilidad (CP)**. Si un primario pierde su réplica síncrona, las escrituras esperan en lugar de confirmarse sin copia.

## 2. Activos

| ID | Activo | Qué contiene | C | I | D |
| --- | --- | --- | --- | --- | --- |
| A1 | Datos de negocio | Bankroll, apuestas y movimientos en los dos fragmentos | Media | **Alta** | **Alta** |
| A2 | Credenciales de usuarios | Sal y clave derivada (PBKDF2) en el directorio de cuentas; sesiones (solo la huella SHA-256 del token) | **Alta** | Alta | Media |
| A3 | Secretos de infraestructura | Contraseñas de los roles en `.env`, llave de cifrado en reposo, llave de seudonimización, llave privada de la CA y llave de firma de respaldos | **Alta** | Alta | Media |
| A4 | Respaldos | Dumps lógicos, respaldos físicos y WAL archivado | **Alta** | **Alta** | **Alta** |
| A5 | Datos de análisis | Resúmenes en MongoDB con usuarios seudonimizados | Baja | Media | Baja |
| A6 | API | Autenticación, autorización y reglas de negocio | Alta | **Alta** | **Alta** |
| A7 | Aplicación y datos locales | Token en memoria, borradores en SQLite y fotos del dispositivo | Media | Media | Media |
| A8 | Nodos y red | Los dos equipos de Luis y el túnel de Tailscale | Media | Alta | **Alta** |
| A9 | Repositorio y CI | Código, scripts de despliegue y workflows | Media | **Alta** | Media |
| A10 | Monitoreo | Métricas de estado, réplicas y tamaño | Baja | Media | Media |

## 3. Escala de riesgo

**Probabilidad:** 1 baja (requiere acceso privilegiado o muy improbable), 2 media (posible con conocimientos básicos), 3 alta (ocurre fácilmente o ya ocurrió).
**Impacto:** 1 bajo (molestia, sin pérdida de datos), 2 medio (afecta a usuarios o a un nodo, recuperable), 3 alto (pérdida o exposición de datos, o sistema caído).
**Nivel = probabilidad × impacto:** 1–2 bajo · 3–4 medio · 6–9 **alto**.

## 4. Matriz de riesgos

"Inherente" es el riesgo sin defensas; "residual" es el que queda con las defensas implementadas hoy.

| ID | Amenaza | Vulnerabilidad | Activos | CIA | Inherente (P×I) | Defensas implementadas | Residual |
| --- | --- | --- | --- | --- | --- | --- | --- |
| R1 | Adivinar contraseñas en el inicio de sesión | Login expuesto, sin límite de intentos | A2 | C | 3×3 = **9** | PBKDF2-SHA256 de 600 mil iteraciones con sal única; comparación en tiempo constante; mensaje genérico "Alias o contraseña incorrectos" | 2×3 = **6 alto** |
| R2 | Robo de la base o de un respaldo para atacar contraseñas fuera de línea | Las claves derivadas viven en la base y en los respaldos | A2, A4 | C | 2×3 = **6** | Clave derivada cifrada con AES-256 (`pgcrypto`) y la llave fuera de la base; los respaldos no la contienen | 1×3 = 3 medio |
| R3 | Espiar o modificar el tráfico de red (sniffing, intermediario) | Nodos en dos equipos comunicados por internet | A1, A2, A3 | C, I | 3×3 = **9** | TLS obligatorio en todas las conexiones por red (`hostssl`); la API usa `verify-full` y las réplicas `verify-ca`; túnel de Tailscale. Captura con Wireshark sin datos en claro | 1×3 = 3 medio |
| R4 | Conexión no autorizada a PostgreSQL | Puertos 5441–5452 abiertos en los equipos | A1, A3 | C, I | 2×3 = **6** | `pg_hba.conf` por subred y rol, sin reglas abiertas ni `trust` por red; roles con privilegio mínimo (`bankdoit_api` solo ejecuta funciones); contraseñas SCRAM | 2×2 = 4 medio |
| R5 | Inyección SQL o NoSQL desde la API | Entradas del usuario llegan a la base | A1, A6 | C, I | 2×3 = **6** | Consultas parametrizadas (psycopg); funciones `SECURITY DEFINER` con `search_path` fijo; validación con Pydantic; Bandit en cada push | 1×3 = 3 medio |
| R6 | Ver o modificar datos de otro usuario (IDOR) | Las rutas incluyen el `usuario_id` | A1, A6 | C, I | 3×3 = **9** | `exigir_titular` compara el usuario de la ruta con el de la sesión y responde 404; rol de administrador validado en la base (`exigir_administrador`) | 1×3 = 3 medio |
| R7 | Alterar saldos o duplicar apuestas | Reintentos de la app, errores de la API o acceso directo a tablas | A1 | I | 2×3 = **6** | El saldo solo cambia por movimientos; los movimientos son inmutables; restricciones CHECK; clave de operación idempotente; conciliación diaria y alerta de descuadres en Grafana | 1×2 = 2 bajo |
| R8 | Caída de un nodo o partición de red | Dos equipos personales y conexión doméstica | A1, A8 | D | 3×3 = **9** | Replicación síncrona con réplica en el otro equipo; promoción controlada; probado en los equipos reales (31 de 31) | 2×2 = 4 medio |
| R9 | Pérdida de datos por error humano o ransomware | Un `DELETE` equivocado o cifrado malicioso del disco | A1, A4 | I, D | 2×3 = **6** | Respaldos lógicos y físicos diarios con retención; recuperación a un punto en el tiempo (PITR) probada | 2×3 = **6 alto** (los respaldos están en el mismo equipo) |
| R10 | Alterar o sustituir un respaldo | Respaldos copiados entre equipos o a almacenamiento externo | A4 | I | 2×3 = **6** | Firma Ed25519 de cada respaldo y verificación antes de restaurar; detecta un solo byte cambiado | 1×3 = 3 medio |
| R11 | Fuga de secretos | `.env`, llaves y certificados en las computadoras del equipo | A3 | C | 3×3 = **9** | `.env`, `certs/`, `firmas/` y `respaldos/` ignorados por Git; prueba que busca secretos en el repositorio; rotación de contraseñas sin detener el servicio | 3×2 = **6 alto** (ver §6) |
| R12 | Reidentificar personas en el análisis | Los resúmenes salen de la base a MongoDB | A5 | C | 2×2 = 4 | Seudonimización HMAC-SHA256 con llave fuera de la base; sin alias, fotos ni saldos; rol `bankdoit_analitica` de solo lectura | 1×1 = 1 bajo |
| R13 | Saturar la API (DoS) | Subidas de fotos y peticiones sin límite | A6 | D | 2×2 = 4 | Fotos de máximo 10 MB y solo JPEG, PNG o WEBP; la API escucha solo en `127.0.0.1` | 2×2 = 4 medio |
| R14 | Compromiso de un equipo de nodo (malware, acceso físico) | Equipos personales con Windows | A3, A4, A8 | C, I, D | 2×3 = **6** | Llave privada de la CA fuera de los nodos; la llave de firma solo la lee su usuario | 2×3 = **6 alto** |
| R15 | Acceso a MongoDB sin contraseña | MongoDB sin autenticación | A5 | C, I | 2×2 = 4 | Publicado solo en `127.0.0.1`; datos seudonimizados | 1×2 = 2 bajo |
| R16 | Dispositivo móvil perdido o robado | Datos locales en el teléfono | A7 | C | 2×2 = 4 | El token de sesión solo vive en memoria y vence en 24 h; los borradores no guardan credenciales | 2×1 = 2 bajo |
| R17 | Cambios maliciosos o rotos en el código | Varios integrantes y código asistido por IA | A9 | I | 2×3 = **6** | Pull requests a `main`; CI con pruebas, Ruff, Bandit, pip-audit, cobertura mínima del 60 % y pruebas del esquema y de los dos fragmentos | 1×2 = 2 bajo |

**Hallazgos reales durante las pruebas** (ya corregidos):
- La captura de tráfico (#77) mostró que el administrador y el replicador podían conectarse **sin TLS**. Ahora todas las conexiones por red exigen TLS.
- La prueba de firmas (#76) mostró que el **respaldo físico fallaba** después de configurar el acceso de la API, por un archivo con dueño `root`. Se corrigió en `20_acceso_api.sh`.
- En el despliegue real, Docker Desktop cambia la IP de origen de las conexiones por la de su red interna (`172.28.0.1`). Por eso **el filtro por IP de `pg_hba.conf` casi no restringe en Windows**: lo que protege es Tailscale, TLS y la contraseña. Esto queda como riesgo residual de R4.

## 5. La inteligencia artificial como factor de riesgo

El equipo usa ChatGPT y Claude como apoyo. Riesgos identificados:

| ID | Riesgo | CIA | Nivel | Defensa |
| --- | --- | --- | --- | --- |
| IA1 | **Paquetes inexistentes o maliciosos** sugeridos por la IA: un nombre inventado que un atacante registra en PyPI (*slopsquatting*) | I, C | Alto | `pip-audit --strict` en CI: falla si un paquete no existe en PyPI o tiene vulnerabilidades conocidas (#75); versiones fijadas en `requirements.txt` |
| IA2 | **Código inseguro** generado por la IA: inyección SQL, validaciones faltantes o permisos excesivos | C, I | Alto | Revisión humana en cada pull request; Bandit y Ruff en CI; pruebas automáticas; la base valida reglas de negocio con triggers y CHECK aunque la API falle |
| IA3 | **Compartir secretos o datos personales con la IA** (contraseñas, llaves, certificados), prohibido por los lineamientos | C | Alto | Regla del equipo: solo datos sintéticos y nunca contraseñas ni llaves; las credenciales se rotan antes de cada entrega (§6) |
| IA4 | **Confianza excesiva**: aceptar una respuesta sin comprobarla (versiones, comandos o configuraciones incorrectas) | I, D | Medio | Cada aporte se verifica con una prueba o con documentación oficial y queda registrado en la bitácora de IA |
| IA5 | **Instrucciones ocultas** en contenido que la IA lee (páginas, archivos, issues) que la llevan a ejecutar acciones no pedidas | I, C | Medio | El equipo revisa los comandos antes de ejecutarlos; los permisos de la IA sobre el equipo se aprueban acción por acción; los push y los PR los hace una persona |

## 6. Riesgos residuales altos y plan

| Riesgo | Acción pendiente | Issue o responsable |
| --- | --- | --- |
| R1 Fuerza bruta en el login | Límite de intentos por alias e IP y bloqueo temporal; registrar los intentos fallidos | Luis (API) |
| R9 Respaldos en el mismo equipo | Copia diaria de `respaldos\` al otro nodo o a almacenamiento externo cifrado | Osvaldo / Luis |
| R11 Secretos que circulan entre los integrantes y sus equipos | Antes de la entrega final: rotar las contraseñas de los roles con `rotar_contrasenas.ps1`, regenerar la llave de firma y la llave de seudonimización, y compartirlas solo en persona o por un gestor de contraseñas | Equipo |
| R14 Compromiso de un nodo | Hardening de los servidores y detector de intrusos; BitLocker en los dos equipos | Pendiente (seguridad, punto 6) |
| R3 / R4 Canal app → API | HTTPS en la API con certificados de la misma CA y que la app use `https://` | Luis y Raúl |
| R4 Puertos expuestos | Aplicar la regla del Firewall de Windows limitada a la subred de Tailscale (`100.64.0.0/10`) | Luis (en sus equipos) |
| R13 Saturación de la API | Límite de peticiones por cliente | Luis (API) |
| Todos | Bitácoras de accesos (`log_connections` en PostgreSQL y registro de la API) y escaneo con nmap y OWASP ZAP para confirmar que no quedan puertos ni rutas expuestas | Pendiente (seguridad, puntos 4 y 7) |

## 7. Esquemas de defensa por capa (defensa en profundidad)

| Capa | Controles |
| --- | --- |
| Red | Tailscale (WireGuard) entre los nodos; `pg_hba.conf` por subred y rol; servicios auxiliares (API, MongoDB, Prometheus, Grafana) solo en `127.0.0.1`; firewall documentado |
| Transporte | TLS 1.3 obligatorio en PostgreSQL; la API valida el certificado y el nombre del servidor (`verify-full`); las réplicas y la suscripción validan la CA (`verify-ca`) |
| Aplicación | Tokens aleatorios de 256 bits guardados solo como huella; sesiones de 24 h; autorización por titular y por rol; validación de entradas con Pydantic; límites de tamaño y tipo en las fotos |
| Datos | Roles con privilegio mínimo; funciones `SECURITY DEFINER`; triggers que protegen saldos y movimientos; cifrado AES-256 de la clave derivada; seudonimización para el análisis |
| Operación | Respaldos con PITR y firma Ed25519; replicación síncrona con promoción probada; monitoreo con alertas; mantenimiento diario con conciliación; CI con pruebas y análisis de seguridad |

## 8. Evidencias

| Control | Evidencia |
| --- | --- |
| Cifrado en reposo, rotación de contraseñas y reglas de acceso | [evidencia_seguridad.md](../../database/distribuido/evidencia/evidencia_seguridad.md) |
| TLS en todo el tráfico (captura con Wireshark) | [evidencia_trafico.md](../../database/distribuido/evidencia/evidencia_trafico.md) |
| Firma digital de los respaldos | [evidencia_firmas.md](../../database/distribuido/evidencia/evidencia_firmas.md) |
| Respaldos y recuperación a un punto en el tiempo | [evidencia_respaldos.md](../../database/distribuido/evidencia/evidencia_respaldos.md) |
| Caída de nodo y partición en los equipos reales | [evidencia_dos_equipos.md](../../database/distribuido/evidencia/evidencia_dos_equipos.md) |
| Permisos de la API y conexión con TLS | [evidencia_conexion_api.md](../../database/distribuido/evidencia/evidencia_conexion_api.md) |
| Seudonimización para el análisis | [evidencia_analitica.md](../../database/distribuido/evidencia/evidencia_analitica.md) |
| Monitoreo y alertas | [evidencia_monitoreo.md](../../database/distribuido/evidencia/evidencia_monitoreo.md) |
| Revisión de dependencias en CI | [backend.yml](../../.github/workflows/backend.yml) |

Este análisis se actualiza cuando se implementa una acción del §6 o cuando una prueba encuentra un riesgo nuevo.

## Actualización de R1 y R13: protección de accesos (#97)

Se implementan límites persistentes por alias y origen y una bitácora de autenticaciones,
denegaciones y bloqueos. Los límites, su justificación, la retención, las pruebas y los
riesgos residuales están en [accesos.md](accesos.md). Esto remedia en código las acciones
de R1 y R13 pendientes en la matriz original; su efectividad en la API publicada requiere
actualizar el servicio y verificar el origen detrás de Tailscale. La protección no
sustituye controles de red ante ataques distribuidos y puede bloquear temporalmente
un alias conocido. La matriz anterior conserva la valoración realizada antes de #97.
