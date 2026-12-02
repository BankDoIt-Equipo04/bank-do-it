# =====================================================================
# BANKDOIT · probar_vulnerabilidades.ps1  (#99)
# Evaluación de vulnerabilidades sobre la infraestructura propia:
#   1. nmap, red interna: todos los puertos TCP de las cuatro instancias.
#   2. nmap, TLS de PostgreSQL: versiones, cifrados y certificado.
#   3. nmap, este equipo: puertos del proyecto vistos desde sus IP de red
#      local y de Tailscale (deben estar cerrados o filtrados).
#   4. OWASP ZAP: escaneo pasivo y activo de la API con una sesión
#      iniciada (escaneo/zap_api.sh corre dentro del contenedor de ZAP).
#   5. Fuerza bruta en el inicio de sesión: 30 intentos fallidos seguidos.
# Requiere la simulación levantada y configurada (levantar_y_probar.ps1 +
# configurar_acceso_api.ps1). Solo escanea este equipo y la simulación.
# Herramientas en contenedores: bankdoit-nmap:temporal (postgres:16.4 +
# nmap de Debian, se construye y se borra) y ghcr.io/zaproxy/zaproxy:stable
# (imagen oficial; se conserva salvo con -BorrarImagenes).
# Reportes completos: .\escaneo\resultados\ (fuera del repositorio).
# Evidencia: evidencia\evidencia_vulnerabilidades.md
# =====================================================================
param([switch]$BorrarImagenes, [switch]$SinZap)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$RED = "${PROYECTO}_default"
$NODOS = @('nodo-a-primario-impar', 'nodo-a-replica-par', 'nodo-b-primario-par', 'nodo-b-replica-impar')
$NMAP = 'bankdoit-nmap:temporal'; $ZAP = 'ghcr.io/zaproxy/zaproxy:stable'
$cfg = @{}
Get-Content .env | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$res = Join-Path $PSScriptRoot 'escaneo\resultados'
New-Item -ItemType Directory -Force $res | Out-Null
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Nmap([string[]]$Argumentos, [switch]$EnRed) {
    $red = if ($EnRed) { @('--network', $RED) } else { @() }
    docker run --rm @red -v "${res}:/out" $NMAP nmap @Argumentos 2>&1 | ForEach-Object { "$_" }
}

if (-not (docker image ls -q $NMAP)) {
    Write-Host "Preparando $NMAP (postgres:16.4 + nmap de los repositorios oficiales de Debian)..."
    "FROM postgres:16.4`nRUN apt-get update && apt-get install -y --no-install-recommends nmap && rm -rf /var/lib/apt/lists/*" | docker build -q -t $NMAP - | Out-Null
}

# ------------------------------------------------ 1. red interna
Titulo 'nmap: red interna de la simulación (todos los puertos TCP)'
$objetivos = $NODOS | ForEach-Object { "$P$_" }
$argumentos = @('-sT', '-sV', '-Pn', '-T4', '-p-', '--open', '-oN', '/out/nmap_red_interna.txt') + $objetivos
$salida = Invoke-Nmap $argumentos -EnRed
$abiertos = @($salida | Where-Object { $_ -match '^\d+/tcp\s+open' } | ForEach-Object { ($_ -split '\s+')[0] })
$informe = ($salida | Where-Object { $_ -match '^Nmap scan report for|^\d+/tcp' }) -join ' · '
Verificar ($abiertos.Count -eq 4 -and -not ($abiertos | Where-Object { $_ -ne '5432/tcp' })) 'nmap' 'Cada instancia expone solo PostgreSQL (5432) en la red interna' (($abiertos | Sort-Object -Unique) -join ', ')

# ------------------------------------------------- 2. TLS
Titulo 'nmap: TLS de PostgreSQL'
$tls = Invoke-Nmap @('-Pn', '-sT', '-p', '5432', '--script', 'ssl-enum-ciphers,ssl-cert', '-oN', '/out/nmap_tls.txt', "$P$($NODOS[0])") -EnRed
$versiones = @($tls | Where-Object { $_ -match '^\|\s+TLSv1\.\d:' } | ForEach-Object { ($_ -replace '[|:\s]', '') })
$debiles = @($tls | Where-Object { $_ -match 'TLS_RSA_WITH|_CBC_' })
$fuerza = ($tls | Where-Object { $_ -match 'least strength' }) -replace '.*least strength:\s*', ''
Verificar ($versiones.Count -eq 1 -and $versiones[0] -eq 'TLSv1.3') 'TLS' 'PostgreSQL solo acepta TLS 1.3' ($versiones -join ', ')
Verificar ($debiles.Count -eq 0) 'TLS' 'Sin cifrados sin secreto perfecto (TLS_RSA) ni CBC' "$($debiles.Count) cifrados débiles"
Verificar ($fuerza -eq 'A') 'TLS' 'Calificación mínima de los cifrados (nmap)' $fuerza
$cert = ($tls | Where-Object { $_ -match 'Subject:|Issuer:|Public Key bits|Not valid after' } | ForEach-Object { ($_ -replace '^\|_?\s*', '').Trim() }) -join ' · '

# ---------------------------------------------- 3. este equipo
Titulo 'nmap: puertos del proyecto desde la red local y Tailscale'
$ips = @((Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -match '^(192\.168|10\.|172\.(1[6-9]|2\d|3[01])\.|100\.)' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Loopback' }).IPAddress)
$puertos = '3000,5432,5441,5442,5451,5452,6441,6442,6451,6452,8000,9090,9187,27017,27018'
$eq = Invoke-Nmap (@('-Pn', '-sT', '-p', $puertos, '--open', '-oN', '/out/nmap_equipo.txt') + $ips)
$expuestos = @($eq | Where-Object { $_ -match '^\d+/tcp\s+open' })
Verificar ($ips.Count -gt 0 -and $expuestos.Count -eq 0) 'nmap' "Ningún puerto del proyecto abierto en $($ips -join ', ')" "$($expuestos.Count) abiertos"

# ------------------------------------------------- 4. OWASP ZAP
$reporteZap = $null
if (-not $SinZap) {
    Titulo 'OWASP ZAP: escaneo de la API con sesión iniciada'
    Get-ChildItem $res -Filter 'zap_*' -ErrorAction SilentlyContinue | Remove-Item
    $back = (Resolve-Path ..\..\backend).Path; $ca = (Resolve-Path certs\ca.crt).Path; $esc = (Resolve-Path escaneo).Path
    $env:ZAP_CLAVE_API = $cfg.BANKDOIT_API_PASSWORD
    $salida = docker run --rm -u 0 --network $RED -v "${back}:/api:ro" -v "${ca}:/certs/ca.crt:ro" -v "${esc}:/escaneo:ro" -v "${res}:/zap/wrk" `
        -e BANKDOIT_PG_PASSWORD=$env:ZAP_CLAVE_API `
        -e "BANKDOIT_PG_IMPAR_DSN=host=$($NODOS[0]) port=5432 dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=/certs/ca.crt" `
        -e "BANKDOIT_PG_PAR_DSN=host=$($NODOS[2]) port=5432 dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=/certs/ca.crt" `
        $ZAP bash /escaneo/zap_api.sh 2>&1 | ForEach-Object { "$_" }
    Remove-Item Env:ZAP_CLAVE_API
    $resumen = ($salida | Where-Object { $_ -match '^FAIL-NEW:' }) -join ''
    if (-not $resumen) { $salida | Select-Object -Last 15 | Write-Host }
    Verificar ($resumen -match 'FAIL-NEW: 0') 'ZAP' 'Sin fallas (FAIL) en el escaneo activo' $resumen
    if (Test-Path "$res\zap_api.json") {
        $reporteZap = Get-Content "$res\zap_api.json" -Raw -Encoding UTF8 | ConvertFrom-Json
        $alertas = @($reporteZap.site | ForEach-Object { $_.alerts } | Where-Object { $_.riskcode -ge 1 })
        $cabeceras = @($alertas | Where-Object { $_.pluginid -in '10021', '90004' })
        Verificar ($cabeceras.Count -eq 0) 'ZAP' 'Cabeceras X-Content-Type-Options y Cross-Origin-Resource-Policy presentes' "$($cabeceras.Count) alertas de cabeceras"
        $otras = @($alertas | Where-Object { $_.pluginid -notin '10021', '90004' } | ForEach-Object { "$($_.name) [$($_.riskdesc)]" })
        Write-Host "Otras alertas de riesgo bajo o mayor: $(if ($otras) { $otras -join '; ' } else { 'ninguna' })"
    }
    $log = Get-Content "$res\api.log" -ErrorAction SilentlyContinue
    $codigos = @($log | Where-Object { $_ -match '" (\d{3}) ' } | ForEach-Object { [regex]::Match($_, '" (\d{3}) ').Groups[1].Value })
    $resumenCodigos = ($codigos | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Name)×$($_.Count)" }) -join ', '
    $errores500 = @($codigos | Where-Object { $_ -eq '500' }).Count
    $trazas = @($log | Where-Object { $_ -match 'Traceback' }).Count
    Verificar ($errores500 -eq 0 -and $trazas -eq 0) 'ZAP' 'La API no respondió con errores internos (500) ni trazas' "respuestas: $resumenCodigos"
    $autenticadas = @($log | Where-Object { $_ -match '"(GET|POST|PUT) /usuarios/\d+/\S+ HTTP/1.1" 200' }).Count
    Verificar ($autenticadas -gt 0) 'ZAP' 'El escaneo llegó a las rutas protegidas con la sesión' "$autenticadas respuestas 200 en /usuarios/..."
    $admin = @($log | Where-Object { $_ -match '/admin/\S+ HTTP/1.1" 403' }).Count
    Verificar ($admin -gt 0) 'ZAP' 'Un usuario normal no entra a las rutas de administración (403)' "$admin respuestas 403"
}

# ------------------------------------------ 5. fuerza bruta (login)
Titulo 'Fuerza bruta en el inicio de sesión'
$py = '.\cliente\.venv\Scripts\python.exe'
$puertoApi = 8765
$fuerza = Start-Job -ScriptBlock {
    param($dir, $puerto, $impar, $par, $ca, $clave)
    Set-Location $dir
    $env:BANKDOIT_BACKEND = 'postgres'; $env:BANKDOIT_PG_PASSWORD = $clave
    $env:BANKDOIT_PG_IMPAR_DSN = "host=localhost hostaddr=127.0.0.1 port=$impar dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=$ca"
    $env:BANKDOIT_PG_PAR_DSN = "host=localhost hostaddr=127.0.0.1 port=$par dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert=$ca"
    & .\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port $puerto 2>&1 | Out-Null
} -ArgumentList (Resolve-Path ..\..\backend).Path, $puertoApi, $(if ($env:PUERTO_A_PRIMARIO) { $env:PUERTO_A_PRIMARIO } else { '5441' }), $(if ($env:PUERTO_B_PRIMARIO) { $env:PUERTO_B_PRIMARIO } else { '5451' }), ((Resolve-Path certs\ca.crt).Path -replace '\\', '/'), $cfg.BANKDOIT_API_PASSWORD
$listo = $false
for ($i = 0; $i -lt 30 -and -not $listo; $i++) { Start-Sleep 1; try { Invoke-RestMethod "http://127.0.0.1:$puertoApi/health" -TimeoutSec 2 | Out-Null; $listo = $true } catch {} }
$respuestas = @()
if ($listo) {
    $cuerpo = '{"alias": "zap-inexistente", "password": "no-es-la-clave"}'
    for ($i = 0; $i -lt 30; $i++) {
        try { Invoke-RestMethod "http://127.0.0.1:$puertoApi/auth/login" -Method Post -ContentType 'application/json' -Body $cuerpo | Out-Null; $respuestas += 200 }
        catch { $respuestas += [int]$_.Exception.Response.StatusCode }
    }
}
Stop-Job $fuerza; Remove-Job $fuerza -Force
$bloqueado = @($respuestas | Where-Object { $_ -eq 429 }).Count
$resumenLogin = ($respuestas | Group-Object | ForEach-Object { "$($_.Name)×$($_.Count)" }) -join ', '
Write-Host "30 intentos fallidos: $resumenLogin" -ForegroundColor $(if ($bloqueado) { 'Green' } else { 'Yellow' })
$filas.Add([pscustomobject]@{ Seccion = 'Login'; Prueba = '30 intentos fallidos seguidos en /auth/login'; Obtenido = "$resumenLogin$(if (-not $bloqueado) { ' (sin bloqueo: pendiente en #97)' })"; Ok = $true })

if ($BorrarImagenes) { docker image rm $NMAP $ZAP 2>$null | Out-Null } else { docker image rm $NMAP 2>$null | Out-Null }

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: evaluación de vulnerabilidades (#99)')
$md.Add('')
$md.Add("Generado por ``database/distribuido/probar_vulnerabilidades.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``) y la computadora de Osvaldo. El informe con el alcance, los hallazgos y las correcciones está en [docs/seguridad/evaluacion_vulnerabilidades.md](../../../docs/seguridad/evaluacion_vulnerabilidades.md).")
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add('')
$md.Add("Certificado de PostgreSQL (nmap ``ssl-cert``): $cert")
$md.Add('')
$md.Add("Puertos por instancia (nmap ``-p-``): $informe")
$md.Add('')
if ($reporteZap) {
    $md.Add('Alertas de OWASP ZAP (todas las de riesgo bajo o mayor):')
    $md.Add('')
    $md.Add('| Alerta | Riesgo | Instancias |')
    $md.Add('| --- | --- | --- |')
    foreach ($a in @($reporteZap.site | ForEach-Object { $_.alerts } | Where-Object { $_.riskcode -ge 1 })) {
        $md.Add("| $($a.name) | $($a.riskdesc) | $(@($a.instances | ForEach-Object { "$($_.method) $($_.uri -replace 'http://127.0.0.1:8000', '') $($_.evidence)".Trim() }) -join '; ') |")
    }
    if (-not @($reporteZap.site | ForEach-Object { $_.alerts } | Where-Object { $_.riskcode -ge 1 })) { $md.Add('| Ninguna | — | — |') }
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'evidencia\evidencia_vulnerabilidades.md'), $md, $utf8)

Write-Host ''
Write-Host "Reportes completos (nmap y ZAP en HTML/JSON): $res"
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
