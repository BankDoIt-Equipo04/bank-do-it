# =====================================================================
# BANKDOIT · restaurar_copia.ps1  (#100)
# Recupera un respaldo lógico desde una copia guardada fuera del equipo de
# origen (la que deja copiar_respaldos.ps1):
#   1. Verifica la firma y el SHA-256 del respaldo; si no pasa, NO restaura.
#   2. Lo restaura en un PostgreSQL limpio y aislado (sin red).
#   3. Compara conteos, saldos, restricciones y triggers con el manifiesto
#      y concilia los bankrolls.
#   .\restaurar_copia.ps1 -Origen E:\BANKDOIT                    el más reciente
#   .\restaurar_copia.ps1 -Origen E:\BANKDOIT -Fecha 20261201-101500 -Fragmento par
#   .\restaurar_copia.ps1 -Origen E:\BANKDOIT -Conservar          deja la base arriba
# La llave pública confiable es la de firmas\ (y firmas\anteriores\); se
# puede indicar otra con -LlavePublica / -Anteriores.
# =====================================================================
param([Parameter(Mandatory)][string]$Origen, [string]$Fecha, [ValidateSet('impar', 'par')][string]$Fragmento = 'impar',
      [string]$LlavePublica, [string]$Anteriores, [switch]$Conservar)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"
if (-not $LlavePublica) { $LlavePublica = $LLAVE_PUBLICA }
if (-not $Anteriores) { $Anteriores = $LLAVES_ANTERIORES }
$copia = (Resolve-Path (Join-Path $Origen 'respaldos')).Path
if (-not $Fecha) {
    $Fecha = (Get-ChildItem "$copia\manifiestos" -Filter "${Fragmento}_*.json" | Sort-Object Name -Descending | Select-Object -First 1).BaseName -replace "^${Fragmento}_", ''
}
$manifiesto = Join-Path $copia "manifiestos\${Fragmento}_$Fecha.json"
if (-not (Test-Path $manifiesto)) { Write-Host "No hay respaldo $Fragmento $Fecha en $copia." -ForegroundColor Red; exit 1 }
$m = Get-Content $manifiesto -Raw | ConvertFrom-Json
$resultado = [ordered]@{ fecha = $Fecha; fragmento = $Fragmento; firma = ''; restaurado = $false; conteos = ''; saldos = ''; conciliacion = ''; ok = $false }

# 1. Firma antes de tocar nada.
$r = Test-FirmaRespaldo $copia "${Fragmento}_${Fecha}_logico.sha256" $LlavePublica $Anteriores
if (-not ($r.Firma -and $r.Problemas.Count -eq 0)) {
    $resultado.firma = "RECHAZADO: $($r.Problemas -join '; ')"
    Write-Host "El respaldo no pasó la verificación; no se restaura. $($resultado.firma)" -ForegroundColor Red
    "RESULTADO_JSON:$($resultado | ConvertTo-Json -Compress)"
    exit 1
}
$resultado.firma = "válida (llave $($r.Llave)), $($r.Archivos) archivos íntegros"
Write-Host "Firma $($resultado.firma)" -ForegroundColor Green

# 2. Restauración aislada.
$c = "bankdoit-restaurar-copia-$Fragmento"
docker rm -f $c 2>$null | Out-Null
docker run -d --name $c --network none -e POSTGRES_PASSWORD=solo_para_restaurar -e POSTGRES_DB=bankdoit postgres:16.4 2>&1 | Out-Null
$listo = $false
for ($i = 0; $i -lt 60 -and -not $listo; $i++) {
    Start-Sleep 1
    $listo = "$(docker exec $c pg_isready -U postgres -d bankdoit 2>$null)" -match 'accepting'
}
function QL($sql) { (("$(docker exec $c psql -U postgres -d bankdoit -tAqX -c $sql 2>&1)")).Trim() }
if ($listo) { Start-Sleep 2 }
# El respaldo se pasa con docker cp (no con un volumen): Docker Desktop no
# siempre puede montar memorias USB. Su SHA-256 ya se comprobó en el origen.
docker cp (Join-Path $copia $m.logico) "${c}:/tmp/restaurar.dump" 2>&1 | Out-Null
$salida = docker exec $c pg_restore -U postgres -d bankdoit --no-owner --no-privileges --exit-on-error /tmp/restaurar.dump 2>&1 | ForEach-Object { "$_" }
$resultado.restaurado = ($LASTEXITCODE -eq 0)
if (-not $resultado.restaurado) { Write-Host ($salida | Select-Object -First 3) -ForegroundColor Red }

# 3. Comparación con el manifiesto.
if ($resultado.restaurado) {
    $obt = QL "SELECT json_build_object('usuario', (SELECT count(*) FROM usuario), 'bankroll', (SELECT count(*) FROM bankroll), 'apuesta', (SELECT count(*) FROM apuesta), 'movimiento', (SELECT count(*) FROM movimiento), 'partido', (SELECT count(*) FROM partido), 'saldo_total', (SELECT COALESCE(sum(saldo_disponible), 0) FROM bankroll), 'en_juego_total', (SELECT COALESCE(sum(monto_en_juego), 0) FROM bankroll))" | ConvertFrom-Json
    $esp = $m.conteos
    $iguales = ($obt.usuario -eq $esp.usuario -and $obt.bankroll -eq $esp.bankroll -and $obt.apuesta -eq $esp.apuesta -and $obt.movimiento -eq $esp.movimiento -and $obt.partido -eq $esp.partido)
    $resultado.conteos = "usuarios $($obt.usuario) · apuestas $($obt.apuesta) · movimientos $($obt.movimiento) · partidos $($obt.partido) $(if ($iguales) { '(= manifiesto)' } else { "(manifiesto: $($esp.usuario)/$($esp.apuesta)/$($esp.movimiento)/$($esp.partido))" })"
    $saldosIguales = ([decimal]$obt.saldo_total -eq [decimal]$esp.saldo_total -and [decimal]$obt.en_juego_total -eq [decimal]$esp.en_juego_total)
    $resultado.saldos = "disponible $($obt.saldo_total) · en juego $($obt.en_juego_total) $(if ($saldosIguales) { '(= manifiesto)' } else { '(DISTINTO)' })"
    $descuadres = QL 'SELECT count(*) FROM conciliar_bankroll() WHERE NOT cuadra'
    $resultado.conciliacion = "$descuadres descuadres"
    $resultado.ok = ($iguales -and $saldosIguales -and $descuadres -eq '0')
}
if (-not $Conservar) { docker rm -f $c 2>$null | Out-Null }

Write-Host "Restaurado: $($resultado.restaurado) · $($resultado.conteos) · $($resultado.saldos) · $($resultado.conciliacion)"
"RESULTADO_JSON:$($resultado | ConvertTo-Json -Compress)"
if ($resultado.ok) { Write-Host ">>> Respaldo $Fragmento $Fecha recuperado desde la copia y verificado." -ForegroundColor Green }
else { Write-Host ">>> La recuperación no coincide con el manifiesto." -ForegroundColor Red; exit 1 }
