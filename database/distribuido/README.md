# Fragmentos de PostgreSQL y sus réplicas

Issues #17 (fragmentos y réplicas), #18 (pruebas de falla), #32 (acceso de la API), #56 (mantenimiento), #57 (respaldos de PostgreSQL), #58 (respaldos de MongoDB), #59 (monitoreo), #62 (análisis desde PostgreSQL con seudonimización) y #63 (seguridad y CI). Responsable: Osvaldo Yair Serna Salazar.

Aplica la distribución de [docs/distribucion-datos.md](../../docs/distribucion-datos.md) (#3) sobre el esquema de [database/sql](../sql) (#16): usuarios impares en el primario del Nodo A (PC de escritorio de Luis), pares en el primario del Nodo B (laptop de Luis), y cada fragmento con una réplica síncrona en el otro equipo.

## Arquitectura

```mermaid
flowchart LR
    API["API (FastAPI)<br/>usuario_id % 2"]

    subgraph A["Nodo A — PC de escritorio de Luis"]
        AP[("nodo-a-primario-impar<br/>:5441 · escribe impares<br/>dueño del catálogo")]
        AR[("nodo-a-replica-par<br/>:5442 · solo lectura")]
    end

    subgraph B["Nodo B — laptop de Luis"]
        BP[("nodo-b-primario-par<br/>:5451 · escribe pares")]
        BR[("nodo-b-replica-impar<br/>:5452 · solo lectura")]
    end

    API -- "impar" --> AP
    API -- "par" --> BP
    AP == "física síncrona<br/>(remote_apply)" ==> BR
    BP == "física síncrona<br/>(remote_apply)" ==> AR
    AP -. "lógica: deporte, equipo, partido" .-> BP
```

| Instancia | Nodo | Rol | Contiene |
| --- | --- | --- | --- |
| `nodo-a-primario-impar` | A | Primario F-impar | Usuarios impares + catálogo (dueño) |
| `nodo-b-replica-impar` | B | Réplica de F-impar | Copia exacta del primario impar |
| `nodo-b-primario-par` | B | Primario F-par | Usuarios pares + copia del catálogo |
| `nodo-a-replica-par` | A | Réplica de F-par | Copia exacta del primario par |

## Cómo se implementa

| Requisito | Mecanismo | Archivo |
| --- | --- | --- |
| Impares en el Nodo A, pares en el Nodo B | `CHECK (usuario_id % 2 = resto)` en cada primario: un fragmento rechaza usuarios de la otra paridad | `init/10_fragmento.sh` |
| Bankroll, apuestas y movimientos juntos | Todas esas tablas tienen FK a `usuario`/`bankroll` del mismo fragmento, así que no pueden quedar separadas de su usuario | `../sql/01_esquema.sql` |
| Id sin choques entre fragmentos | Identidades con paso 2: impar 1, 3, 5…; par 2, 4, 6… (usuario, apuesta, movimiento, recuerdo) | `init/10_fragmento.sh` |
| Réplica en el otro equipo | Replicación física por streaming: `pg_basebackup` + `standby.signal` + ranura de replicación | `init/replica.sh` |
| Consistencia del saldo (postura CP) | `synchronous_standby_names` + `synchronous_commit = remote_apply`: el COMMIT espera a que la réplica lo aplique | `init/10_fragmento.sh` |
| Catálogo igual en ambos fragmentos | Replicación lógica: `PUBLICATION catalogo` en el primario impar y `SUBSCRIPTION` en el par; en el par el catálogo es de solo lectura | `init/10_fragmento.sh`, `init/suscribir_catalogo.sh` |
| Réplicas no aceptan escrituras | Modo `hot_standby`: solo lectura | `init/replica.sh` |

## Simulación en una sola computadora

Requisitos: Docker Desktop abierto. En PowerShell, desde `database\distribuido`:

```powershell
Copy-Item .env.example .env      # solo la primera vez; cambia las dos contraseñas
.\levantar_y_probar.ps1
```

El script borra la simulación anterior, levanta los dos primarios y luego las réplicas, carga el catálogo en el primario impar, lo suscribe en el par, registra a los usuarios 3 y 4 en su fragmento y ejecuta las comprobaciones. Debe terminar con `>>> TODAS LAS COMPROBACIONES PASARON`.

### Resultado: dónde se escribe cada registro y dónde aparece su réplica

Conteo `usuario / bankroll / apuestas / movimientos` en cada instancia:

| Instancia | Usuario 3 (`ana_gol`) | Saldo 3 | Usuario 4 (`beto_td`) | Saldo 4 |
| --- | --- | --- | --- | --- |
| Nodo A · primario impar | **1/1/2/4** | 940.00 / 100.00 | 0/0/0/0 | — |
| Nodo B · réplica impar | **1/1/2/4** | 940.00 / 100.00 | 0/0/0/0 | — |
| Nodo B · primario par | 0/0/0/0 | — | **1/1/1/2** | 600.00 / 200.00 |
| Nodo A · réplica par | 0/0/0/0 | — | **1/1/1/2** | 600.00 / 200.00 |

- El usuario 3 se escribe en el **Nodo A** y su réplica está en el **Nodo B**; el usuario 4 al revés.
- Sus 2 y 1 apuestas viajan con su bankroll y sus 4 y 2 movimientos (saldo inicial, reservas y liquidación).
- Los saldos coinciden con la sección 4.4 de `docs/distribucion-datos.md`.

El script también comprueba:

- Una apuesta nueva del usuario 3 ya está en la réplica del Nodo B al terminar el `COMMIT`.
- Un usuario creado en el primario par recibe un id par (6) y aparece en la réplica del Nodo A.
- Un partido nuevo creado en el primario impar llega al primario par y a las dos réplicas.
- El fragmento impar rechaza un usuario par y viceversa (`ck_usuario_fragmento`).
- Las réplicas rechazan escrituras (`read-only transaction`).
- El catálogo no se puede editar en el fragmento par (`catalogo_solo_lectura`).
- En las cuatro instancias el bankroll cuadra con sus movimientos y apuestas pendientes.

Los contenedores quedan arriba para revisarlos con pgAdmin/DBeaver en `localhost` puertos 5441, 5442, 5451 y 5452. Para apagarlos:

```powershell
docker compose --profile nodo-a --profile nodo-b down        # conserva los datos
docker compose --profile nodo-a --profile nodo-b down -v     # los borra
```

## Despliegue real en dos equipos

El mismo `docker-compose.yml` sirve para los dos equipos con perfiles; solo cambia `.env`.

1. **VPN entre los dos equipos** (por ejemplo Tailscale o ZeroTier, gratis). Cada equipo obtiene una IP privada de la VPN. No se abren puertos a internet.
2. **PC de escritorio de Luis (Nodo A).** En `.env`:
   ```
   BIND_IP=<IP de la PC de escritorio de Luis>
   PAR_PRIMARIO_HOST=<IP de la laptop de Luis>
   PAR_PRIMARIO_PUERTO=5451
   ```
   y `docker compose --profile nodo-a up -d nodo-a-primario-impar`.
3. **Laptop de Luis (Nodo B).** En `.env`:
   ```
   BIND_IP=<IP de la laptop de Luis>
   IMPAR_PRIMARIO_HOST=<IP de la PC de escritorio de Luis>
   IMPAR_PRIMARIO_PUERTO=5441
   ```
   y `docker compose --profile nodo-b up -d nodo-b-primario-par`.
4. Con los dos primarios arriba, levantar las réplicas: `docker compose --profile nodo-a up -d` en A y `docker compose --profile nodo-b up -d` en B.
5. En el Nodo B: `docker exec nodo-b-primario-par bash /scripts/suscribir_catalogo.sh`.

Las dos computadoras deben usar las **mismas contraseñas** en `.env` (`POSTGRES_PASSWORD` y `REPLICADOR_PASSWORD`); se comparten por un medio privado, nunca en el repositorio.

## Pruebas de falla y recuperación (#18)

```powershell
.\probar_fallas.ps1
```

Levanta la simulación desde cero, ejecuta los dos escenarios por separado y guarda la evidencia de saldos, movimientos y operaciones en [evidencia/evidencia_fallas.md](evidencia/evidencia_fallas.md). Debe terminar con `>>> TODAS LAS COMPROBACIONES PASARON`.

### Escenario 1 · Partición de red

Se desconectan de la red los dos contenedores del Nodo B; los cuatro siguen encendidos.

| Operación | Resultado |
| --- | --- |
| Consultar saldos (primarios y réplicas) | Confirmada: devuelve el último dato confirmado |
| Registrar una apuesta (usuario 3 o 4) | **En espera:** el `COMMIT` espera a la réplica del otro nodo y nadie más ve la apuesta |
| Dar de alta un partido | **En espera**, igual que las apuestas |
| Escribir en una réplica | Rechazada (solo lectura) |
| Al reconectar | Las escrituras en espera se confirman solas, las réplicas se ponen al día y los saldos coinciden |
| Reenviar el mismo borrador | Confirmada sin doble cargo (`es_reenvio = true`, una sola reserva) |

Ningún saldo cambia durante la partición. Esto confirma la postura **CP**: se sacrifica la disponibilidad de escritura para no confirmar nada que no tenga copia.

### Escenario 2 · Caída del primario par y recuperación controlada

Se apaga de golpe `nodo-b-primario-par` (`docker kill`).

| Operación | Resultado |
| --- | --- |
| Consultar el saldo del usuario 4 en su réplica | Confirmada |
| Registrar una apuesta del usuario 4 | Rechazada: no hay primario; la app guarda el borrador |
| Registrar una apuesta del usuario 3 (fragmento impar) | **Confirmada:** el otro fragmento no se ve afectado |

Procedimiento de recuperación:

1. **Aislar** el primario anterior: queda apagado, sin reinicio automático y desconectado de la red, para que no vuelva como segundo primario (*split-brain*). Su disco ya no se usa.
2. **Promover** la réplica par del Nodo A: `SELECT pg_promote();`. El directorio de la API debe enviar a los usuarios pares a esa instancia. Hasta tener réplica, el nuevo primario **deja en espera** las escrituras, porque conserva `synchronous_standby_names = 'replica_par'`.
3. **Resincronizar** el equipo del Nodo B: se reconstruye como `nodo-b-replica-par` con `pg_basebackup` desde el nuevo primario (`SELECT pg_create_physical_replication_slot('replica_par');` antes). Con la copia síncrona al día, la escritura en espera se confirma.
4. **Avanzar la visibilidad:** `SELECT txid_current();` en el nuevo primario. Sin este paso, la réplica recién copiada trataba como "futura" la transacción que estaba en espera durante la copia y no la mostraba hasta la siguiente escritura. `pg_log_standby_snapshot()` y `CHECKPOINT` no lo resolvieron.

Al final, el fragmento par tiene su primario en el Nodo A y su réplica en el Nodo B, sin datos perdidos ni duplicados, y la suscripción del catálogo continúa en el primario promovido. Regresar el primario al Nodo B (*failback*) sería repetir el mismo procedimiento en sentido contrario.

### Advertencia para la API

Si la API cancela una consulta que espera a la réplica (por ejemplo, por un *timeout* que cancela la sentencia), PostgreSQL avisa que la transacción **ya se confirmó en el primario aunque no se haya replicado**. Por eso la API no debe cancelar esas escrituras: debe responder "pendiente" y dejar que la app reenvíe el borrador con la misma `Idempotency-Key`, que devuelve la apuesta original sin volver a cobrar.

## Acceso de la API (#32)

La API se conecta a cada primario con la cuenta `bankdoit_api` por TLS (`sslmode=verify-full`). El directorio único de cuentas y las sesiones viven en el primario impar. Pasos, variables, funciones disponibles y lo que implementa Luis en Python: [GUIA_CONEXION_API.md](GUIA_CONEXION_API.md).

```powershell
.\generar_certificados.ps1      # CA de pruebas y certificados en certs\ (fuera del repositorio)
.\levantar_y_probar.ps1
.\configurar_acceso_api.ps1     # rol, directorio, pg_hba con TLS y verificación (repetible)
```

| Archivo | Contenido |
| --- | --- |
| `init/20_acceso_api.sql` | Rol `bankdoit_api`, permisos mínimos, funciones `consultar_bankroll` y `consultar_historial`, funciones de negocio como `SECURITY DEFINER` |
| `init/21_directorio_cuentas.sql` | Tablas `cuenta` y `sesion` y sus funciones (solo primario impar) |
| `init/20_acceso_api.sh` | Aplica lo anterior y reescribe `pg_hba.conf` (API solo con TLS y desde orígenes permitidos) |
| `init/tls.sh` | Deja el certificado del nodo con los permisos que exige PostgreSQL |
| `cliente/verificar_conexion_api.py` | Cliente psycopg configurado como la API; verifica TLS, permisos y el flujo con dos cuentas |
| `evidencia/evidencia_conexion_api.md` | Resultado de la última verificación |

Para ensayar sin tocar otra instalación se puede usar otro proyecto y prefijo de contenedores: `$env:BANKDOIT_PROYECTO='bankdoit-ensayo'; $env:BANKDOIT_PREFIJO='ensayo-'` y otros puertos (`PUERTO_A_PRIMARIO`, etc.) y subred (`RED_DOCKER_SUBNET`).

**Instalación anterior a #32:** los contenedores necesitan recrearse para activar TLS (`docker compose ... up -d`, los volúmenes se conservan). Si la red `bankdoit-distribuido_default` ya existe con otra subred, Docker pedirá quitarla (`docker network rm bankdoit-distribuido_default`) antes de recrear.

## Procedimiento de mantenimiento (#56)

`init/22_mantenimiento.sql` crea en cada primario el procedimiento `mantenimiento_diario(p_lote)` y la tabla `bitacora_mantenimiento`. Se instala con `configurar_acceso_api.ps1` (o `20_acceso_api.sh`) y se puede reinstalar sin perder la bitácora.

```sql
CALL mantenimiento_diario();        -- lotes de 1000
```

| Paso | Qué hace |
| --- | --- |
| 1 | Borra las sesiones vencidas (solo en el primario impar, donde vive el directorio) **por lotes, con `COMMIT` entre lotes**, para no bloquear el inicio de sesión |
| 2 | Ejecuta `conciliar_bankroll()` y cuenta los bankrolls que no cuadran con sus movimientos y apuestas pendientes |
| 3 | Registra sesiones eliminadas, lotes, bankrolls revisados y descuadrados (con detalle) y duración en `bitacora_mantenimiento`; avisa con `WARNING` si hay descuadres |

**Por qué procedimiento y no función:** una función corre dentro de una sola transacción y no puede hacer `COMMIT`. El procedimiento sí, así que puede confirmar cada lote por separado, y se invoca con `CALL` como tarea de administración. Un procedimiento con control de transacciones no puede ser `SECURITY DEFINER` ni llevar `SET search_path`, por eso usa nombres calificados con `public.` y solo lo ejecuta el administrador: `bankdoit_api` no tiene permiso, y en una réplica responde `solo_en_primario`.

Prueba y evidencia:

```powershell
.\probar_mantenimiento.ps1      # después de levantar_y_probar.ps1 y configurar_acceso_api.ps1
```

Crea 2,500 sesiones vencidas y 3 vigentes, simula un saldo alterado por fuera de las funciones y comprueba que el `CALL` borra las vencidas en 3 lotes, conserva las vigentes, detecta el descuadre, se replica y respeta los permisos. Resultado en [evidencia/evidencia_mantenimiento.md](evidencia/evidencia_mantenimiento.md).

Para ejecutarlo a diario (por ejemplo con el Programador de tareas de Windows en cada equipo):

```powershell
docker exec nodo-a-primario-impar psql -U bankdoit -d bankdoit -c "CALL mantenimiento_diario()"
docker exec nodo-b-primario-par   psql -U bankdoit -d bankdoit -c "CALL mantenimiento_diario()"
```

## Respaldo y restauración (#57)

Cada primario archiva su WAL de forma continua (`archive_mode = on`, `archive_command` hacia `respaldos/wal/<fragmento>`, como mínimo cada 60 s). Las réplicas tienen la misma configuración para seguir archivando si se promueven (#18).

```powershell
.\respaldar.ps1            # respaldo lógico + físico de ambos fragmentos y retención
.\probar_respaldos.ps1     # restauración, recuperación a un punto en el tiempo y retención
```

| Respaldo | Herramienta | Dónde (`respaldos\`, fuera del repositorio) | Para qué |
| --- | --- | --- | --- |
| Lógico | `pg_dump -Fc` | `logico/<frag>/bankdoit_<frag>_<fecha>.dump` | Restaurar en otra versión o servidor, revisar datos |
| Roles | `pg_dumpall --roles-only --no-role-passwords` | `logico/<frag>/roles_<frag>_<fecha>.sql` | Recrear roles; **sin contraseñas** |
| Físico | `pg_basebackup -Ft -z -X stream` | `base/<frag>/<fecha>/` | Base para la recuperación a un punto en el tiempo |
| WAL | `archive_command` | `wal/<frag>/` | Reproducir los cambios posteriores al respaldo físico |
| Manifiesto | `respaldar.ps1` | `manifiestos/<frag>_<fecha>.json` | Tamaños, sha256 y conteos para validar la restauración |

`respaldar.ps1` detecta qué instancia es primaria en cada fragmento (también después de una promoción) y ejecuta `init/respaldar.sh` dentro del contenedor como el usuario `postgres`.

**Retención:** el más reciente de cada uno de los últimos 7 días con respaldo, más el más reciente de cada una de las últimas 4 semanas (lógicos); los 2 respaldos físicos más recientes, y se borra con `pg_archivecleanup` el WAL anterior al físico más viejo que se conserva. Se ajusta con `RESPALDO_DIARIOS`, `RESPALDO_SEMANALES` y `RESPALDO_FISICOS`.

**Prueba (`probar_respaldos.ps1`):**

1. Restaura cada respaldo lógico en un PostgreSQL limpio y **sin red**, verifica el sha256 y compara conteos, saldos, restricciones, triggers y la conciliación con el manifiesto.
2. **Recuperación a un punto en el tiempo:** registra una apuesta válida, marca `pg_create_restore_point(...)`, comete un error (suspender todas las cuentas), y recupera el respaldo físico + WAL con `recovery_target_name`. La base recuperada tiene la apuesta y las cuentas activas, sin el error.
3. Retención con 40 días de respaldos simulados.

Resultado en [evidencia/evidencia_respaldos.md](evidencia/evidencia_respaldos.md).

**Restaurar en producción:** detener la API, restaurar el respaldo físico en el primario afectado siguiendo el mismo procedimiento de la prueba (`restore_command` y `recovery_target_name` o `recovery_target_time`), reconstruir su réplica con `pg_basebackup` y conciliar. **Copiar `respaldos\` fuera del equipo** (otro disco, otra casa o almacenamiento en la nube, cifrado): un respaldo en el mismo disco no protege si se pierde el equipo. Para programarlo a diario se puede usar el Programador de tareas de Windows con `powershell -File <ruta>\respaldar.ps1`.

### Firma digital de los respaldos (#76)

Cada respaldo queda **firmado con una llave privada Ed25519** (OpenSSL 3). Así se puede comprobar, antes de restaurar o después de copiarlo a otro equipo, que nadie lo alteró y que lo generó nuestro sistema.

| Pieza | Qué hace |
| --- | --- |
| `generar_llaves_firma.ps1` | Genera el par en `firmas\`: `respaldos_firma.key` es la **privada** (solo la lee el usuario que respalda, Git la ignora y no se comparte) y `respaldos_firma.pub` es la **pública** (se comparte con quien verifica) |
| `respaldar.ps1` | Tras cada respaldo escribe en `respaldos\firmas\` una lista con el SHA-256 de cada archivo, una para el lógico (dump, roles y manifiesto) y otra para el físico (tar.gz y `backup_manifest`), y la **firma con la llave privada**. Al aplicar la retención borra las firmas de los respaldos eliminados |
| `verificar_respaldos.ps1` | Comprueba la firma de cada lista con la **llave pública** y recalcula el SHA-256 de cada archivo. Si algo no cuadra sale con código 1 y avisa que no se restaure |
| `firmas.ps1` | Funciones compartidas. OpenSSL corre en un contenedor desechable con la imagen de PostgreSQL del proyecto, así que no hay que instalar nada en Windows |

```powershell
.\generar_llaves_firma.ps1                          # una vez por equipo
.\respaldar.ps1                                     # ahora firma cada respaldo
.\verificar_respaldos.ps1                           # antes de restaurar
.\verificar_respaldos.ps1 -Respaldos D:\copia\respaldos -LlavePublica C:\ruta\respaldos_firma.pub
.\probar_firmas.ps1                                 # ensayo con alteraciones
```

En la prueba, `verificar_respaldos.ps1` aceptó los respaldos intactos y detectó estos casos:
- un byte cambiado en el dump
- un atacante que además corrige el SHA-256 en la lista
- la lista firmada con la llave de un atacante
- una firma borrada
- un archivo faltante

**Limitaciones:**
- **La llave pública tiene que venir de un lugar confiable,** no de junto al respaldo: con la pública del atacante su firma "pasaría".
- **La llave privada vive en el equipo que respalda,** así que la firma protege las copias y los traslados, no a un servidor ya comprometido.
- **El WAL archivado no se firma,** porque cambia continuamente. PostgreSQL valida cada segmento con su propio CRC.

Resultado en [evidencia/evidencia_firmas.md](evidencia/evidencia_firmas.md).

**Corrección encontrada en esta prueba:** `20_acceso_api.sh` corría como root y dejaba `pg_hba.conf.anterior` con dueño root dentro de la carpeta de datos. Por eso `pg_basebackup` no podía leerla y **el respaldo físico fallaba** después de configurar el acceso de la API. Ahora la copia queda a nombre de `postgres`. En una instalación ya desplegada basta con volver a correr `20_acceso_api.sh` en los cuatro contenedores.

### Custodia fuera del equipo y rotación de la llave de firma (#100)

- `copiar_respaldos.ps1 -Destino E:\BANKDOIT` copia los respaldos firmados a una USB, un disco externo u otro equipo y verifica las firmas ya en el destino. La copia es acumulativa y nunca lleva llaves privadas ni el `.env`.
- `restaurar_copia.ps1 -Origen E:\BANKDOIT` verifica la firma, recupera el respaldo en un PostgreSQL aislado y lo compara con su manifiesto. Si la copia fue alterada, no restaura.
- `generar_llaves_firma.ps1 -Forzar` rota la llave de firma y archiva la pública anterior en `firmas\anteriores\`, así los respaldos viejos siguen verificándose.

El plan completo (regla 3-2-1, inventario de secretos y rotación prevista) está en [docs/seguridad/custodia_respaldos.md](../../docs/seguridad/custodia_respaldos.md). Prueba: `probar_custodia.ps1 -Destino E:\BANKDOIT`.

## Respaldo de MongoDB de análisis (#58)

La base `bankdoit_analytics` (colección `resumenes`, un documento por archivo procesado con su `corte_utc`) se respalda con `mongodump` desde `analytics\`:

```powershell
cd analytics
.\respaldar_mongo.ps1           # respaldos\mongo_<fecha>.archive.gz + manifiesto .json
.\probar_respaldo_mongo.ps1     # ensayo aislado: respaldo, restauración y retención
```

- **Manifiesto:** sha256 del archivo, documentos por colección y la hora de corte de cada resumen.
- **Retención:** la misma que PostgreSQL (7 diarios y 4 semanales).
- **Puerto configurable:** `analytics/compose.yaml` usa `MONGO_PUERTO` (27017 por omisión) para convivir con otro MongoDB local; si cambias el puerto, ajusta `MONGODB_URI` de `procesar.py` y de la API.
- **Prueba** (MongoDB de ensayo en el puerto 27018, no toca otro MongoDB): publica dos cortes con `procesar.py`, respalda, restaura en un MongoDB limpio y sin red con el mismo contenido y las mismas horas de corte, borra la colección del original y la recupera con `mongorestore --drop`, y comprueba que reprocesar el CSV conserva la hora de corte original.

Resultado en [evidencia/evidencia_respaldo_mongo.md](evidencia/evidencia_respaldo_mongo.md). Los resúmenes se pueden regenerar desde sus datos de origen, así que este respaldo protege sobre todo las **horas de corte** que muestra la app.

## Monitoreo (#59)

`init/23_monitoreo.sql` (lo instala `20_acceso_api.sh`) agrega dos funciones a cada instancia:

| Función | Qué devuelve |
| --- | --- |
| `estado_replicacion()` | En un primario: cada réplica con su estado, sincronía, bytes de WAL pendientes, retrasos y la ranura que la retiene |
| `estado_nodo()` | En cualquier instancia: fragmento, rol, réplicas síncronas, escrituras esperando a la réplica (`SyncRep`), bloqueos, transacciones largas, conexiones, retraso de réplica, archivado de WAL, último mantenimiento (#56) y tamaño |

**`monitorear.ps1`** revisa las cuatro instancias y alerta si una no responde, si un primario no tiene su réplica síncrona, si hay escrituras esperando a la réplica, si una réplica va atrasada, si el archivado de WAL falla, si el último mantenimiento encontró descuadres o si las conexiones pasan del 80 %.

```powershell
.\monitorear.ps1              # una revisión (sale con código 1 si hay alertas)
.\monitorear.ps1 -Continuo    # cada 5 s, hasta Ctrl+C
.\probar_monitoreo.ps1        # antes, durante y después de una partición de red
```

**Tablero opcional (Prometheus + Grafana):** un `postgres_exporter` por instancia se conecta por TLS (`verify-full`) con el rol de solo lectura `bankdoit_monitor` (miembro de `pg_monitor`, sin acceso a tablas) y publica también las métricas de `estado_nodo()` y `estado_replicacion()` (`monitoreo/queries.yaml`).

```powershell
docker compose --profile nodo-a --profile nodo-b --profile monitoreo up -d
```

Grafana queda en http://127.0.0.1:3000 (usuario `admin`, contraseña `GRAFANA_ADMIN_PASSWORD` de `.env`) con el tablero **BANKDOIT · PostgreSQL distribuido**: instancias arriba, réplica síncrona por primario, escrituras esperando a la réplica, WAL pendiente, conexiones, descuadres y archivado. Prometheus queda en http://127.0.0.1:9090.

En la prueba, durante la partición `monitorear.ps1` alertó que ambos primarios perdieron su réplica síncrona y que había una escritura esperando; Prometheus mostró esa escritura y marcó como inalcanzables las instancias del Nodo B; al reconectar, todo volvió a cero alertas. Resultado en [evidencia/evidencia_monitoreo.md](evidencia/evidencia_monitoreo.md).

## Seguridad y pruebas en CI (#63)

El análisis de riesgos del sistema completo (activos, vulnerabilidades, amenazas, defensas y riesgos de la IA, con la tríada CIA) está en [docs/seguridad/analisis_riesgos.md](../../docs/seguridad/analisis_riesgos.md) (#78).

**Evaluación de vulnerabilidades (#99):** `probar_vulnerabilidades.ps1` escanea la simulación y esta computadora con **nmap** (puertos, TLS y certificado) y la API con **OWASP ZAP** (escaneo activo con una sesión iniciada), y prueba la fuerza bruta en el inicio de sesión. Se corrigieron dos hallazgos:
- PostgreSQL aceptaba TLS 1.2 con cifrados débiles. Ahora solo acepta TLS 1.3, y **en los equipos reales hay que recrear los contenedores** con `docker compose --profile ... up -d`.
- A la API le faltaban dos cabeceras de seguridad.

Queda pendiente el límite de intentos del login (#97). Informe: [docs/seguridad/evaluacion_vulnerabilidades.md](../../docs/seguridad/evaluacion_vulnerabilidades.md). Evidencia: [evidencia/evidencia_vulnerabilidades.md](evidencia/evidencia_vulnerabilidades.md).

| Control | Cómo | Dónde |
| --- | --- | --- |
| **Cifrado en reposo** de la clave derivada de las cuentas | AES-256 con `pgcrypto` (`pgp_sym_encrypt_bytea`). La llave llega al servidor como parámetro `bankdoit.clave_cifrado` (desde `BANKDOIT_CLAVE_CIFRADO` en `.env`), **no se guarda en la base**: no aparece en `pg_dump`, en los respaldos físicos ni en el volumen. `buscar_cuenta()` devuelve la clave ya descifrada, así que la API no cambia. Las cuentas existentes se cifran al aplicar `20_acceso_api.sh` | `init/21_directorio_cuentas.sql`, `init/tls.sh`, `init/replica.sh` |
| **Rotación de contraseñas** sin detener el servicio | `ALTER ROLE ... PASSWORD` en los primarios; para `replicador` además actualiza `primary_conninfo` de las réplicas y la conexión de la suscripción del catálogo. Las conexiones abiertas siguen funcionando | `rotar_contrasenas.ps1 -Rol api\|replicador\|monitor` |
| **Acceso por red** | `pg_hba.conf` sin reglas abiertas: la API solo con TLS y desde `API_ORIGEN_CIDR`; replicación, monitor y administración solo desde `RED_CIDR` y solo con TLS (#77). En el despliegue real, Firewall de Windows limitado a la subred de la red local o la VPN (ver abajo) | `init/20_acceso_api.sh` |
| **Revisión de dependencias** (#75) | `pip-audit --strict` en cada push y PR: comprueba que todos los paquetes de Python (API, análisis y cliente de la base) existan en PyPI y no tengan vulnerabilidades conocidas. Si encuentra alguna, el workflow falla | `.github/workflows/backend.yml` |
| **Pruebas en cada PR** | GitHub Actions: esquema + pruebas de integridad en una base vacía, y los dos fragmentos con réplicas, TLS y cifrado donde corren el cliente de verificación y la prueba de integración de la API de Luis (#33) | `.github/workflows/database.yml`, `ci/levantar_ci.sh` |

```powershell
.\probar_seguridad.ps1                        # cifrado, rotación, pg_hba, roles y secretos
.\rotar_contrasenas.ps1 -Rol api              # en dos equipos: correrlo en cada uno con la misma -NuevaClave
```

**Firewall en el despliegue real** (PowerShell como administrador, en cada equipo; cambia la subred por la de tu red local o `100.64.0.0/10` si usan Tailscale):

```powershell
New-NetFirewallRule -DisplayName 'BANKDOIT PostgreSQL' -Direction Inbound -Action Allow -Protocol TCP ``
    -LocalPort 5441,5442,5451,5452 -RemoteAddress 192.168.1.0/24 -Profile Private,Domain
```

Para quitarla: `Remove-NetFirewallRule -DisplayName 'BANKDOIT PostgreSQL'`. Es un cambio de seguridad del sistema, así que lo hace el dueño de cada equipo.

**Decisión sobre el cifrado:** se cifra la clave derivada porque es lo que permitiría atacar contraseñas fuera de línea si se filtra un respaldo. Las sales, alias y saldos no se cifran (no son secretos o se necesitan para consultar). Para el volumen completo se recomienda **BitLocker** en los dos equipos Windows; es un ajuste del sistema que hace cada dueño del equipo. **Limitaciones:** la llave está en la configuración del contenedor y la puede leer quien administre el equipo o tenga una sesión en la base (`current_setting`), así que el cifrado protege respaldos y discos, no a un servidor ya comprometido. **Guarda `BANKDOIT_CLAVE_CIFRADO` aparte de los respaldos:** sin ella, las cuentas restauradas no pueden iniciar sesión.

Resultado en [evidencia/evidencia_seguridad.md](evidencia/evidencia_seguridad.md).

### Captura de tráfico con tcpdump y Wireshark (#77)

`probar_trafico.ps1` captura el puerto 5432 del primario impar con **tcpdump** y analiza la captura con **tshark** (Wireshark). tcpdump corre en un contenedor temporal que comparte la red del primario, así que no hace falta Npcap. Cada conexión envía una marca de texto reconocible: si viaja cifrada, la marca no aparece en ningún paquete.

| Tráfico | Resultado |
| --- | --- |
| API → base (`bankdoit_api`, `verify-full`) | Cifrado con TLS 1.3. La consulta no aparece en la captura. Sin TLS, `pg_hba` la rechaza |
| Replicación física primario → réplica | Cifrada con TLS 1.3 |
| Suscripción del catálogo (replicación lógica) | Cifrada con TLS 1.3 |
| Exportador de Prometheus | Cifrado con TLS 1.3 |

**Hallazgo y corrección:**
- La replicación iba cifrada solo porque libpq usa TLS por defecto (`sslmode=prefer`). Las reglas `host` de `pg_hba.conf` aceptaban también conexiones **sin cifrar** del administrador y del replicador. En la captura, la consulta del administrador apareció en claro.
- Ahora `20_acceso_api.sh` usa `hostssl` para esos roles y agrega `hostnossl all all all reject`.
- Las réplicas nuevas (`replica.sh`) y la suscripción del catálogo (`suscribir_catalogo.sh`) se conectan con `sslmode=verify-ca`: exigen TLS y validan que el otro nodo tenga un certificado de nuestra CA.
- **En una instalación ya desplegada basta con volver a correr `20_acceso_api.sh` en los cuatro contenedores.** Las réplicas existentes siguen funcionando porque ya negociaban TLS.

```powershell
.\probar_trafico.ps1        # fase 1 (configuración aplicada) y fase 2 (TLS obligatorio)
```

Las capturas quedan en `capturas\trafico_fase1.pcap` y `capturas\trafico_fase2.pcap` para abrirlas con Wireshark. Están fuera del repositorio porque incluyen el intercambio de autenticación. En el despliegue real entre los equipos de Luis, este tráfico viaja además dentro del túnel de Tailscale (WireGuard). Resultado en [evidencia/evidencia_trafico.md](evidencia/evidencia_trafico.md).

### Endurecimiento, bastión SSH, firewall y detección de intrusiones (#98)

- **Nodos endurecidos:** los contenedores de PostgreSQL corren sin escalar privilegios (`no-new-privileges`), con solo 5 capacidades de Linux y con límite de procesos.
- **`seguridad/compose.yaml`** agrega dos servicios:
  - **Bastión SSH:** solo llaves Ed25519, sin root, sin reenvíos y con algoritmos modernos. Tiene firewall iptables (entrada `DROP`, SSH solo desde el origen autorizado) y fail2ban, que bloquea tras 3 intentos.
  - **Suricata 7.0:** vigila la red de los nodos con reglas propias. Alerta ante PostgreSQL sin TLS, escaneo de puertos, ráfagas de SSH e intentos como superusuario.
- **En los equipos reales:** las ACL de Tailscale y el Firewall de Windows los aplica Luis.

```powershell
docker compose -f seguridad\compose.yaml up -d --build      # bastión + Suricata
ssh -i seguridad\llaves_ssh\admin -p 2222 admin@127.0.0.1   # administración
.\probar_endurecimiento.ps1                                 # prueba completa
```

Documento: [docs/seguridad/endurecimiento.md](../../docs/seguridad/endurecimiento.md). Evidencia: [evidencia/evidencia_endurecimiento.md](evidencia/evidencia_endurecimiento.md).

## Análisis en MongoDB desde PostgreSQL con seudonimización (#62)

Los resúmenes de análisis ahora se pueden generar con las **apuestas reales confirmadas en los dos fragmentos**, no solo con el CSV sintético.

| Pieza | Qué hace |
| --- | --- |
| `seudonimo(valor)` (`init/24_analitica.sql`) | HMAC-SHA256 con la llave `bankdoit.clave_seudonimo` (desde `BANKDOIT_CLAVE_SEUDONIMO` en `.env`, fuera de la base). Es **estable**: un usuario siempre tiene el mismo seudónimo, así se puede agrupar por persona sin saber quién es; sin la llave no se vuelve al `usuario_id` |
| `extraer_apuestas_analitica()` | Las apuestas del fragmento con `usuario_id` y `clave_operacion` **seudonimizados** y sin alias, fotos, saldos ni movimientos; mismas columnas que el CSV sintético |
| Rol `bankdoit_analitica` | Solo lectura: únicamente ejecuta la extracción, solo con TLS desde `API_ORIGEN_CIDR`; no lee tablas ni calcula seudónimos por su cuenta |
| `analytics/extraer_postgres.py` | Lee los dos fragmentos, reutiliza la limpieza de `procesar.py` y publica el corte con `origen = "postgresql"` y cuántas apuestas aportó cada fragmento |
| `analytics/procesar.py` | Marca sus cortes con `origen = "csv_sintetico"` y descarta los deportes fuera del catálogo (el CSV traía Baloncesto, fuera del alcance), contándolos en `auditoria.deportes_fuera_de_catalogo` |

```powershell
cd analytics
.\.venv\Scripts\python.exe extraer_postgres.py      # con las variables BANKDOIT_PG_*_DSN y BANKDOIT_ANALITICA_PASSWORD
.\probar_extraccion.ps1                         # ensayo: permisos, seudonimización y cortes
```

Cada contenido distinto crea un corte nuevo y repetir sin cambios conserva el corte anterior, así que una apuesta confirmada en PostgreSQL aparece en el siguiente corte. **Para Luis:** `/resultados/globales` toma el corte más reciente sin importar el origen; conviene filtrar por `origen = "postgresql"` para que la app muestre siempre los datos reales. Resultado en [evidencia/evidencia_analitica.md](evidencia/evidencia_analitica.md).

## Pruebas entre los dos equipos reales (#61)

Con el despliegue del #60 (PC de escritorio de Luis = Nodo A, laptop = Nodo B, por Tailscale), las pruebas de distribución, latencia, partición y caída se ejecutan desde la computadora de Osvaldo con `cliente/probar_dos_equipos.py`, que se conecta por TLS a las cuatro instancias y pide a Luis cada acción física. Pasos, preparación y cómo volver a la configuración original: [GUIA_PRUEBAS_DOS_EQUIPOS.md](GUIA_PRUEBAS_DOS_EQUIPOS.md). El script se ensayó completo contra la simulación local (`--simulacion`).

Resultado con los equipos reales: 31 de 31 comprobaciones, incluidas la partición de red y la caída del primario par. Escrituras con réplica síncrona entre equipos de unos 150 a 180 ms de mediana. Detalle en [evidencia/evidencia_dos_equipos.md](evidencia/evidencia_dos_equipos.md).

## Carga de los datos sintéticos (#73)

`analytics/cargar_postgres.py` carga el CSV de 100 mil apuestas (`analytics/datos/BANKDOIT_apuestas_100000.csv`) en los dos fragmentos para que la fragmentación, la replicación y el monitoreo se observen con carga real:

1. **Limpieza:** reutiliza `limpiar()` de `procesar.py`, las mismas reglas del análisis. Quedan 66,458 apuestas válidas. Se descartan 200 duplicadas, 100 montos inválidos, 100 estados inválidos y 33,142 de Baloncesto, que está fuera del catálogo.
2. **Catálogo:** 800 partidos y sus equipos se escriben en el primario impar, que es su dueño. Llegan al fragmento par por la suscripción `catalogo`, y el script espera a que lleguen.
3. **Fragmentos:** cada primario recibe los usuarios de su paridad con su bankroll, un `saldo_inicial`, las apuestas y sus movimientos (`reserva` y `liquidacion`, con la misma regla que `resolver_apuesta()`), con las fechas del CSV. Todo el fragmento va en **una transacción** que confirma su réplica síncrona: si algo falla, no queda nada a medias.

| Fragmento | Usuarios | Apuestas | Movimientos |
| --- | --- | --- | --- |
| impar (Nodo A, réplica en B) | 500 | 33,297 | 66,800 |
| par (Nodo B, réplica en A) | 500 | 33,161 | 66,567 |

En total son unas **200 mil filas**. Decisiones:
- **Identificadores:** los usuarios sintéticos usan `usuario_id = 900000 + id del CSV`. Así conservan la paridad y no chocan con las cuentas reales del directorio, que empiezan en 1001.
- **Sin acceso:** no están en el directorio de cuentas y no tienen contraseña, así que no pueden iniciar sesión.
- **Saldo inicial:** cubre la suma de sus apuestas, por eso ningún saldo queda negativo.
- **Repetible:** repetir la carga no duplica nada.

```powershell
cd analytics
# Variables: BANKDOIT_PG_IMPAR_DSN, BANKDOIT_PG_PAR_DSN (primarios) y POSTGRES_PASSWORD (administrador)
.\.venv\Scripts\python.exe cargar_postgres.py --solo-validar   # solo limpia y cuenta
.\.venv\Scripts\python.exe cargar_postgres.py                  # carga
.\probar_carga.ps1                                             # ensayo con todas las comprobaciones
```

**En los equipos reales** se corre desde la computadora de Osvaldo por Tailscale, con las cadenas `host=nodo-a.bankdoit hostaddr=100.99.43.35 port=5441 ...` y `host=nodo-b.bankdoit hostaddr=100.108.222.106 port=5451 ...` (`sslmode=verify-full`).

**Generador reproducible (#96):** `analytics/generar_datos.py` crea el CSV desde cero. Con la misma semilla produce **el mismo archivo, byte por byte**, y solo usa la biblioteca estándar.
- **Contenido:** 1,000 usuarios y 1,200 partidos de Fútbol, Fútbol americano y Baloncesto (este último fuera del catálogo, para probar el filtro).
- **Resultados coherentes:** cada partido tiene un ganador, una apuesta gana si eligió a ese equipo, y los partidos de las últimas 30 horas siguen pendientes.
- **Errores intencionales,** en la misma proporción que el CSV original: 0.2 % de duplicados, 0.1 % de montos inválidos y 0.1 % de estados desconocidos.

```powershell
cd analytics
.\.venv\Scripts\python.exe generar_datos.py                     # 100,000 filas, semilla 2026 -> datos\BANKDOIT_apuestas_generado.csv
.\.venv\Scripts\python.exe generar_datos.py --registros 250000 --semilla 7 --salida datos\otro.csv
.\.venv\Scripts\python.exe procesar.py --csv datos\BANKDOIT_apuestas_generado.csv        # resúmenes en MongoDB
.\.venv\Scripts\python.exe cargar_postgres.py --csv datos\BANKDOIT_apuestas_generado.csv # fragmentos de PostgreSQL
```

El archivo generado no se sube al repositorio, porque se reproduce con el mismo comando. Resultado en [evidencia/evidencia_generador.md](evidencia/evidencia_generador.md).

**Panel de crecimiento en Grafana:** el exportador publica `bankdoit_nodo_tamano_bytes`, que es el tamaño de cada instancia, y `bankdoit_tabla_bytes` / `bankdoit_tabla_filas`, que son el tamaño y las filas por tabla (`monitoreo/queries.yaml`). El tablero agrega tres paneles: *Crecimiento del almacenamiento por instancia*, *Tamaño por tabla en los primarios* y *Filas por tabla en los primarios*. Al cargar se ve el salto en las cuatro instancias, y cada réplica crece igual que su primario. Resultado en [evidencia/evidencia_carga_sintetica.md](evidencia/evidencia_carga_sintetica.md).

## Consideraciones y pendientes

- **Escrituras en espera si cae la réplica.** Con replicación síncrona, si el otro equipo se desconecta, el primario deja los `COMMIT` en espera en lugar de confirmar sin copia. Es la postura CP acordada: la app guarda borradores (ver #18).
- **El catálogo depende del Nodo A.** Si el primario impar no está disponible, no se pueden dar de alta partidos nuevos; los existentes siguen disponibles en el fragmento par.
- **Alias único entre fragmentos.** Cada fragmento garantiza alias únicos solo entre sus usuarios. Falta acordar con Luis un directorio `alias → usuario_id` para el registro y el login.
- **Seguridad para el despliegue real.** Limitar `pg_hba.conf` a la subred de la VPN, activar TLS y crear el rol de la API con permiso solo para ejecutar las funciones.
