# Evidencia: captura de tráfico con tcpdump y Wireshark (#77)

Generado por `database/distribuido/probar_trafico.ps1` el 2026-12-01 11:02 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`). tcpdump capturó el puerto 5432 en la red del primario impar; tshark (Wireshark) analizó las capturas.

**Método:** cada conexión envía una marca de texto reconocible (por ejemplo `MARCA_API_fase1`). Si la conexión va cifrada, la marca no aparece en ningún paquete; si va en claro, Wireshark la muestra tal cual. Las capturas completas quedan en `database/distribuido/capturas/` (fuera del repositorio porque incluyen el intercambio de autenticación) para abrirlas con Wireshark.

## Fase 1: configuración que estaba aplicada

Reglas de `pg_hba.conf` para el replicador y el administrador: `host replicador; host replicador; host bankdoit`

| Conexión | Resultado | Paquetes con la marca en claro |
| --- | --- | --- |
| API `bankdoit_api` con `verify-full` | conectó (TLSv1.3) | 0 |
| API `bankdoit_api` con `sslmode=disable` | rechazada | 0 |
| Administrador con `sslmode=disable` | **CONECTÓ sin cifrar** | 1 |
| `replicador` con `sslmode=disable` | **CONECTÓ sin cifrar** | 1 |
| Replicación física (fila nueva en la réplica del Nodo B) | llegó | 0 |
| Suscripción del catálogo (equipo nuevo en el fragmento par) | llegó | 0 |

| Flujo | Cliente | Paquetes | Paquetes TLS | Mensajes PostgreSQL en claro | Lectura |
| --- | --- | --- | --- | --- | --- |
| 0 | exporter-a-primario-impar | 106 | 75 | 0 | cifrado con TLS |
| 1 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |
| 2 | nodo-b-primario-par | 27 | 17 | 0 | cifrado con TLS |
| 3 | nodo-b-replica-impar | 29 | 11 | 0 | cifrado con TLS |
| 4 | equipo anfitrión (API / administración) | 31 | 20 | 2 | cifrado con TLS |
| 5 | equipo anfitrión (API / administración) | 10 | 0 | 2 | intento sin TLS, rechazado |
| 6 | equipo anfitrión (API / administración) | 21 | 0 | 13 | **EN CLARO** |
| 7 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |
| 8 | equipo anfitrión (API / administración) | 21 | 0 | 13 | **EN CLARO** |
| 9 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |

**Hallazgo:** la API, la replicación física y la suscripción ya viajaban cifradas, pero solo porque los clientes usaban TLS por defecto (`sslmode=prefer`). Las reglas `host` aceptaban también conexiones sin cifrar del administrador y del replicador: la consulta del administrador apareció **en claro** en la captura, y un atacante en la red podría forzar una conexión sin TLS.

## Fase 2: TLS obligatorio

Corrección: `20_acceso_api.sh` usa `hostssl` para el replicador y el administrador, y agrega `hostnossl all all all reject`. Además, las réplicas nuevas (`replica.sh`) y la suscripción del catálogo (`suscribir_catalogo.sh`) se conectan con `sslmode=verify-ca`: exigen TLS y validan que el otro nodo tenga un certificado de nuestra CA.

Reglas aplicadas: `hostssl replicador; hostssl replicador; hostssl bankdoit`

| Conexión | Resultado | Paquetes con la marca en claro |
| --- | --- | --- |
| API `bankdoit_api` con `verify-full` | conectó (TLSv1.3) | 0 |
| API `bankdoit_api` con `sslmode=disable` | rechazada | 0 |
| Administrador con `sslmode=disable` | rechazada | 0 |
| `replicador` con `sslmode=disable` | rechazada | 0 |
| Replicación física (fila nueva en la réplica del Nodo B) | llegó | 0 |
| Suscripción del catálogo (equipo nuevo en el fragmento par) | llegó | 0 |

| Flujo | Cliente | Paquetes | Paquetes TLS | Mensajes PostgreSQL en claro | Lectura |
| --- | --- | --- | --- | --- | --- |
| 0 | nodo-b-primario-par | 28 | 18 | 0 | cifrado con TLS |
| 1 | nodo-b-replica-impar | 37 | 15 | 0 | cifrado con TLS |
| 2 | exporter-a-primario-impar | 100 | 75 | 0 | cifrado con TLS |
| 3 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |
| 4 | equipo anfitrión (API / administración) | 31 | 20 | 2 | cifrado con TLS |
| 5 | equipo anfitrión (API / administración) | 10 | 0 | 2 | intento sin TLS, rechazado |
| 6 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |
| 7 | equipo anfitrión (API / administración) | 10 | 0 | 2 | intento sin TLS, rechazado |
| 8 | equipo anfitrión (API / administración) | 10 | 0 | 2 | intento sin TLS, rechazado |
| 9 | exporter-a-primario-impar | 65 | 51 | 2 | cifrado con TLS |

Conexiones por red activas en el primario impar según `pg_stat_ssl`: bankdoit_monitor@172.29.0.9=TLSv1.3; replicador@172.29.0.3=TLSv1.3; replicador@172.29.0.4=TLSv1.3

## Comprobaciones

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Fase 1 | La API se conecta con TLS verify-full | TLSv1.3 | ✔ |
| Fase 1 | La consulta de la API no aparece en claro en la captura | 0 paquetes con la marca | ✔ |
| Fase 1 | La API sin TLS es rechazada | connection failed: connection to server at "127.0.0.1", port 6441 failed: FATAL:  pg_hba.conf rejects connection for host "172.29.0.1", user "bankdoit_api", database "bankdoit", no encryption | ✔ |
| Fase 1 | La replicación física llega a la réplica y va cifrada | réplica=True, 0 paquetes con la marca en claro | ✔ |
| Fase 1 | La suscripción del catálogo llega al fragmento par y va cifrada | par=True, 0 paquetes con la marca en claro | ✔ |
| Fase 2 | pg_hba: replicador y administración solo con hostssl | hostssl replicador; hostssl replicador; hostssl bankdoit | ✔ |
| Fase 2 | La API sigue funcionando con TLS y sin datos en claro | TLSv1.3 | ✔ |
| Fase 2 | La administración sin TLS ahora es rechazada | connection failed: connection to server at "127.0.0.1", port 6441 failed: FATAL:  pg_hba.conf rejects connection for host "172.29.0.1", user "bankdoit", database "bankdoit", no encryption | ✔ |
| Fase 2 | La consulta del administrador ya no aparece en claro | 0 paquetes con la marca | ✔ |
| Fase 2 | El replicador sin TLS es rechazado | connection failed: connection to server at "127.0.0.1", port 6441 failed: FATAL:  pg_hba.conf rejects connection for host "172.29.0.1", user "replicador", database "bankdoit", no encryption | ✔ |
| Fase 2 | La replicación física sigue llegando, cifrada | réplica=True | ✔ |
| Fase 2 | La suscripción del catálogo sigue llegando, cifrada | par=True | ✔ |
| Fase 2 | Ninguna sesión de PostgreSQL completa viaja en claro (solo los intentos rechazados) | 3 intentos sin TLS, todos rechazados | ✔ |
| Fase 2 | Todas las conexiones por red activas en el primario usan TLS (pg_stat_ssl) | bankdoit_monitor@172.29.0.9=TLSv1.3; replicador@172.29.0.3=TLSv1.3; replicador@172.29.0.4=TLSv1.3 | ✔ |

En el despliegue real entre la PC y la laptop de Luis, este tráfico viaja además dentro del túnel de Tailscale (WireGuard): una captura en la interfaz de red de los equipos solo muestra paquetes UDP de WireGuard.
