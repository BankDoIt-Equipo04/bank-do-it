# =====================================================================
# BANKDOIT · probar_https.ps1  (#105)
# Levanta la API con HTTPS (compose.yaml + compose.local.yaml +
# compose.https.yaml) sobre los nodos de la simulación, con el
# certificado de la CA del proyecto (certs/api.crt), y comprueba con
# comprobar_https.py: certificado, versión de TLS, rechazo de clientes
# que no confían en la CA o usan otro nombre, que HTTP sin cifrar no
# obtiene datos, la cabecera HSTS, el registro, el inicio de sesión y una
# apuesta por HTTPS, y si CORS ya permite el origen de la web publicada.
# Requiere la simulación levantada y configurada. Usa el puerto 8443 y
# apaga la API al terminar, salvo con -Conservar.
# Evidencia: ..\database\distribuido\evidencia\evidencia_https.md
# =====================================================================
param([switch]$Conservar, [string]$OrigenWeb = 'https://bankdoit-web.example')
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$dist = Resolve-Path ..\database\distribuido
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$cfg = @{}
Get-Content "$dist\.env" | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$API_PROYECTO = 'bankdoit-servicios-https'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]
function Verificar($ok, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Compose([string[]]$Argumentos) {
    docker compose -p $API_PROYECTO -f compose.yaml -f compose.local.yaml -f compose.https.yaml @Argumentos 2>&1 | ForEach-Object { "$_" }
}

if (-not (Test-Path "$dist\certs\api.crt")) { & "$dist\generar_certificados.ps1" | Out-Host }
$env:BANKDOIT_PG_PASSWORD = $cfg.BANKDOIT_API_PASSWORD
$env:RED_DATOS = "${PROYECTO}_default"
$env:RED_ANALITICA = "${PROYECTO}_default"     # sin MongoDB: aquí solo se prueba HTTPS
$env:BANKDOIT_CA = (Resolve-Path "$dist\certs\ca.crt").Path
$env:API_TLS_CRT = (Resolve-Path "$dist\certs\api.crt").Path
$env:API_TLS_KEY = (Resolve-Path "$dist\certs\api.key").Path
$cors = $null
try {
    Write-Host '== API con HTTPS ==' -ForegroundColor Cyan
    Invoke-Compose @('up', '-d', '--build', 'api') | Out-Null
    $salud = ''
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep 2
        $salud = "$(docker inspect -f '{{.State.Health.Status}}' "${P}bankdoit-api" 2>$null)".Trim()
        if ($salud -eq 'healthy') { break }
    }
    Verificar ($salud -eq 'healthy') 'El contenedor queda healthy atendiendo solo por HTTPS (8443)' $salud
    $puertos = "$(docker port "${P}bankdoit-api")".Trim()
    Verificar ($puertos -match '^8443/tcp -> 127\.0\.0\.1:8443$') 'Solo se publica el puerto HTTPS, en 127.0.0.1' $puertos
    $partido = "$(docker exec "${P}nodo-a-primario-impar" psql -U bankdoit -d bankdoit -tAc "SELECT partido_id || '|' || l.nombre FROM partido p JOIN equipo l ON l.equipo_id = p.equipo_local_id WHERE p.estado = 'programado' ORDER BY partido_id LIMIT 1")".Trim() -split '\|'
    $salida = & .\.venv\Scripts\python.exe comprobar_https.py --url https://localhost:8443 --ca $env:BANKDOIT_CA `
        --ca-ajena (Resolve-Path "$dist\certs\ca_no_confiable.crt").Path --partido $partido[0] --seleccion $partido[1] --origen-web $OrigenWeb 2>&1
    $codigoPy = $LASTEXITCODE
    $antes = $filas.Count
    foreach ($linea in $salida) {
        try { $r = "$linea" | ConvertFrom-Json } catch { Write-Host "$linea"; continue }
        if ($r.PSObject.Properties.Name -contains 'cors_origen') { $cors = $r; continue }
        Verificar $r.ok $r.prueba $r.obtenido
    }
    $hechas = $filas.Count - $antes
    Verificar ($codigoPy -eq 0 -and $hechas -ge 9) 'comprobar_https.py terminó todas sus comprobaciones' "código $codigoPy, $hechas comprobaciones"
} finally {
    if (-not $Conservar) { Invoke-Compose @('down') | Out-Null }
    'BANKDOIT_PG_PASSWORD', 'RED_DATOS', 'RED_ANALITICA', 'BANKDOIT_CA', 'API_TLS_CRT', 'API_TLS_KEY' | ForEach-Object { Remove-Item "Env:$_" -ErrorAction SilentlyContinue }
}
$estadoCors = if ($cors.cors_permitido) { "permitido ($($cors.cors_permitido))" } else { 'aún no permitido: falta agregarlo a CORS (Luis)' }
Write-Host "CORS para $($cors.cors_origen): $estadoCors" -ForegroundColor $(if ($cors.cors_permitido) { 'Green' } else { 'Yellow' })

$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: HTTPS de la API (#105)')
$md.Add('')
$md.Add("Generado por ``backend/probar_https.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm'). API en contenedor con ``compose.https.yaml`` y el certificado ``certs/api.crt`` de la CA del proyecto, sobre la simulación (proyecto ``$PROYECTO``). Opciones de certificado público y pasos para Android, Windows y web: [docs/despliegue.md](../../../docs/despliegue.md#6-https-entre-la-app-y-la-api-105).")
$md.Add('')
$md.Add('| Prueba | Obtenido | |')
$md.Add('| --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add('')
$md.Add("CORS para la versión web publicada (``$($cors.cors_origen)``): $estadoCors.")
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $dist 'evidencia\evidencia_https.md'), $md, $utf8)
Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
