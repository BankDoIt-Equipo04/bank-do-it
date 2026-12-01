# =====================================================================
# BANKDOIT · probar_trafico.ps1  (#77)
# Captura el tráfico de PostgreSQL con tcpdump y lo analiza con tshark
# (Wireshark) para demostrar qué viaja cifrado con TLS:
#   - API -> base (bankdoit_api con verify-full)
#   - replicación física primario -> réplica
#   - suscripción del catálogo (replicación lógica)
#   - exportador de Prometheus, si está encendido
# En cada conexión se envía una marca reconocible; si la conexión va
# cifrada, la marca no aparece en los paquetes.
#
# Fase 1 captura la configuración que está aplicada. Fase 2 aplica
# 20_acceso_api.sh (replicación, catálogo y administración solo con TLS)
# y vuelve a capturar: las conexiones sin TLS deben ser rechazadas.
#
# Requisitos: instalación levantada (levantar_y_probar.ps1 +
# configurar_acceso_api.ps1) y Wireshark instalado (solo se usa tshark
# para leer las capturas; no hace falta Npcap). tcpdump corre en un
# contenedor temporal que comparte la red del primario impar; su imagen
# (bankdoit-captura:temporal, postgres:16.4 + tcpdump de Debian) se borra
# al terminar salvo con -ConservarImagen.
# Capturas: .\capturas\*.pcap (fuera del repositorio; ábrelas con
# Wireshark). Evidencia: evidencia\evidencia_trafico.md
# =====================================================================
param([switch]$ConservarImagen)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$A = "${P}nodo-a-primario-impar"; $RB = "${P}nodo-b-replica-impar"; $B = "${P}nodo-b-primario-par"
$cfg = @{}
Get-Content .env | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$puertoA = if ($env:PUERTO_A_PRIMARIO) { $env:PUERTO_A_PRIMARIO } else { '5441' }
$TSHARK = 'C:\Program Files\Wireshark\tshark.exe'
$IMAGEN = 'bankdoit-captura:temporal'
$py = '.\cliente\.venv\Scripts\python.exe'
$ca = (Resolve-Path certs\ca.crt).Path -replace '\\', '/'
$capturas = Join-Path $PSScriptRoot 'capturas'
New-Item -ItemType Directory -Force $capturas | Out-Null
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]
$conexiones = @{}

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Q($c, $sql) {
    $s = docker exec $c psql -U bankdoit -d bankdoit -tAqX -c $sql 2>&1
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Send-Trafico($usuario, $clave, $sslmode, $marca) {
    $env:PGPASSWORD = $clave
    $extra = if ($sslmode -like 'verify*') { @('--ca', $ca) } else { @() }
    $r = & $py .\cliente\trafico_tls.py --puerto $puertoA --usuario $usuario --sslmode $sslmode --marca $marca @extra 2>&1 | Select-Object -Last 1
    Remove-Item Env:PGPASSWORD
    "$r" | ConvertFrom-Json
}
function ConvertTo-Hex($texto) { ([Text.Encoding]::ASCII.GetBytes($texto) | ForEach-Object { '{0:x2}' -f $_ }) -join ':' }
function Find-Marca($pcap, $marca) {
    @(& $TSHARK -r $pcap -Y "frame contains $(ConvertTo-Hex $marca)" -T fields -e tcp.stream 2>$null | Sort-Object -Unique)
}

# Conversaciones de la captura: quién es el cliente y si va cifrada.
function Get-Conversaciones($pcap) {
    $flujos = @{}
    $lineas = & $TSHARK -r $pcap -T fields -E separator='|' -e tcp.stream -e ip.src -e tcp.srcport -e ip.dst -e tcp.dstport -e frame.protocols 2>$null
    foreach ($l in $lineas) {
        $c = $l -split '\|'
        if ($c.Count -lt 6) { continue }
        $id = $c[0]
        if (-not $flujos.ContainsKey($id)) {
            $cliente = if ($c[2] -eq '5432') { $c[3] } else { $c[1] }
            $flujos[$id] = [pscustomobject]@{ Flujo = [int]$id; Cliente = $cliente; Paquetes = 0; Tls = 0; PgsqlClaro = 0 }
        }
        $f = $flujos[$id]; $f.Paquetes++
        if ($c[5] -match ':tls') { $f.Tls++ } elseif ($c[5] -match ':pgsql') { $f.PgsqlClaro++ }
    }
    @($flujos.Values | Sort-Object Flujo)
}
function Get-Papel($ip) {
    if ($conexiones.ContainsKey($ip)) { return $conexiones[$ip] }
    "cliente $ip"
}

function Invoke-Fase($fase) {
    $pcap = Join-Path $capturas "trafico_$fase.pcap"
    Remove-Item $pcap -ErrorAction SilentlyContinue
    docker rm -f "${P}captura" 2>$null | Out-Null
    docker run -d --rm --name "${P}captura" --net "container:$A" --cap-add NET_RAW --cap-add NET_ADMIN `
        -v "${capturas}:/cap" $IMAGEN tcpdump -i any -U -Z root -s 0 -w "/cap/trafico_$fase.pcap" tcp port 5432 | Out-Null
    Start-Sleep 3

    $r = @{}
    $r.api = Send-Trafico 'bankdoit_api' $cfg.BANKDOIT_API_PASSWORD 'verify-full' "MARCA_API_$fase"
    $r.api_claro = Send-Trafico 'bankdoit_api' $cfg.BANKDOIT_API_PASSWORD 'disable' "MARCA_APICLARO_$fase"
    $r.admin_claro = Send-Trafico $cfg.POSTGRES_USER $cfg.POSTGRES_PASSWORD 'disable' "MARCA_ADMIN_$fase"
    $r.replicador_claro = Send-Trafico 'replicador' $cfg.REPLICADOR_PASSWORD 'disable' "MARCA_REPLICADOR_$fase"
    # Replicación física (tabla de prueba) y lógica (equipo del catálogo).
    Q $A "CREATE TABLE IF NOT EXISTS prueba_trafico_tls (marca text); INSERT INTO prueba_trafico_tls VALUES ('MARCA_REPLICA_$fase'); INSERT INTO equipo (deporte_id, nombre) VALUES (1, 'MARCA_LOGICA_$fase')" | Out-Null
    $r.replica = $false; $r.logica = $false
    for ($i = 0; $i -lt 15 -and -not ($r.replica -and $r.logica); $i++) {
        Start-Sleep 1
        $r.replica = (Q $RB "SELECT count(*) FROM prueba_trafico_tls WHERE marca = 'MARCA_REPLICA_$fase'") -eq '1'
        $r.logica = (Q $B "SELECT count(*) FROM equipo WHERE nombre = 'MARCA_LOGICA_$fase'") -eq '1'
    }
    Q $A "DELETE FROM equipo WHERE nombre = 'MARCA_LOGICA_$fase'; DROP TABLE prueba_trafico_tls" | Out-Null
    Start-Sleep 3
    docker stop "${P}captura" | Out-Null
    Start-Sleep 1
    $r.pcap = $pcap
    $r.conversaciones = Get-Conversaciones $pcap
    $r.marcas = @{}
    foreach ($m in 'API', 'APICLARO', 'ADMIN', 'REPLICADOR', 'REPLICA', 'LOGICA') { $r.marcas[$m] = @(Find-Marca $pcap "MARCA_${m}_$fase") }
    $r.ssl = Q $A "SELECT string_agg(coalesce(usename, '?') || '@' || coalesce(host(client_addr), 'local') || '=' || CASE WHEN s.ssl THEN s.version ELSE 'SIN TLS' END, '; ' ORDER BY usename, client_addr) FROM pg_stat_activity a JOIN pg_stat_ssl s USING (pid) WHERE client_addr IS NOT NULL"
    $r
}

if (-not (Test-Path $TSHARK)) { Write-Host 'Falta Wireshark (tshark.exe).' -ForegroundColor Red; exit 1 }
if (-not (docker image ls -q $IMAGEN)) {
    Write-Host "Preparando $IMAGEN (postgres:16.4 + tcpdump de los repositorios oficiales de Debian)..."
    "FROM postgres:16.4`nRUN apt-get update && apt-get install -y --no-install-recommends tcpdump && rm -rf /var/lib/apt/lists/*" | docker build -q -t $IMAGEN - | Out-Null
}
foreach ($n in $A, $RB, $B, "${P}nodo-a-replica-par", "${P}exporter-a-primario-impar") {
    $ip = docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $n 2>$null
    if ($ip) { $conexiones["$ip".Trim()] = ($n -replace "^$P", '') }
}
$subred = "$(docker network inspect "${PROYECTO}_default" -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>$null)".Trim()
if ($subred -match '^(\d+\.\d+\.\d+)\.\d+/') { $conexiones["$($Matches[1]).1"] = 'equipo anfitrión (API / administración)' }

try {
    # --------------------------------------------- fase 1: configuración aplicada
    Titulo 'Fase 1: configuración aplicada'
    $hba1 = Q $A "SELECT string_agg(type || ' ' || array_to_string(user_name, ','), '; ' ORDER BY line_number) FROM pg_hba_file_rules WHERE type LIKE 'host%' AND user_name && ARRAY['replicador', '$($cfg.POSTGRES_USER)']"
    $f1 = Invoke-Fase 'fase1'
    Verificar ($f1.api.conecto -and $f1.api.tls -match 'TLS') 'Fase 1' 'La API se conecta con TLS verify-full' "$($f1.api.tls)"
    Verificar ($f1.marcas.API.Count -eq 0) 'Fase 1' 'La consulta de la API no aparece en claro en la captura' "$($f1.marcas.API.Count) paquetes con la marca"
    Verificar (-not $f1.api_claro.conecto) 'Fase 1' 'La API sin TLS es rechazada' "$($f1.api_claro.error)"
    Verificar ($f1.replica -and $f1.marcas.REPLICA.Count -eq 0) 'Fase 1' 'La replicación física llega a la réplica y va cifrada' "réplica=$($f1.replica), $($f1.marcas.REPLICA.Count) paquetes con la marca en claro"
    Verificar ($f1.logica -and $f1.marcas.LOGICA.Count -eq 0) 'Fase 1' 'La suscripción del catálogo llega al fragmento par y va cifrada' "par=$($f1.logica), $($f1.marcas.LOGICA.Count) paquetes con la marca en claro"
    $hallazgo = $f1.admin_claro.conecto -or $f1.replicador_claro.conecto
    Write-Host ("Hallazgo: administración sin TLS {0}; replicador sin TLS {1}" -f $(if ($f1.admin_claro.conecto) { "ACEPTADA (marca visible en $($f1.marcas.ADMIN.Count) paquetes)" } else { 'rechazada' }), $(if ($f1.replicador_claro.conecto) { 'ACEPTADA' } else { 'rechazada' })) -ForegroundColor $(if ($hallazgo) { 'Yellow' } else { 'Green' })

    # --------------------------------------------- fase 2: TLS obligatorio
    Titulo 'Fase 2: TLS obligatorio para todas las conexiones por red'
    foreach ($c in $A, $B, $RB, "${P}nodo-a-replica-par") { docker exec $c bash /scripts/20_acceso_api.sh 2>&1 | Out-Null }
    $hba2 = Q $A "SELECT string_agg(type || ' ' || array_to_string(user_name, ','), '; ' ORDER BY line_number) FROM pg_hba_file_rules WHERE type LIKE 'host%' AND user_name && ARRAY['replicador', '$($cfg.POSTGRES_USER)']"
    Verificar ($hba2 -notmatch '(^|; )host ') 'Fase 2' 'pg_hba: replicador y administración solo con hostssl' $hba2
    $f2 = Invoke-Fase 'fase2'
    Verificar ($f2.api.conecto -and $f2.marcas.API.Count -eq 0) 'Fase 2' 'La API sigue funcionando con TLS y sin datos en claro' "$($f2.api.tls)"
    Verificar (-not $f2.admin_claro.conecto) 'Fase 2' 'La administración sin TLS ahora es rechazada' "$($f2.admin_claro.error)"
    Verificar ($f2.marcas.ADMIN.Count -eq 0) 'Fase 2' 'La consulta del administrador ya no aparece en claro' "$($f2.marcas.ADMIN.Count) paquetes con la marca"
    Verificar (-not $f2.replicador_claro.conecto) 'Fase 2' 'El replicador sin TLS es rechazado' "$($f2.replicador_claro.error)"
    Verificar ($f2.replica -and $f2.marcas.REPLICA.Count -eq 0) 'Fase 2' 'La replicación física sigue llegando, cifrada' "réplica=$($f2.replica)"
    Verificar ($f2.logica -and $f2.marcas.LOGICA.Count -eq 0) 'Fase 2' 'La suscripción del catálogo sigue llegando, cifrada' "par=$($f2.logica)"
    $todas = @($f2.conversaciones | Where-Object { $_.PgsqlClaro -gt 0 -and $_.Tls -eq 0 })
    $aceptadasClaro = @($todas | Where-Object { $_.Paquetes -gt 12 })
    Verificar ($aceptadasClaro.Count -eq 0) 'Fase 2' 'Ninguna sesión de PostgreSQL completa viaja en claro (solo los intentos rechazados)' "$($todas.Count) intentos sin TLS, todos rechazados"
    Verificar ($f2.ssl -notmatch 'SIN TLS') 'Fase 2' 'Todas las conexiones por red activas en el primario usan TLS (pg_stat_ssl)' $f2.ssl
} finally {
    docker rm -f "${P}captura" 2>$null | Out-Null
    if (-not $ConservarImagen) { docker image rm $IMAGEN 2>$null | Out-Null }
}

# ------------------------------------------------------- evidencia
function Add-Tabla($md, $fase) {
    $md.Add('| Flujo | Cliente | Paquetes | Paquetes TLS | Mensajes PostgreSQL en claro | Lectura |')
    $md.Add('| --- | --- | --- | --- | --- | --- |')
    foreach ($c in $fase.conversaciones) {
        $lectura = if ($c.Tls -gt 0) { 'cifrado con TLS' } elseif ($c.PgsqlClaro -gt 0 -and $c.Paquetes -le 12) { 'intento sin TLS, rechazado' } elseif ($c.PgsqlClaro -gt 0) { '**EN CLARO**' } else { 'solo TCP' }
        $md.Add("| $($c.Flujo) | $(Get-Papel $c.Cliente) | $($c.Paquetes) | $($c.Tls) | $($c.PgsqlClaro) | $lectura |")
    }
}
function Add-Marcas($md, $fase) {
    $md.Add('| Conexión | Resultado | Paquetes con la marca en claro |')
    $md.Add('| --- | --- | --- |')
    $md.Add("| API ``bankdoit_api`` con ``verify-full`` | $(if ($fase.api.conecto) { "conectó ($($fase.api.tls))" } else { 'rechazada' }) | $($fase.marcas.API.Count) |")
    $md.Add("| API ``bankdoit_api`` con ``sslmode=disable`` | $(if ($fase.api_claro.conecto) { 'CONECTÓ' } else { 'rechazada' }) | $($fase.marcas.APICLARO.Count) |")
    $md.Add("| Administrador con ``sslmode=disable`` | $(if ($fase.admin_claro.conecto) { '**CONECTÓ sin cifrar**' } else { 'rechazada' }) | $($fase.marcas.ADMIN.Count) |")
    $md.Add("| ``replicador`` con ``sslmode=disable`` | $(if ($fase.replicador_claro.conecto) { '**CONECTÓ sin cifrar**' } else { 'rechazada' }) | $($fase.marcas.REPLICADOR.Count) |")
    $md.Add("| Replicación física (fila nueva en la réplica del Nodo B) | $(if ($fase.replica) { 'llegó' } else { 'no llegó' }) | $($fase.marcas.REPLICA.Count) |")
    $md.Add("| Suscripción del catálogo (equipo nuevo en el fragmento par) | $(if ($fase.logica) { 'llegó' } else { 'no llegó' }) | $($fase.marcas.LOGICA.Count) |")
}
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: captura de tráfico con tcpdump y Wireshark (#77)')
$md.Add('')
$md.Add("Generado por ``database/distribuido/probar_trafico.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``). tcpdump capturó el puerto 5432 en la red del primario impar; tshark (Wireshark) analizó las capturas.")
$md.Add('')
$md.Add('**Método:** cada conexión envía una marca de texto reconocible (por ejemplo `MARCA_API_fase1`). Si la conexión va cifrada, la marca no aparece en ningún paquete; si va en claro, Wireshark la muestra tal cual. Las capturas completas quedan en `database/distribuido/capturas/` (fuera del repositorio porque incluyen el intercambio de autenticación) para abrirlas con Wireshark.')
$md.Add('')
$md.Add('## Fase 1: configuración que estaba aplicada')
$md.Add('')
$md.Add("Reglas de ``pg_hba.conf`` para el replicador y el administrador: ``$hba1``")
$md.Add('')
Add-Marcas $md $f1
$md.Add('')
Add-Tabla $md $f1
$md.Add('')
$md.Add('**Hallazgo:** la API, la replicación física y la suscripción ya viajaban cifradas, pero solo porque los clientes usaban TLS por defecto (`sslmode=prefer`). Las reglas `host` aceptaban también conexiones sin cifrar del administrador y del replicador: la consulta del administrador apareció **en claro** en la captura, y un atacante en la red podría forzar una conexión sin TLS.')
$md.Add('')
$md.Add('## Fase 2: TLS obligatorio')
$md.Add('')
$md.Add('Corrección: `20_acceso_api.sh` usa `hostssl` para el replicador y el administrador, y agrega `hostnossl all all all reject`. Además, las réplicas nuevas (`replica.sh`) y la suscripción del catálogo (`suscribir_catalogo.sh`) se conectan con `sslmode=verify-ca`: exigen TLS y validan que el otro nodo tenga un certificado de nuestra CA.')
$md.Add('')
$md.Add("Reglas aplicadas: ``$hba2``")
$md.Add('')
Add-Marcas $md $f2
$md.Add('')
Add-Tabla $md $f2
$md.Add('')
$md.Add("Conexiones por red activas en el primario impar según ``pg_stat_ssl``: $($f2.ssl)")
$md.Add('')
$md.Add('## Comprobaciones')
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add('')
$md.Add('En el despliegue real entre la PC y la laptop de Luis, este tráfico viaja además dentro del túnel de Tailscale (WireGuard): una captura en la interfaz de red de los equipos solo muestra paquetes UDP de WireGuard.')
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'evidencia\evidencia_trafico.md'), $md, $utf8)

Write-Host ''
Write-Host "Capturas para abrir con Wireshark: $capturas"
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
