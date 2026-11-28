# =====================================================================
# BANKDOIT · rotar_contrasenas.ps1  (#63)
# Cambia la contraseña de un rol SIN detener PostgreSQL:
#   .\rotar_contrasenas.ps1 -Rol api           bankdoit_api
#   .\rotar_contrasenas.ps1 -Rol replicador    replicador (réplicas y suscripción)
#   .\rotar_contrasenas.ps1 -Rol monitor       bankdoit_monitor (exportadores)
# Opcional: -NuevaClave '...' (si no, genera una aleatoria de 32 caracteres).
#
# PostgreSQL solo comprueba la contraseña al abrir una conexión: las
# conexiones ya abiertas (el pool de la API, las réplicas) siguen
# funcionando. El script:
#   1. ALTER ROLE ... PASSWORD en cada primario (llega a su réplica por WAL).
#   2. replicador: actualiza primary_conninfo en cada réplica y la conexión
#      de la suscripción del catálogo; ambas se reconectan solas.
#   3. Actualiza .env. Después hay que reiniciar la API (api) o los
#      exportadores (monitor) para que tomen la nueva contraseña.
# En dos equipos: correrlo en cada uno con la MISMA -NuevaClave.
# =====================================================================
param([Parameter(Mandatory)][ValidateSet('api', 'replicador', 'monitor')][string]$Rol, [string]$NuevaClave)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$cfg = @{}
Get-Content .env | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$usuarioBD = if ($cfg.POSTGRES_USER) { $cfg.POSTGRES_USER } else { 'bankdoit' }
$baseBD    = if ($cfg.POSTGRES_DB)   { $cfg.POSTGRES_DB }   else { 'bankdoit' }
$rolBD = @{ api = 'bankdoit_api'; replicador = 'replicador'; monitor = 'bankdoit_monitor' }[$Rol]
$variable = @{ api = 'BANKDOIT_API_PASSWORD'; replicador = 'REPLICADOR_PASSWORD'; monitor = 'BANKDOIT_MONITOR_PASSWORD' }[$Rol]
if (-not $NuevaClave) { $NuevaClave = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 32 | ForEach-Object { [char]$_ }) }
if ($NuevaClave.Length -lt 16 -or $NuevaClave -match "['\s]") { Write-Host 'La contraseña debe tener 16+ caracteres, sin espacios ni comillas.' -ForegroundColor Red; exit 1 }

function Q($c, $sql) {
    $s = docker exec $c psql -U $usuarioBD -d $baseBD -tAqX -v ON_ERROR_STOP=1 -c $sql 2>&1
    $script:codigo = $LASTEXITCODE
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}
# Instancias de este equipo y su rol actual.
$locales = @()
foreach ($n in 'nodo-a-primario-impar', 'nodo-b-primario-par', 'nodo-a-replica-par', 'nodo-b-replica-impar', 'nodo-b-replica-par') {
    $c = "$P$n"
    if ("$(docker inspect -f '{{.State.Running}}' $c 2>$null)".Trim() -ne 'true') { continue }
    $locales += [pscustomobject]@{ Contenedor = $c; Primario = ((Q $c 'SELECT pg_is_in_recovery()') -eq 'f') }
}
if (-not $locales) { Write-Host 'No hay instancias corriendo en este equipo.' -ForegroundColor Red; exit 1 }

$fallos = 0
Write-Host "== Rotando la contraseña de $rolBD ==" -ForegroundColor Cyan
foreach ($i in $locales | Where-Object Primario) {
    Q $i.Contenedor "ALTER ROLE $rolBD PASSWORD '$NuevaClave'" | Out-Null
    if ($script:codigo -eq 0) { Write-Host "  $($i.Contenedor): contraseña cambiada" } else { Write-Host "  $($i.Contenedor): falló" -ForegroundColor Red; $fallos++ }
}
if ($Rol -eq 'replicador') {
    foreach ($i in $locales | Where-Object { -not $_.Primario }) {
        $actual = Q $i.Contenedor 'SHOW primary_conninfo'
        if ($actual -notmatch 'password=') { Write-Host "  $($i.Contenedor): primary_conninfo sin contraseña, se omite" -ForegroundColor Yellow; continue }
        $nuevo = $actual -replace 'password=\S+', "password=$NuevaClave"
        Q $i.Contenedor "ALTER SYSTEM SET primary_conninfo = '$($nuevo -replace "'", "''")'" | Out-Null
        Q $i.Contenedor 'SELECT pg_reload_conf()' | Out-Null
        if ($script:codigo -eq 0) { Write-Host "  $($i.Contenedor): primary_conninfo actualizado (la réplica se reconecta)" } else { $fallos++ }
    }
    foreach ($i in $locales | Where-Object Primario) {
        $sub = Q $i.Contenedor "SELECT subconninfo FROM pg_subscription WHERE subname = 'catalogo'"
        if (-not $sub) { continue }
        $nuevo = $sub -replace 'password=\S+', "password=$NuevaClave"
        Q $i.Contenedor "ALTER SUBSCRIPTION catalogo CONNECTION '$($nuevo -replace "'", "''")'" | Out-Null
        if ($script:codigo -eq 0) { Write-Host "  $($i.Contenedor): conexión de la suscripción del catálogo actualizada" } else { $fallos++ }
    }
}

# .env (local, fuera del repositorio).
$lineas = Get-Content .env
if ($lineas -match "^$variable=") { $lineas = $lineas -replace "^$variable=.*$", "$variable=$NuevaClave" } else { $lineas += "$variable=$NuevaClave" }
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot ".env"), [string[]]$lineas, (New-Object Text.UTF8Encoding($false)))   # UTF-8 sin BOM
Write-Host "  .env: $variable actualizado"

if ($fallos) { Write-Host ">>> La rotación tuvo $fallos fallo(s)" -ForegroundColor Red; exit 1 }
Write-Host ">>> Contraseña de $rolBD rotada sin detener el servicio." -ForegroundColor Green
switch ($Rol) {
    'api'     { Write-Host '    Reinicia la API con la nueva BANKDOIT_PG_PASSWORD; sus conexiones abiertas siguen funcionando mientras tanto.' }
    'monitor' { Write-Host '    Recrea los exportadores: docker compose --profile monitoreo up -d' }
    'replicador' { Write-Host '    En el otro equipo, corre el mismo comando con la misma -NuevaClave.' }
}
Write-Host '    Comparte la nueva contraseña solo por un medio privado.'
