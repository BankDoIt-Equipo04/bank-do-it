# =====================================================================
# BANKDOIT · verificar_respaldos.ps1  (#76)
# Comprueba la firma digital de los respaldos antes de restaurarlos o
# después de copiarlos a otro equipo: la firma de cada lista con la llave
# pública y el SHA-256 de cada archivo.
# Uso (desde database\distribuido):
#   .\verificar_respaldos.ps1                       todos los respaldos
#   .\verificar_respaldos.ps1 -Fecha 20261201-101500
#   .\verificar_respaldos.ps1 -LlavePublica C:\ruta\respaldos_firma.pub
#   .\verificar_respaldos.ps1 -Respaldos D:\copia\respaldos
#   .\verificar_respaldos.ps1 -Anteriores C:\ruta\llaves_anteriores
# Acepta también las firmas de llaves rotadas que estén en firmas\anteriores
# (o en -Anteriores) (#100). Sale con código 1 si algún respaldo no pasa.
# =====================================================================
param([string]$Fecha, [string]$LlavePublica, [string]$Respaldos, [string]$Anteriores)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"
if (-not $LlavePublica) { $LlavePublica = $LLAVE_PUBLICA }
if (-not $Respaldos) { $Respaldos = Join-Path $PSScriptRoot 'respaldos' }
$Respaldos = (Resolve-Path $Respaldos).Path
if (-not (Test-Path $LlavePublica)) { Write-Host "No existe la llave pública $LlavePublica." -ForegroundColor Red; exit 1 }

$filtro = if ($Fecha) { "*_${Fecha}_*.sha256" } else { '*.sha256' }
$listas = @(Get-ChildItem (Join-Path $Respaldos 'firmas') -Filter $filtro -ErrorAction SilentlyContinue | Sort-Object Name)
if ($listas.Count -eq 0) { Write-Host 'No hay respaldos firmados que verificar.' -ForegroundColor Yellow; exit 1 }

$malos = 0
foreach ($lista in $listas) {
    $r = Test-FirmaRespaldo $Respaldos $lista.Name $LlavePublica $(if ($Anteriores) { $Anteriores } else { $LLAVES_ANTERIORES })
    if ($r.Firma -and $r.Problemas.Count -eq 0) {
        Write-Host "OK    $($r.Lista): firma válida (llave $($r.Llave)), $($r.Archivos) archivos íntegros" -ForegroundColor Green
    } else {
        Write-Host "FALLO $($r.Lista): $($r.Problemas -join '; ')" -ForegroundColor Red
        $malos++
    }
}
Write-Host ''
if ($malos) { Write-Host ">>> $malos de $($listas.Count) respaldos NO pasaron la verificación: no los restaures." -ForegroundColor Red; exit 1 }
Write-Host ">>> Los $($listas.Count) respaldos tienen firma válida y están íntegros." -ForegroundColor Green
