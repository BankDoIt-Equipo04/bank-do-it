# =====================================================================
# BANKDOIT · probar_despliegue.ps1  (#89)
# Levanta la API y el proceso analítico con backend/compose.yaml (más
# compose.local.yaml) sobre los nodos de PostgreSQL de la simulación y un
# MongoDB de analytics/compose.yaml, y verifica:
#   1. /health responde y el contenedor queda "healthy".
#   2. Una operación en PostgreSQL: registro, inicio de sesión, apuesta y
#      saldo actualizado; la apuesta queda en el primario de su fragmento.
#   3. Una consulta a MongoDB: el proceso analítico publica el corte y
#      /resultados/globales lo devuelve.
#   4. El contenedor corre sin privilegios: usuario no root, sistema de
#      archivos de solo lectura y sin capacidades.
# Requiere la simulación levantada y configurada (database\distribuido:
# levantar_y_probar.ps1 + configurar_acceso_api.ps1). Usa un MongoDB de
# ensayo propio (puerto 27019) y la API en el puerto 8100; al terminar
# los apaga, salvo con -Conservar.
# Evidencia: ..\database\distribuido\evidencia\evidencia_despliegue.md
# =====================================================================
param([switch]$Conservar)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$dist = Resolve-Path ..\database\distribuido
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$cfg = @{}
Get-Content "$dist\.env" | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$MONGO_PROYECTO = 'bankdoit-analytics-despliegue'; $API_PROYECTO = 'bankdoit-servicios-despliegue'
$API = 'http://127.0.0.1:8100'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Api($metodo, $ruta, $cuerpo, $token, $extra = @{}) {
    $h = @{} + $extra
    if ($token) { $h.Authorization = "Bearer $token" }
    $p = @{ Uri = "$API$ruta"; Method = $metodo; Headers = $h; TimeoutSec = 20 }
    if ($null -ne $cuerpo) { $p.Body = ($cuerpo | ConvertTo-Json -Compress); $p.ContentType = 'application/json' }
    try { $r = Invoke-RestMethod @p; $script:estado = 200; $r }
    catch { $script:estado = [int]$_.Exception.Response.StatusCode; $null }
}
function Invoke-Compose([string[]]$Argumentos) {
    docker compose -p $API_PROYECTO -f compose.yaml -f compose.local.yaml @Argumentos 2>&1 | ForEach-Object { "$_" }
}

# Variables del despliegue local (sin escribir backend\.env).
$env:BANKDOIT_PG_PASSWORD = $cfg.BANKDOIT_API_PASSWORD
$env:RED_DATOS = "${PROYECTO}_default"
$env:RED_ANALITICA = "${MONGO_PROYECTO}_default"
$env:API_PUERTO = '8100'
$env:BANKDOIT_CA = (Resolve-Path "$dist\certs\ca.crt").Path

try {
    # ------------------------------------------------------ arranque
    Titulo 'Arranque con Docker Compose'
    $env:MONGO_PUERTO = '27019'
    docker compose -p $MONGO_PROYECTO -f ..\analytics\compose.yaml up -d 2>&1 | Out-Null
    $construccion = Invoke-Compose @('up', '-d', '--build', 'api')
    $estadoSalud = ''
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep 2
        $estadoSalud = "$(docker inspect -f '{{.State.Health.Status}}' "${P}bankdoit-api" 2>$null)".Trim()
        if ($estadoSalud -eq 'healthy') { break }
    }
    Verificar ($estadoSalud -eq 'healthy') 'Arranque' 'El contenedor de la API queda healthy (HEALTHCHECK de la imagen)' $estadoSalud
    $salud = Invoke-Api GET '/health'
    Verificar ($salud.estado -eq 'activo') 'Arranque' 'GET /health desde el equipo anfitrión' "$($salud.estado) · $($salud.proyecto)"
    $imagen = docker image inspect bankdoit-api:local --format '{{.Size}}' 2>$null
    $base = (Select-String -Path Dockerfile -Pattern '^FROM (.+)$').Matches[0].Groups[1].Value

    # ---------------------------------------------- operación en PostgreSQL
    Titulo 'Operación en PostgreSQL a través de la API'
    $alias = "despliegue-$(Get-Random -Maximum 99999)"
    $clave = [Convert]::ToBase64String((1..18 | ForEach-Object { [byte](Get-Random -Maximum 256) }))
    $registro = Invoke-Api POST '/auth/registro' @{ alias = $alias; password = $clave; saldo_inicial = '500.00' }
    Verificar ($script:estado -eq 200 -and $registro.usuario_id) 'PostgreSQL' 'Registro de una cuenta (directorio en el primario impar)' "usuario $($registro.usuario_id)"
    $sesion = Invoke-Api POST '/auth/login' @{ alias = $alias; password = $clave }
    $uid = $sesion.usuario_id; $token = $sesion.access_token
    Verificar ($token) 'PostgreSQL' 'Inicio de sesión' "token de $($token.Length) caracteres"
    $partido = "$(docker exec "${P}nodo-a-primario-impar" psql -U bankdoit -d bankdoit -tAc "SELECT partido_id || '|' || l.nombre FROM partido p JOIN equipo l ON l.equipo_id = p.equipo_local_id WHERE p.estado = 'programado' ORDER BY partido_id LIMIT 1")".Trim() -split '\|'
    $apuesta = Invoke-Api POST "/usuarios/$uid/apuestas" @{ partido_id = [int]$partido[0]; seleccion = $partido[1]; monto = '25.00'; cuota = '2.10'; origen = 'Despliegue' } $token @{ 'Idempotency-Key' = "despliegue-$uid" }
    Verificar ($script:estado -eq 200 -and $apuesta.apuesta.id) 'PostgreSQL' 'Registrar una apuesta' "apuesta $($apuesta.apuesta.id) en el partido $($partido[0])"
    $saldo = Invoke-Api GET "/usuarios/$uid/bankroll" $null $token
    Verificar ($saldo.disponible -eq '475.00' -and $saldo.en_juego -eq '25.00') 'PostgreSQL' 'El saldo refleja la apuesta' "disponible $($saldo.disponible) · en juego $($saldo.en_juego)"
    $primario = if ($uid % 2) { "${P}nodo-a-primario-impar" } else { "${P}nodo-b-primario-par" }
    $enBase = "$(docker exec $primario psql -U bankdoit -d bankdoit -tAc "SELECT count(*) FROM apuesta WHERE usuario_id = $uid AND origen = 'Despliegue'")".Trim()
    Verificar ($enBase -eq '1') 'PostgreSQL' "La apuesta está en el primario de su fragmento ($($primario -replace "^$P", ''))" "$enBase fila"

    # ------------------------------------------------- consulta a MongoDB
    Titulo 'Proceso analítico y consulta a MongoDB'
    $publicacion = Invoke-Compose @('run', '--rm', 'analitica') | Select-Object -Last 1
    Verificar ($publicacion -match 'Total: \d+') 'MongoDB' 'El proceso analítico (mismo contenedor) publica el corte' $publicacion
    $mongo = docker compose -p $MONGO_PROYECTO -f ..\analytics\compose.yaml ps -q mongo | Select-Object -First 1
    $doc = "$(docker exec $mongo mongosh --quiet bankdoit_analytics --eval 'const d = db.resumenes.findOne({_id: /^postgresql$/}); print(d ? d.auditoria.validas : -1)')".Trim()
    Verificar ($doc -match '^\d+$') 'MongoDB' 'El corte "postgresql" está en bankdoit_analytics.resumenes' "$doc apuestas"
    $globales = Invoke-Api GET '/resultados/globales' $null $token
    Verificar ($script:estado -eq 200 -and $globales.fuente -eq 'postgresql' -and "$($globales.total_apuestas)" -eq $doc) 'MongoDB' 'GET /resultados/globales lee ese corte desde MongoDB' "fuente $($globales.fuente) · $($globales.total_apuestas) apuestas · $(@($globales.por_deporte).Count) deportes"

    # ------------------------------------------------ endurecimiento
    Titulo 'Contenedor sin privilegios'
    $usuario = "$(docker exec "${P}bankdoit-api" id -u)".Trim()
    Verificar ($usuario -ne '0' -and $usuario) 'Contenedor' 'La API no corre como root' "uid $usuario"
    $escritura = "$(docker exec "${P}bankdoit-api" sh -c 'touch /app/prueba 2>&1 || true')"
    Verificar ($escritura -match 'Read-only') 'Contenedor' 'Sistema de archivos de solo lectura' ($escritura.Trim())
    $caps = "$(docker inspect -f '{{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}}' "${P}bankdoit-api")".Trim()
    Verificar ($caps -match 'ALL' -and $caps -match 'no-new-privileges') 'Contenedor' 'Sin capacidades de Linux ni escalada de privilegios' $caps
    $puerto = "$(docker port "${P}bankdoit-api" 8000)".Trim()
    Verificar ($puerto -like '127.0.0.1:*') 'Contenedor' 'La API se publica solo en 127.0.0.1' $puerto
} finally {
    if (-not $Conservar) {
        Invoke-Compose @('down') | Out-Null
        docker compose -p $MONGO_PROYECTO -f ..\analytics\compose.yaml down -v 2>&1 | Out-Null
    }
    'BANKDOIT_PG_PASSWORD', 'RED_DATOS', 'RED_ANALITICA', 'API_PUERTO', 'BANKDOIT_CA', 'MONGO_PUERTO' | ForEach-Object { Remove-Item "Env:$_" -ErrorAction SilentlyContinue }
}

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: despliegue de la API y los servicios con Docker Compose (#89)')
$md.Add('')
$md.Add("Generado por ``backend/probar_despliegue.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm'). API y proceso analítico con ``backend/compose.yaml`` + ``compose.local.yaml``, nodos de PostgreSQL de la simulación (proyecto ``$PROYECTO``) y MongoDB de ``analytics/compose.yaml``. Guía por rol: [docs/despliegue.md](../../../docs/despliegue.md).")
$md.Add('')
$md.Add("Imagen ``bankdoit-api:local``: $([math]::Round([double]$imagen / 1MB)) MB, base ``$base``.")
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $dist 'evidencia\evidencia_despliegue.md'), $md, $utf8)

Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
