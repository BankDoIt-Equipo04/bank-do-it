# =====================================================================
# BANKDOIT · probar_custodia.ps1  (#100)
# Custodia de respaldos y rotación de la llave de firma, de punta a punta:
#   1. Respaldo firmado y copia a un destino fuera del equipo de origen
#      (copiar_respaldos.ps1), verificada en el destino.
#   2. Recuperación desde esa copia (restaurar_copia.ps1): firma, restauración
#      aislada y comparación con el manifiesto.
#   3. Rotación de la llave de firma: el siguiente respaldo usa la llave
#      nueva y los anteriores SIGUEN verificándose y recuperándose.
#   4. Una copia alterada se rechaza, y sin la llave archivada los respaldos
#      anteriores ya no se pueden verificar (por eso se archiva).
# Uso (con la instalación levantada):
#   .\probar_custodia.ps1 -Destino E:\BANKDOIT          USB o disco externo
#   .\probar_custodia.ps1                               ensayo: carpeta temporal
# Evidencia: evidencia\evidencia_custodia.md
# =====================================================================
param([string]$Destino)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$ensayo = -not $Destino
if ($ensayo) { $Destino = Join-Path $env:TEMP "bankdoit_copia_externa_$(Get-Date -Format 'yyyyMMddHHmmss')" }
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Script($archivo, [string[]]$Argumentos) {
    $s = & powershell -NoProfile -ExecutionPolicy Bypass -File $archivo @Argumentos 2>&1 | ForEach-Object { "$_" }
    $script:codigo = $LASTEXITCODE
    $s
}
function Get-Restauracion($salida) {
    $linea = $salida | Where-Object { $_ -like 'RESULTADO_JSON:*' } | Select-Object -Last 1
    if ($linea) { $linea.Substring(15) | ConvertFrom-Json } else { $null }
}
function New-Respaldo {
    $s = Invoke-Script .\respaldar.ps1
    "$(($s | Where-Object { $_ -match '^FECHA_RESPALDO=' } | Select-Object -Last 1) -replace 'FECHA_RESPALDO=', '')".Trim()
}

# ------------------------------------------------ 1. respaldo y copia
Titulo 'Respaldo firmado y copia fuera del equipo'
if (-not (Test-Path $LLAVE_PRIVADA)) { Invoke-Script .\generar_llaves_firma.ps1 | Out-Host }
$huella1 = (Get-FileHash -Algorithm SHA256 $LLAVE_PUBLICA).Hash.Substring(0, 16).ToLower()
$fecha1 = New-Respaldo
Verificar ($fecha1) 'Respaldo' 'Respaldo firmado con la llave actual' "$fecha1 · llave $huella1"
$s = Invoke-Script .\copiar_respaldos.ps1 @('-Destino', $Destino)
Verificar ($script:codigo -eq 0) 'Copia' 'Copia al destino y firmas verificadas ya en el destino' (($s | Where-Object { $_ -match '^>>>|^Copiados' }) -join ' ')
$privadas = @(Get-ChildItem -Recurse -File $Destino -Include '*.key', '.env' -ErrorAction SilentlyContinue)
Verificar ($privadas.Count -eq 0) 'Copia' 'La copia no contiene llaves privadas ni el .env' "$($privadas.Count) archivos sensibles"

# ------------------------------------------------ 2. recuperación
Titulo 'Recuperación desde la copia'
foreach ($frag in 'impar', 'par') {
    $s = Invoke-Script .\restaurar_copia.ps1 @('-Origen', $Destino, '-Fecha', $fecha1, '-Fragmento', $frag)
    $r = Get-Restauracion $s
    Verificar ($script:codigo -eq 0 -and $r.ok) 'Recuperación' "Respaldo $frag $fecha1 recuperado desde la copia" "firma $($r.firma) · $($r.conteos) · $($r.conciliacion)"
}

# ------------------------------------------------ 3. rotación
Titulo 'Rotación de la llave de firma'
$s = Invoke-Script .\generar_llaves_firma.ps1 @('-Forzar')
$huella2 = (Get-FileHash -Algorithm SHA256 $LLAVE_PUBLICA).Hash.Substring(0, 16).ToLower()
$archivadas = @(Get-ChildItem $LLAVES_ANTERIORES -Filter '*.pub' -ErrorAction SilentlyContinue)
Verificar ($huella2 -ne $huella1 -and $archivadas.Count -ge 1) 'Rotación' 'Llave nueva y la pública anterior archivada en firmas\anteriores' "$huella1 -> $huella2 · $($archivadas.Count) archivada(s)"
Start-Sleep 2
$fecha2 = New-Respaldo
Invoke-Script .\copiar_respaldos.ps1 @('-Destino', $Destino) | Out-Null
$v = Invoke-Script .\verificar_respaldos.ps1 @('-Respaldos', (Join-Path $Destino 'respaldos'))
$viejo = ($v | Where-Object { $_ -match "impar_${fecha1}_logico" }) -join ''
$nuevo = ($v | Where-Object { $_ -match "impar_${fecha2}_logico" }) -join ''
Verificar ($viejo -match '^OK.*anterior') 'Rotación' 'El respaldo anterior a la rotación sigue verificándose (llave archivada)' $viejo.Trim()
Verificar ($nuevo -match '^OK.*actual') 'Rotación' 'El respaldo nuevo se firma y verifica con la llave nueva' $nuevo.Trim()
$s = Invoke-Script .\restaurar_copia.ps1 @('-Origen', $Destino, '-Fecha', $fecha1, '-Fragmento', 'impar')
$r = Get-Restauracion $s
Verificar ($script:codigo -eq 0 -and $r.ok) 'Rotación' 'El respaldo anterior sigue recuperándose después de rotar' "firma $($r.firma) · $($r.conciliacion)"

# ------------------------------------------------ 4. controles
Titulo 'Controles'
$dump = Join-Path $Destino "respaldos\logico\par\bankdoit_par_$fecha1.dump"
$original = [IO.File]::ReadAllBytes($dump)
$alterado = [byte[]]$original.Clone(); $alterado[[int]($alterado.Length / 2)] = $alterado[[int]($alterado.Length / 2)] -bxor 0xFF
[IO.File]::WriteAllBytes($dump, $alterado)
$s = Invoke-Script .\restaurar_copia.ps1 @('-Origen', $Destino, '-Fecha', $fecha1, '-Fragmento', 'par')
$r = Get-Restauracion $s
Verificar ($script:codigo -ne 0 -and -not $r.restaurado -and $r.firma -match 'RECHAZADO') 'Controles' 'Una copia alterada se rechaza antes de restaurar' $r.firma
[IO.File]::WriteAllBytes($dump, $original)
$vacia = Join-Path $env:TEMP "bankdoit_sin_llaves_$(Get-Random)"; New-Item -ItemType Directory -Force $vacia | Out-Null
$v = Invoke-Script .\verificar_respaldos.ps1 @('-Respaldos', (Join-Path $Destino 'respaldos'), '-Fecha', $fecha1, '-Anteriores', $vacia)
Verificar ($script:codigo -ne 0) 'Controles' 'Sin la llave archivada, los respaldos anteriores ya no se pueden verificar' (($v | Where-Object { $_ -match '^FALLO' } | Select-Object -First 1) -replace '\s+', ' ')
Remove-Item -Recurse -Force $vacia

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: custodia de respaldos y rotación de la llave de firma (#100)')
$md.Add('')
$md.Add("Generado por ``database/distribuido/probar_custodia.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm'), proyecto ``$PROYECTO``, equipo de origen ``$env:COMPUTERNAME``.")
$md.Add('')
$md.Add($(if ($ensayo) { "Destino de la copia: **carpeta temporal del mismo equipo (ensayo)**. La prueba real usa ``-Destino`` en una USB, un disco externo o una carpeta de otro equipo." } else { "Destino de la copia: ``$Destino`` (fuera del equipo de origen)." }))
$md.Add('')
$md.Add("Respaldos: ``$fecha1`` (llave ``$huella1``) y ``$fecha2`` (llave ``$huella2``, después de rotar). Plan de custodia y rotación: [docs/seguridad/custodia_respaldos.md](../../../docs/seguridad/custodia_respaldos.md).")
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot "evidencia\evidencia_custodia$(if ($ensayo) { '_ensayo' }).md"), $md, (New-Object System.Text.UTF8Encoding($false)))
if ($ensayo) { Remove-Item -Recurse -Force $Destino -ErrorAction SilentlyContinue }

Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
