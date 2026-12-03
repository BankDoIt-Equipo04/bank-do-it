# Evidencia: endurecimiento, SSH con llaves, firewall y detección de intrusiones (#98)

Generado por `database/distribuido/probar_endurecimiento.ps1` el 2026-12-02 20:08 sobre la simulación de dos nodos (proyecto `bankdoit-ensayo`), con el bastión y Suricata de `seguridad/compose.yaml`. Documento: [docs/seguridad/endurecimiento.md](../../../docs/seguridad/endurecimiento.md).

| Sección | Prueba | Obtenido | |
| --- | --- | --- | --- |
| Nodos | nodo-a-primario-impar: capacidades mínimas, sin escalar privilegios, límite de procesos, PostgreSQL como postgres | cap_drop ALL + CHOWN,DAC_OVERRIDE,FOWNER,SETGID,SETUID · no-new-privileges · pids 512 · proceso 1 = postgres | ✔ |
| Nodos | nodo-a-replica-par: capacidades mínimas, sin escalar privilegios, límite de procesos, PostgreSQL como postgres | cap_drop ALL + CHOWN,DAC_OVERRIDE,FOWNER,SETGID,SETUID · no-new-privileges · pids 512 · proceso 1 = postgres | ✔ |
| Nodos | nodo-b-primario-par: capacidades mínimas, sin escalar privilegios, límite de procesos, PostgreSQL como postgres | cap_drop ALL + CHOWN,DAC_OVERRIDE,FOWNER,SETGID,SETUID · no-new-privileges · pids 512 · proceso 1 = postgres | ✔ |
| Nodos | nodo-b-replica-impar: capacidades mínimas, sin escalar privilegios, límite de procesos, PostgreSQL como postgres | cap_drop ALL + CHOWN,DAC_OVERRIDE,FOWNER,SETGID,SETUID · no-new-privileges · pids 512 · proceso 1 = postgres | ✔ |
| Nodos | Ni root dentro del contenedor puede crear dispositivos (sin CAP_MKNOD) | mknod: /tmp/dispositivo: Operation not permitted | ✔ |
| Nodos | Los nodos no tienen servidor SSH (se administran por el bastión o docker exec) | ninguno | ✔ |
| Nodos | PostgreSQL publicado solo en 127.0.0.1 (en los equipos reales, en la IP de Tailscale) | 127.0.0.1:6441, 127.0.0.1:6442, 127.0.0.1:6451, 127.0.0.1:6452 | ✔ |
| SSH | El administrador entra con su llave y llega a los nodos | admin nodo-a-primario-impar:5432 - accepting connections nodo-b-primario-par:5432 - accepting connections | ✔ |
| SSH | Con contraseña no se puede entrar | admin@127.0.0.1: Permission denied (publickey). | ✔ |
| SSH | root no puede entrar ni con la llave | root@127.0.0.1: Permission denied (publickey). | ✔ |
| SSH | Una llave que no está autorizada se rechaza | admin@127.0.0.1: Permission denied (publickey). | ✔ |
| SSH | Configuración efectiva de sshd (sshd -T) | passwordauthentication no · permitrootlogin no · kbdinteractiveauthentication no · x11forwarding no · allowtcpforwarding no · maxauthtries 3 · authenticationmethods publickey | ✔ |
| SSH | Solo algoritmos modernos | kex curve25519-sha256,curve25519-sha256@libssh.org | ✔ |
| Firewall | Política por omisión DROP y SSH solo desde el origen permitido | -P INPUT DROP  / -p tcp -m tcp --dport 22 -m conntrack --ctstate NEW -j ACCEPT  | ✔ |
| Firewall | Un equipo de la red que no es el administrador no llega al SSH (paquetes descartados) | sin_respuestabash: line 1:     7 Killed                  timeout -s KILL 4 bash -c 'exec 3<>/dev/tcp/bastion/22' 2> /dev/null · descartados 0 -> 3 | ✔ |
| fail2ban | Tras 4 intentos con usuarios inválidos, el origen queda bloqueado | IP bloqueadas: 172.29.0.1 | ✔ |
| fail2ban | Mientras está bloqueado no entra ni con la llave correcta | sin respuesta | ✔ |
| fail2ban | Al desbloquearlo (fail2ban-client unban) vuelve a entrar | admin | ✔ |
| Suricata | Alerta: Escaneo de puertos con nmap | 1× «BANKDOIT posible escaneo de puertos» de 172.29.0.7 a 172.29.0.3:881 | ✔ |
| Suricata | Alerta: Conexión a PostgreSQL sin TLS | 2× «BANKDOIT conexion a PostgreSQL sin TLS» de 172.29.0.7 a 172.29.0.3:5432 | ✔ |
| Suricata | Alerta: Intento de entrar como superusuario postgres | 2× «BANKDOIT intento de entrar como superusuario postgres» de 172.29.0.7 a 172.29.0.3:5432 | ✔ |
| Suricata | Alerta: Ráfaga de conexiones SSH al bastión | 2× «BANKDOIT rafaga de conexiones SSH (posible fuerza bruta)» de 172.29.0.1 a 172.29.0.6:22 | ✔ |
| Suricata | La administración legítima desde el bastión usa TLS y no genera alertas | 0 alertas desde el bastión (172.29.0.6) | ✔ |

Alertas de Suricata durante la prueba (eve.json):

| Hora (UTC) | Regla | Origen | Destino |
| --- | --- | --- | --- |
| 02:07:57 | 9000003 BANKDOIT rafaga de conexiones SSH (posible fuerza bruta) (2×) | 172.29.0.1 | 172.29.0.6:22 |
| 02:08:04 | 9000002 BANKDOIT posible escaneo de puertos (1×) | 172.29.0.7 | 172.29.0.3:881 |
| 02:08:06 | 9000001 BANKDOIT conexion a PostgreSQL sin TLS (2×) | 172.29.0.7 | 172.29.0.3:5432 |
| 02:08:06 | 9000004 BANKDOIT intento de entrar como superusuario postgres (2×) | 172.29.0.7 | 172.29.0.3:5432 |

## Acceso autorizado por VPN en los equipos reales

Prueba del 2026-12-03 desde la computadora de Osvaldo (`100.104.72.64`, integrante de la red de Tailscale), después de que Luis etiquetó la PC y la laptop como `tag:nodo`, aplicó las ACL de Tailscale y el Firewall de Windows de [docs/seguridad/endurecimiento.md](../../../docs/seguridad/endurecimiento.md#6-pasos-en-los-equipos-reales-luis) y recreó los contenedores endurecidos desde `main`.

| Equipo | Puerto | Servicio | Esperado | Resultado | |
| --- | --- | --- | --- | --- | --- |
| Nodo A (PC) `100.99.43.35` | 5441 | PostgreSQL primario impar | Permitido | Conecta | ✔ |
| Nodo A (PC) `100.99.43.35` | 5442 | PostgreSQL réplica par | Permitido | Conecta | ✔ |
| Nodo A (PC) `100.99.43.35` | 445 | Carpetas compartidas de Windows | Bloqueado por la ACL | No conecta | ✔ |
| Nodo A (PC) `100.99.43.35` | 3389 | Escritorio remoto | Bloqueado por la ACL | No conecta | ✔ |
| Nodo B (laptop) `100.108.222.106` | 5451 | PostgreSQL | Permitido | Conecta | ✔ |
| Nodo B (laptop) `100.108.222.106` | 5452 | PostgreSQL réplica impar | Permitido | Conecta | ✔ |
| Nodo B (laptop) `100.108.222.106` | 445 | Carpetas compartidas de Windows | Bloqueado por la ACL | No conecta | ✔ |
| Nodo B (laptop) `100.108.222.106` | 3389 | Escritorio remoto | Bloqueado por la ACL | No conecta | ✔ |

- `tailscale status`: los dos nodos aparecen como `tagged-devices`, o sea, controlados por la etiqueta `tag:nodo` de la ACL.
- El puerto permitido es PostgreSQL con TLS: `openssl s_client -starttls postgres -connect 100.99.43.35:5441` respondió con el certificado `CN=nodo-a.bankdoit`, emitido por la CA del proyecto, en **TLS 1.3** (`TLS_AES_256_GCM_SHA384`).
- La API sigue disponible por HTTPS (`https://desktop-4q0gqns.taile8f005.ts.net/health` → `activo`).
