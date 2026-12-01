# =====================================================================
# BANKDOIT · probar_carga.ps1  (#73)
# Carga el CSV sintético en los dos fragmentos con cargar_postgres.py y
# comprueba:
#   1. Cada fragmento recibe solo los usuarios de su paridad, con todas
#      sus apuestas y movimientos, y su réplica en el otro nodo es igual.
#   2. Los saldos cuadran (conciliar_bankroll) y nunca quedan negativos.
#   3. Repetir la carga no duplica nada.
#   4. Los usuarios sintéticos no pueden iniciar sesión.
#   5. Prometheus expone el tamaño por instancia y por tabla (panel de
#      crecimiento de Grafana).
# Requiere la instalación distribuida levantada y configurada
# (levantar_y_probar.ps1 + configurar_acceso_api.ps1). Para el punto 5,
# además el perfil "monitoreo".
# Evidencia: ..\database\distribuido\evidencia\evidencia_carga_sintetica.md
# =====================================================================
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$dist = Resolve-Path ..\database\distribuido
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$instancias = [ordered]@{
    "${P}nodo-a-primario-impar" = 'impar'; "${P}nodo-b-replica-impar" = 'impar'
    "${P}nodo-b-primario-par" = 'par'; "${P}nodo-a-replica-par" = 'par'
}
$A = "${P}nodo-a-primario-impar"; $B = "${P}nodo-b-primario-par"
$cfg = @{}
Get-Content "$dist\.env" | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$puertoA = if ($env:PUERTO_A_PRIMARIO) { $env:PUERTO_A_PRIMARIO } else { '5441' }
$puertoB = if ($env:PUERTO_B_PRIMARIO) { $env:PUERTO_B_PRIMARIO } else { '5451' }
$prom = if ($env:PROMETHEUS_URL) { $env:PROMETHEUS_URL } else { 'http://127.0.0.1:9090' }
$py = '.\.venv\Scripts\python.exe'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Q($c, $sql) {
    $s = docker exec $c psql -U bankdoit -d bankdoit -tAqX -v ON_ERROR_STOP=1 -c $sql 2>&1
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Cargar {
    $s = & $py cargar_postgres.py 2>&1 | ForEach-Object { "$_" }
    $script:codigoPy = $LASTEXITCODE
    if ($script:codigoPy -ne 0) { $s | Write-Host; return $null }
    ($s -join "`n") | ConvertFrom-Json
}

$ca = (Resolve-Path "$dist\certs\ca.crt").Path -replace '\\', '/'
$env:BANKDOIT_PG_IMPAR_DSN = "host=localhost hostaddr=127.0.0.1 port=$puertoA dbname=bankdoit sslmode=verify-full sslrootcert='$ca'"
$env:BANKDOIT_PG_PAR_DSN   = "host=localhost hostaddr=127.0.0.1 port=$puertoB dbname=bankdoit sslmode=verify-full sslrootcert='$ca'"
$env:POSTGRES_USER = $cfg.POSTGRES_USER
$env:POSTGRES_PASSWORD = $cfg.POSTGRES_PASSWORD

# ------------------------------------------------------------ 1. carga
Titulo 'Carga del CSV sintético'
$informe = Cargar
Verificar ($script:codigoPy -eq 0) 'Carga' 'cargar_postgres.py termina sin errores' "$($informe.segundos_total) s"
$aud = $informe.auditoria
Verificar ($aud.leidas -eq 100000) 'Limpieza' 'Filas leídas del CSV' $aud.leidas
Verificar ($aud.validas -eq $informe.apuestas) 'Limpieza' 'Filas válidas tras la limpieza de procesar.py' "$($aud.validas) (duplicadas $($aud.duplicadas_exactas), montos $($aud.montos_invalidos), estados $($aud.estados_invalidos), fuera de catálogo $($aud.deportes_fuera_de_catalogo))"

# ------------------------------------------------- 2. distribución
Titulo 'Distribución por fragmento y réplicas'
$total = 0
foreach ($f in $informe.fragmentos) {
    $c = if ($f.fragmento -eq 'impar') { $A } else { $B }
    $esperados = $f.esperados
    Verificar ($f.usuarios -eq $esperados.usuarios -and $f.apuestas -eq $esperados.apuestas) 'Distribución' "Fragmento $($f.fragmento): usuarios y apuestas completos" "$($f.usuarios) usuarios · $($f.apuestas) apuestas · $($f.movimientos) movimientos"
    $total += $f.usuarios + $f.apuestas + $f.movimientos
    $paridad = if ($f.fragmento -eq 'impar') { 0 } else { 1 }
    $ajenos = Q $c "SELECT count(*) FROM usuario WHERE usuario_id >= 900000 AND usuario_id % 2 = $paridad"
    Verificar ($ajenos -eq '0') 'Distribución' "Fragmento $($f.fragmento): ningún usuario de la otra paridad" $ajenos
}
$sql = "SELECT (SELECT count(*) FROM usuario WHERE usuario_id >= 900000) || '/' || (SELECT count(*) FROM apuesta WHERE usuario_id >= 900000) || '/' || (SELECT count(*) FROM movimiento WHERE usuario_id >= 900000) || ' · ' || (SELECT sum(saldo_disponible) FROM bankroll WHERE usuario_id >= 900000)"
$huella = @{}
foreach ($c in $instancias.Keys) { $huella[$c] = Q $c $sql }
Verificar ($huella[$A] -match '^500/' -and $huella["${P}nodo-b-replica-impar"] -eq $huella[$A]) 'Réplicas' 'La réplica impar (Nodo B) es igual a su primario' $huella["${P}nodo-b-replica-impar"]
Verificar ($huella[$B] -match '^500/' -and $huella["${P}nodo-a-replica-par"] -eq $huella[$B]) 'Réplicas' 'La réplica par (Nodo A) es igual a su primario' $huella["${P}nodo-a-replica-par"]
$part = Q $B 'SELECT count(*) FROM partido WHERE partido_id BETWEEN 20000 AND 21199'
Verificar ([int]$part -eq $informe.partidos) 'Catálogo' 'Los partidos sintéticos llegaron al fragmento par por la suscripción' "$part de $($informe.partidos)"
Verificar ($total -ge 100000) 'Volumen' 'Filas sintéticas en PostgreSQL (usuarios + apuestas + movimientos)' $total

# ----------------------------------------------------- 3. integridad
Titulo 'Integridad de saldos'
foreach ($c in $instancias.Keys) {
    $r = Q $c "SELECT count(*) FILTER (WHERE NOT cuadra) || ' de ' || count(*) FROM conciliar_bankroll()"
    Verificar ($r -match '^0 de ') 'Integridad' "${c}: bankroll = movimientos = apuestas pendientes" "descuadres $r"
}
foreach ($c in $A, $B) {
    $r = Q $c "SELECT count(*) FROM bankroll WHERE saldo_disponible < 0 OR monto_en_juego < 0"
    Verificar ($r -eq '0') 'Integridad' "${c}: ningún saldo negativo" $r
    $r = Q $c "SELECT count(*) FROM apuesta a WHERE a.usuario_id >= 900000 AND (NOT EXISTS (SELECT 1 FROM movimiento m WHERE m.apuesta_id = a.apuesta_id AND m.tipo = 'reserva') OR (a.estado <> 'pendiente' AND NOT EXISTS (SELECT 1 FROM movimiento m WHERE m.apuesta_id = a.apuesta_id AND m.tipo = 'liquidacion')))"
    Verificar ($r -eq '0') 'Integridad' "${c}: cada apuesta tiene su reserva y, si se resolvió, su liquidación" "$r sin movimientos"
}

# ---------------------------------------------------- 4. repetición
Titulo 'Repetir la carga'
$tam1 = @{}; foreach ($c in $A, $B) { $tam1[$c] = Q $c $sql }
$informe2 = Cargar
$omitidos = @($informe2.fragmentos | Where-Object omitido).Count
$tam2 = @{}; foreach ($c in $A, $B) { $tam2[$c] = Q $c $sql }
Verificar ($script:codigoPy -eq 0 -and $omitidos -eq 2 -and $tam1[$A] -eq $tam2[$A] -and $tam1[$B] -eq $tam2[$B]) 'Repetición' 'La segunda carga no duplica nada' "$omitidos fragmentos omitidos; impar $($tam2[$A]); par $($tam2[$B])"

# ------------------------------------------------ 5. sin acceso
Titulo 'Usuarios sintéticos sin acceso'
$r = Q $A "SELECT count(*) FROM cuenta WHERE usuario_id >= 900000"
Verificar ($r -eq '0') 'Acceso' 'No están en el directorio de cuentas (no pueden iniciar sesión)' "$r cuentas"
$r = Q $A "SELECT min(usuario_id) FROM cuenta"
Verificar ([int]$r -lt 900000) 'Acceso' 'Las cuentas reales usan otro rango de identificadores' "primera cuenta $r · sintéticos desde 900001"

# --------------------------------------------- 6. crecimiento
Titulo 'Métricas de almacenamiento (Grafana)'
foreach ($f in $informe.fragmentos) {
    $mb = { param($b) '{0:N1} MB' -f ($b / 1MB) }
    Verificar ($f.tamano_despues -gt $f.tamano_antes) 'Almacenamiento' "Fragmento $($f.fragmento) crece con la carga" "$(& $mb $f.tamano_antes) -> $(& $mb $f.tamano_despues)"
}
try {
    $r = Invoke-RestMethod "$prom/api/v1/query?query=bankdoit_nodo_tamano_bytes" -TimeoutSec 5
    $series = @($r.data.result)
    Verificar ($series.Count -eq 4) 'Almacenamiento' 'Prometheus expone el tamaño de las 4 instancias' (($series | ForEach-Object { "$($_.metric.instancia)={0:N1} MB" -f ([double]$_.value[1] / 1MB) }) -join '; ')
    $q = [uri]::EscapeDataString('bankdoit_tabla_filas{tabla=~"apuesta|movimiento"} * on(instancia) group_left(fragmento) (bankdoit_nodo_replicas_esperadas{rol="primario"} * 0 + 1)')
    $r = Invoke-RestMethod "$prom/api/v1/query?query=$q" -TimeoutSec 5
    $series = @($r.data.result)
    Verificar ($series.Count -eq 4) 'Almacenamiento' 'Prometheus expone las filas por tabla en los primarios' (($series | Sort-Object { $_.metric.tabla } | ForEach-Object { "$($_.metric.tabla) $($_.metric.fragmento)=$($_.value[1])" }) -join '; ')
} catch {
    Write-Host "Prometheus no responde en $prom (perfil monitoreo apagado): se omiten sus comprobaciones." -ForegroundColor Yellow
}
Remove-Item Env:POSTGRES_PASSWORD

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: carga de los datos sintéticos en PostgreSQL (#73)')
$md.Add('')
$md.Add("Generado por ``analytics/probar_carga.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la instalación distribuida (proyecto ``$PROYECTO``).")
$md.Add('')
$md.Add('## Limpieza del CSV (mismas reglas que `procesar.py`)')
$md.Add('')
$md.Add('| Concepto | Filas |')
$md.Add('| --- | --- |')
foreach ($p in $aud.PSObject.Properties) { $md.Add("| $($p.Name) | $($p.Value) |") }
$md.Add('')
$md.Add('## Resultado por fragmento')
$md.Add('')
$md.Add('| Fragmento | Usuarios | Apuestas | Movimientos | Descuadres | Tamaño antes | Tamaño después | Tiempo |')
$md.Add('| --- | --- | --- | --- | --- | --- | --- | --- |')
foreach ($f in $informe.fragmentos) {
    $md.Add("| $($f.fragmento) | $($f.usuarios) | $($f.apuestas) | $($f.movimientos) | $($f.descuadres) | $('{0:N1} MB' -f ($f.tamano_antes / 1MB)) | $('{0:N1} MB' -f ($f.tamano_despues / 1MB)) | $($f.segundos) s |")
}
$md.Add('')
$md.Add("Total: $total filas sintéticas (usuarios + apuestas + movimientos), $($informe.partidos) partidos en el catálogo. Cada fragmento se escribe en una transacción, confirmada por su réplica síncrona en el otro nodo.")
$md.Add('')
$md.Add('## Comprobaciones')
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add('')
$md.Add('## Panel de Grafana')
$md.Add('')
$md.Add('El tablero **BANKDOIT · PostgreSQL distribuido** incluye tres paneles nuevos: *Crecimiento del almacenamiento por instancia* (`bankdoit_nodo_tamano_bytes`), *Tamaño por tabla en los primarios* (`bankdoit_tabla_bytes`) y *Filas por tabla en los primarios* (`bankdoit_tabla_filas`). Al correr la carga con el perfil `monitoreo` encendido se ve el salto de tamaño en las cuatro instancias.')
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $dist 'evidencia\evidencia_carga_sintetica.md'), $md, $utf8)

Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
