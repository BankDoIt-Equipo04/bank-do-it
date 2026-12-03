# =====================================================================
# BANKDOIT · probar_endurecimiento.ps1  (#98)
# Sobre la simulación levantada y configurada, levanta el bastión SSH y
# Suricata (seguridad\compose.yaml) y comprueba:
#   1. Endurecimiento de los nodos: capacidades mínimas, sin escalar
#      privilegios, límite de procesos, PostgreSQL como usuario postgres,
#      sin servidor SSH y puertos solo en 127.0.0.1.
#   2. SSH con llaves: entra el administrador con su llave y administra los
#      nodos; se rechazan contraseñas y root; configuración de sshd.
#   3. Firewall del bastión: SSH solo desde el origen permitido; un equipo
#      de la red no autorizado queda descartado.
#   4. fail2ban: tras intentos fallidos bloquea el origen (IPS) y se
#      desbloquea.
#   5. Suricata: alertas ante un escaneo de puertos, una conexión a
#      PostgreSQL sin TLS, un intento como superusuario y una ráfaga SSH.
# El acceso por VPN (ACL de Tailscale) se comprueba en los equipos reales:
# ver docs/seguridad/endurecimiento.md.
# Evidencia: evidencia\evidencia_endurecimiento.md
# =====================================================================
param([switch]$Apagar)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$RED = "${PROYECTO}_default"
$NODOS = 'nodo-a-primario-impar', 'nodo-a-replica-par', 'nodo-b-primario-par', 'nodo-b-replica-impar' | ForEach-Object { "$P$_" }
$BASTION = "${P}bastion"; $IDS = "${P}ids"; $NMAP = 'bankdoit-nmap:temporal'
$SSH = 'C:\Windows\System32\OpenSSH\ssh.exe'
$LLAVE = Join-Path $PSScriptRoot 'seguridad\llaves_ssh\admin'
$EVE = Join-Path $PSScriptRoot 'seguridad\registros\eve.json'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Ssh([string]$Usuario, [string[]]$Extra, [string]$Comando = 'true') {
    $o = @('-p', '2222', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'ConnectTimeout=6', '-o', 'BatchMode=yes', '-o', 'LogLevel=ERROR')
    $s = & $SSH @o @Extra "$Usuario@127.0.0.1" $Comando 2>&1 | ForEach-Object { "$_" }
    $script:codigoSsh = $LASTEXITCODE
    ($s -join ' ').Trim()
}
function Invoke-Atacante([string]$Comando) {
    docker run --rm --network $RED --name "${P}atacante" $NMAP bash -c $Comando 2>&1 | ForEach-Object { "$_" }
}

# ------------------------------------------------------- preparación
if (-not (Test-Path $LLAVE)) {
    & C:\Windows\System32\OpenSSH\ssh-keygen.exe -q -t ed25519 -N '""' -C 'admin-bankdoit' -f $LLAVE
    icacls $LLAVE /inheritance:r /grant:r "${env:USERNAME}:(R,W)" | Out-Null
}
if (-not (docker image ls -q $NMAP)) {
    "FROM postgres:16.4`nRUN apt-get update && apt-get install -y --no-install-recommends nmap && rm -rf /var/lib/apt/lists/*" | docker build -q -t $NMAP - | Out-Null
}
$id = docker network inspect -f '{{.Id}}' $RED
$env:IDS_INTERFAZ = "br-$($id.Substring(0, 12))"
$env:RED_DATOS = $RED
$env:BANKDOIT_PREFIJO = $P
docker compose -f seguridad\compose.yaml up -d --build 2>&1 | Out-Null
for ($i = 0; $i -lt 30; $i++) { Start-Sleep 2; if ((docker logs $IDS 2>&1 | Out-String) -match 'Engine started') { break } }
$inicio = (Get-Date).ToUniversalTime()

# ------------------------------------------------ 1. nodos
Titulo 'Endurecimiento de los contenedores de PostgreSQL'
foreach ($n in $NODOS) {
    $h = docker inspect $n --format '{{json .HostConfig}}' | ConvertFrom-Json
    $caps = @($h.CapAdd)
    $ok = ($h.CapDrop -contains 'ALL') -and $caps.Count -le 5 -and ($h.SecurityOpt -contains 'no-new-privileges:true') -and $h.PidsLimit -eq 512
    $uid = "$(docker exec $n awk '/^Uid:/ {print $2}' /proc/1/status)".Trim()
    $usuario = "$(docker exec $n getent passwd $uid)".Split(':')[0]
    Verificar ($ok -and $usuario -eq 'postgres') 'Nodos' "$($n -replace "^$P", ''): capacidades mínimas, sin escalar privilegios, límite de procesos, PostgreSQL como postgres" "cap_drop ALL + $($caps -join ',' -replace 'CAP_', '') · no-new-privileges · pids $($h.PidsLimit) · proceso 1 = $usuario"
}
# mknod necesita CAP_MKNOD, que Docker da por omisión y aquí se quitó.
$negado = "$(docker exec $NODOS[0] sh -c 'mknod /tmp/dispositivo c 1 3 2>&1; rm -f /tmp/dispositivo' 2>&1)".Trim()
Verificar ($negado -match 'Operation not permitted') 'Nodos' 'Ni root dentro del contenedor puede crear dispositivos (sin CAP_MKNOD)' $negado
$sshd = "$(docker exec $NODOS[0] sh -c 'command -v sshd || echo ninguno')".Trim()
Verificar ($sshd -eq 'ninguno') 'Nodos' 'Los nodos no tienen servidor SSH (se administran por el bastión o docker exec)' $sshd
$puertos = @($NODOS | ForEach-Object { "$(docker port $_ 5432 2>$null)".Trim() })
Verificar (-not ($puertos | Where-Object { $_ -notlike '127.0.0.1:*' })) 'Nodos' 'PostgreSQL publicado solo en 127.0.0.1 (en los equipos reales, en la IP de Tailscale)' ($puertos -join ', ')

# ------------------------------------------------ 2. SSH
Titulo 'Bastión: SSH solo con llaves'
$r = Invoke-Ssh admin @('-i', $LLAVE) 'whoami; pg_isready -h nodo-a-primario-impar -p 5432; pg_isready -h nodo-b-primario-par -p 5432'
Verificar ($script:codigoSsh -eq 0 -and $r -match 'admin' -and $r -match 'nodo-b-primario-par:5432 - accepting') 'SSH' 'El administrador entra con su llave y llega a los nodos' $r
$r = Invoke-Ssh admin @('-o', 'PreferredAuthentications=password,keyboard-interactive', '-o', 'PubkeyAuthentication=no')
Verificar ($script:codigoSsh -ne 0 -and $r -match 'publickey') 'SSH' 'Con contraseña no se puede entrar' $r
$r = Invoke-Ssh root @('-i', $LLAVE)
Verificar ($script:codigoSsh -ne 0) 'SSH' 'root no puede entrar ni con la llave' $r
$otra = Join-Path $env:TEMP "bankdoit_llave_ajena_$(Get-Random)"
& C:\Windows\System32\OpenSSH\ssh-keygen.exe -q -t ed25519 -N '""' -f $otra
icacls $otra /inheritance:r /grant:r "${env:USERNAME}:(R,W)" | Out-Null
$r = Invoke-Ssh admin @('-i', $otra)
Verificar ($script:codigoSsh -ne 0) 'SSH' 'Una llave que no está autorizada se rechaza' $r
Remove-Item "$otra*" -Force
$config = "$(docker exec $BASTION sshd -T 2>$null)"
$claves = 'passwordauthentication no', 'permitrootlogin no', 'kbdinteractiveauthentication no', 'x11forwarding no', 'allowtcpforwarding no', 'maxauthtries 3', 'authenticationmethods publickey'
$faltan = @($claves | Where-Object { $config -notmatch [regex]::Escape($_) })
Verificar ($faltan.Count -eq 0) 'SSH' 'Configuración efectiva de sshd (sshd -T)' "$($claves -join ' · ')$(if ($faltan) { " · FALTAN: $($faltan -join ', ')" })"
$kex = ([regex]::Match($config, '(?<![a-z])kexalgorithms (\S+)')).Groups[1].Value
Verificar ($kex -and $kex -notmatch 'sha1|group1|group14') 'SSH' 'Solo algoritmos modernos' "kex $kex"

# ------------------------------------------------ 3. firewall
Titulo 'Firewall del bastión'
$reglas = "$(docker exec $BASTION iptables -S INPUT)"
Verificar ($reglas -match '-P INPUT DROP' -and $reglas -match '--dport 22 -m conntrack --ctstate NEW -j ACCEPT') 'Firewall' 'Política por omisión DROP y SSH solo desde el origen permitido' (($reglas -split '(?=-A |-P )' | Where-Object { $_ -match '22|INPUT DROP' }) -join ' | ')
$antes = [int]((docker exec $BASTION iptables -L INPUT -v -n -x | Select-String 'bankdoit-descartado' | ForEach-Object { ($_ -split '\s+' | Where-Object { $_ })[0] }) | Select-Object -First 1)
# Comillas sencillas dentro del comando: PowerShell 5.1 quita las dobles al pasarlo a docker.
$intento = (Invoke-Atacante 'timeout -s KILL 4 bash -c ''exec 3<>/dev/tcp/bastion/22'' 2>/dev/null && echo abierto || echo sin_respuesta') -join ''
$despues = [int]((docker exec $BASTION iptables -L INPUT -v -n -x | Select-String 'bankdoit-descartado' | ForEach-Object { ($_ -split '\s+' | Where-Object { $_ })[0] }) | Select-Object -First 1)
Verificar ($intento -match 'sin_respuesta' -and $despues -gt $antes) 'Firewall' 'Un equipo de la red que no es el administrador no llega al SSH (paquetes descartados)' "$intento · descartados $antes -> $despues"

# ------------------------------------------------ 4. fail2ban
Titulo 'fail2ban (prevención de intrusiones)'
docker exec $BASTION fail2ban-client unban --all 2>&1 | Out-Null
foreach ($u in 'intruso', 'oracle', 'test', 'pi') { Invoke-Ssh $u @('-o', 'PubkeyAuthentication=no') | Out-Null }
Start-Sleep 4
$estado = "$(docker exec $BASTION fail2ban-client status sshd)"
$bloqueadas = ([regex]::Match($estado, 'Banned IP list:\s*(.*)$')).Groups[1].Value.Trim()
Verificar ($bloqueadas -match '\d+\.\d+\.\d+\.\d+') 'fail2ban' 'Tras 4 intentos con usuarios inválidos, el origen queda bloqueado' "IP bloqueadas: $bloqueadas"
$r = Invoke-Ssh admin @('-i', $LLAVE)
Verificar ($script:codigoSsh -ne 0) 'fail2ban' 'Mientras está bloqueado no entra ni con la llave correcta' $(if ($r) { $r } else { 'sin respuesta' })
docker exec $BASTION fail2ban-client unban --all 2>&1 | Out-Null
$r = Invoke-Ssh admin @('-i', $LLAVE) 'whoami'
Verificar ($script:codigoSsh -eq 0 -and $r -eq 'admin') 'fail2ban' 'Al desbloquearlo (fail2ban-client unban) vuelve a entrar' $r

# ------------------------------------------------ 5. Suricata
Titulo 'Detector de intrusiones (Suricata)'
Invoke-Atacante "nmap -sT -Pn -T4 -p 1-1000 --max-retries 0 nodo-a-primario-impar > /dev/null 2>&1; echo escaneo" | Out-Null
Invoke-Atacante "PGCONNECT_TIMEOUT=5 psql 'host=nodo-a-primario-impar dbname=bankdoit user=postgres sslmode=disable' -c 'select 1' 2>&1 | head -1" | Out-Null
Invoke-Atacante 'for i in 1 2 3 4 5 6 7 8; do timeout -s KILL 1 bash -c ''exec 3<>/dev/tcp/bastion/22'' 2>/dev/null; done; echo rafaga' | Out-Null
Start-Sleep 8
$alertas = @()
if (Test-Path $EVE) {
    $alertas = @(Get-Content $EVE | Where-Object { $_ -match '"event_type":"alert"' } | ForEach-Object { $_ | ConvertFrom-Json } |
        Where-Object { [datetime]::Parse($_.timestamp).ToUniversalTime() -ge $inicio.AddSeconds(-5) })
}
$porRegla = $alertas | Group-Object { $_.alert.signature_id }
function Get-Alerta($sid) { $porRegla | Where-Object Name -eq "$sid" | Select-Object -First 1 }
foreach ($regla in @(
    @{ sid = 9000002; texto = 'Escaneo de puertos con nmap' },
    @{ sid = 9000001; texto = 'Conexión a PostgreSQL sin TLS' },
    @{ sid = 9000004; texto = 'Intento de entrar como superusuario postgres' },
    @{ sid = 9000003; texto = 'Ráfaga de conexiones SSH al bastión' })) {
    $g = Get-Alerta $regla.sid
    $ejemplo = if ($g) { $g.Group[0] } else { $null }
    Verificar ($g) 'Suricata' "Alerta: $($regla.texto)" $(if ($ejemplo) { "$($g.Count)× «$($ejemplo.alert.signature)» de $($ejemplo.src_ip) a $($ejemplo.dest_ip):$($ejemplo.dest_port)" } else { 'sin alerta' })
}

$ipBastion = "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $BASTION)".Trim()
$delBastion = @($alertas | Where-Object { $_.alert.signature_id -eq 9000001 -and $_.src_ip -eq $ipBastion }).Count
Verificar ($delBastion -eq 0) 'Suricata' 'La administración legítima desde el bastión usa TLS y no genera alertas' "$delBastion alertas desde el bastión ($ipBastion)"

if ($Apagar) { docker compose -f seguridad\compose.yaml down 2>&1 | Out-Null }

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: endurecimiento, SSH con llaves, firewall y detección de intrusiones (#98)')
$md.Add('')
$md.Add("Generado por ``database/distribuido/probar_endurecimiento.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``), con el bastión y Suricata de ``seguridad/compose.yaml``. Documento: [docs/seguridad/endurecimiento.md](../../../docs/seguridad/endurecimiento.md).")
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add('')
$md.Add('Alertas de Suricata durante la prueba (eve.json):')
$md.Add('')
$md.Add('| Hora (UTC) | Regla | Origen | Destino |')
$md.Add('| --- | --- | --- | --- |')
foreach ($g in $porRegla) { $a = $g.Group[0]; $md.Add("| $($a.timestamp.Substring(11, 8)) | $($a.alert.signature_id) $($a.alert.signature) ($($g.Count)×) | $($a.src_ip) | $($a.dest_ip):$($a.dest_port) |") }
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'evidencia\evidencia_endurecimiento.md'), $md, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
