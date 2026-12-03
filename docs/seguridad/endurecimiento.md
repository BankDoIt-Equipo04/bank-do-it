# Endurecimiento, acceso remoto y detección de intrusiones

Seguridad en Sistemas de Cómputo I, unidades III y V (#98). Responsable: Osvaldo Yair Serna Salazar. Complementa el [análisis de riesgos](analisis_riesgos.md) (R4, R13 y R14) y la [evaluación de vulnerabilidades](evaluacion_vulnerabilidades.md).

## 1. Topología y dónde se aplica cada control

Los dos nodos (la PC y la laptop de Luis) son equipos **Windows** con Docker Desktop. Los **servidores Linux** del sistema son los contenedores Debian donde corre PostgreSQL. Por eso el endurecimiento de Linux se aplica a esos contenedores, y los controles de red se reparten así:

```
 Integrantes (Tailscale)            Nodo A (Windows)                    Nodo B (Windows)
 ┌────────────────────┐   ACL     ┌──────────────────────────┐  TLS   ┌──────────────────────────┐
 │ Osvaldo · Raúl     │──────────▶│ Firewall de Windows       │◀──────▶│ Firewall de Windows       │
 │ (solo puertos      │ Tailscale │  └ Docker: primario impar │        │  └ Docker: primario par   │
 │  permitidos)       │           │           réplica par     │        │           réplica impar   │
 └────────────────────┘           │  └ bastión SSH (llaves)   │        └──────────────────────────┘
                                  │  └ Suricata (IDS)         │
                                  └──────────────────────────┘
```

| Control | Capa | Dónde | Estado |
| --- | --- | --- | --- |
| Endurecimiento de los servidores Linux | Contenedores de PostgreSQL | `docker-compose.yml` | ✅ Probado |
| SSH solo con llaves | Bastión | `seguridad/bastion/` | ✅ Probado |
| Firewall del bastión e IPS (fail2ban) | Bastión | `seguridad/bastion/entrada.sh`, `jail.local` | ✅ Probado |
| Detector de intrusiones | Red de Docker de los nodos | Suricata con `seguridad/ids/bankdoit.rules` | ✅ Probado |
| ACL de la VPN (acceso autorizado) | Tailscale | Consola de Tailscale | Lo aplica Luis (§6) |
| Firewall de los equipos | Windows | Firewall de Windows | Lo aplica Luis (§6) |

## 2. Endurecimiento de los servidores Linux (contenedores)

| Medida | Cómo |
| --- | --- |
| Mínimo privilegio en el kernel | `cap_drop: ALL` y solo `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID` y `SETGID`, que son las que usan el arranque y `20_acceso_api.sh`. Ni root dentro del contenedor puede tocar la red ni montar sistemas de archivos |
| Sin escalar privilegios | `no-new-privileges:true`: ningún binario setuid puede ganar permisos |
| Límite de procesos | `pids_limit: 512` contra *fork bombs* |
| Servicio sin root | PostgreSQL corre como `postgres`; las réplicas arrancan directamente como `postgres`; la API como uid 10001 con sistema de archivos de solo lectura (#89) |
| Superficie mínima | Los nodos no tienen servidor SSH. Solo exponen el 5432 en la red interna (#99), publicado en `127.0.0.1` o en la IP de Tailscale, nunca en todas las interfaces |
| Comunicaciones | TLS 1.3 obligatorio (`hostssl`, #77 y #99); contraseñas SCRAM; `pg_hba.conf` por rol y subred |
| Integridad y disponibilidad | Respaldos firmados con PITR y copia externa (#76, #100); réplica síncrona en el otro equipo |

En los equipos Windows se recomienda además: **BitLocker**, actualizaciones automáticas y usar Docker con una cuenta sin privilegios de administrador para el trabajo diario.

## 3. Acceso remoto: bastión SSH con llaves

El bastión es **la única puerta de administración remota**. Los nodos no aceptan SSH. Desde el bastión se administran con `psql` y `pg_isready`, que usan TLS y validan el certificado de los nodos.

`seguridad/bastion/sshd_config`:
- **Solo llaves Ed25519** (`AuthenticationMethods publickey`, sin contraseñas ni teclado interactivo).
- **Sin root** (`PermitRootLogin no`) y solo el usuario `admin` (`AllowUsers`).
- **Sin reenvíos:** ni de puertos, ni de agente, ni X11, ni túneles.
- **Límites:** `MaxAuthTries 3`, `LoginGraceTime 20` y `MaxStartups`.
- **Solo algoritmos modernos** (curve25519, ChaCha20/AES-GCM, ETM).

La llave del administrador se genera en cada equipo (`seguridad\llaves_ssh\admin`, ignorada por Git y legible solo por su dueño). Al bastión solo se le monta la **pública**.

```powershell
cd database\distribuido
docker compose -f seguridad\compose.yaml up -d --build
ssh -i seguridad\llaves_ssh\admin -p 2222 admin@127.0.0.1
```

## 4. Firewall e IPS

- **Firewall (iptables) del bastión:**
  - política de entrada `DROP`
  - se permiten solo las conexiones establecidas y el SSH desde el origen autorizado (`SSH_PERMITIDO`; por omisión, el equipo anfitrión)
  - todo lo demás se descarta y se cuenta
- **fail2ban:** con 3 intentos fallidos en 10 minutos bloquea el origen por 10 minutos en el firewall. Desbloqueo manual: `docker exec bastion fail2ban-client unban <IP>`.
- **pg_hba.conf** funciona como lista de control de acceso de PostgreSQL: cada rol, solo desde su subred y solo con TLS.

## 5. Detector de intrusiones (Suricata)

Suricata 7.0.17 vigila **todo el tráfico del puente de la red de Docker** de los nodos con reglas propias, una por riesgo del análisis:

| Regla | Detecta | Riesgo |
| --- | --- | --- |
| 9000001 | Conexión a PostgreSQL **sin TLS** (mensaje de inicio en claro) | R3 |
| 9000002 | **Escaneo de puertos** (30 o más intentos de conexión en 10 s desde un mismo origen) | Reconocimiento |
| 9000003 | **Ráfaga de conexiones SSH** al bastión | Fuerza bruta |
| 9000004 | Intento de entrar como **superusuario `postgres`** desde la red | Escalada |

Las alertas quedan en `seguridad\registros\eve.json` (JSON, una por línea) y `fast.log`. Para verlas en vivo: `Get-Content seguridad\registros\fast.log -Wait`.

## 6. Pasos en los equipos reales (Luis)

### 6.1 ACL de Tailscale: acceso autorizado por VPN

En la consola de Tailscale:

1. En **Machines**, a la PC y a la laptop: **⋯ → Edit ACL tags → `tag:nodo`**.
2. En **Access controls**, reemplazar las reglas por estas. Si ya existe `nodeAttrs` del Funnel (#105), se conserva:

```json
{
  "tagOwners": { "tag:nodo": ["autogroup:admin"] },
  "acls": [
    // Los nodos entre sí: replicación, catálogo y monitoreo.
    { "action": "accept", "src": ["tag:nodo"], "dst": ["tag:nodo:5441-5452"] },
    // Integrantes del equipo: PostgreSQL de los nodos y la API por HTTPS.
    { "action": "accept", "src": ["autogroup:member"], "dst": ["tag:nodo:5441,5442,5451,5452,443"] }
  ],
  "nodeAttrs": [{ "target": ["autogroup:member"], "attr": ["funnel"] }],
  "tests": [
    { "src": "autogroup:member", "accept": ["tag:nodo:5441"], "deny": ["tag:nodo:445", "tag:nodo:3389"] }
  ]
}
```

Tailscale comprueba los `tests` al guardar. Cualquier puerto que no esté en la lista (por ejemplo carpetas compartidas 445 o escritorio remoto 3389) queda **bloqueado por la VPN**, aunque Windows lo tenga abierto.

**Comprobación** desde la computadora de Osvaldo:
```powershell
Test-NetConnection 100.99.43.35 -Port 5441   # True: permitido por la ACL
Test-NetConnection 100.99.43.35 -Port 445    # False: bloqueado por la ACL
```

### 6.2 Firewall de Windows

En cada equipo, en PowerShell **como administrador**:

```powershell
New-NetFirewallRule -DisplayName 'BANKDOIT PostgreSQL (Tailscale)' -Direction Inbound -Action Allow -Protocol TCP `
    -LocalPort 5441,5442,5451,5452 -RemoteAddress 100.64.0.0/10 -Profile Any
Get-NetFirewallRule -DisplayName '*Docker*' | Where-Object Direction -eq Inbound | Get-NetFirewallAddressFilter
```

El segundo comando muestra si Docker Desktop instaló reglas propias que permiten conexiones desde cualquier dirección. Si es así, se limitan a la red de Tailscale con `Set-NetFirewallAddressFilter -RemoteAddress 100.64.0.0/10`. Para quitar la regla nueva: `Remove-NetFirewallRule -DisplayName 'BANKDOIT PostgreSQL (Tailscale)'`.

### 6.3 Actualizar los contenedores endurecidos

```powershell
cd bank-do-it\database\distribuido
git pull
docker compose --profile nodo-a up -d      # en la PC (en la laptop: --profile nodo-b)
```

Los datos se conservan. Opcional en la PC: `docker compose -f seguridad\compose.yaml up -d --build` para el bastión y Suricata (antes, generar la llave con `ssh-keygen -t ed25519 -f seguridad\llaves_ssh\admin`).

## 7. Verificación

`probar_endurecimiento.ps1` comprueba todo lo de las secciones 2 a 5 sobre la simulación:
- capacidades y usuario de cada nodo
- entrada con llave y rechazo de contraseña, root y llaves ajenas
- configuración de sshd
- firewall que descarta a un equipo no autorizado
- bloqueo y desbloqueo con fail2ban
- las cuatro alertas de Suricata provocadas por un contenedor "atacante" (nmap, `psql` sin TLS como `postgres` y ráfaga de SSH)
- que la administración legítima desde el bastión **no** genere alertas

Resultado en [evidencia_endurecimiento.md](../../database/distribuido/evidencia/evidencia_endurecimiento.md).
