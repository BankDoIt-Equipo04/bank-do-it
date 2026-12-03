# =====================================================================
# BANKDOIT · generar_llaves_firma.ps1  (#76)
# Genera el par de llaves Ed25519 con el que respaldar.ps1 firma cada
# respaldo:
#   firmas\respaldos_firma.key   llave PRIVADA: se queda en el equipo que
#                                respalda. Nunca se sube ni se comparte.
#   firmas\respaldos_firma.pub   llave PÚBLICA: se comparte con quien deba
#                                verificar los respaldos.
# Uso (desde database\distribuido):  .\generar_llaves_firma.ps1 [-Forzar]
# -Forzar ROTA la llave (#100): la pública actual se archiva en
# firmas\anteriores\ con la fecha, así verificar_respaldos.ps1 sigue
# aceptando los respaldos firmados antes de la rotación. La privada
# anterior se reemplaza: ya no se necesita para verificar.
# =====================================================================
param([switch]$Forzar)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"

New-Item -ItemType Directory -Force $CARPETA_LLAVES | Out-Null
if ((Test-Path $LLAVE_PRIVADA) -and -not $Forzar) {
    Write-Host "Ya existe $LLAVE_PRIVADA; usa -Forzar para rotarla." -ForegroundColor Yellow
    exit 1
}
if (Test-Path $LLAVE_PUBLICA) {
    New-Item -ItemType Directory -Force $LLAVES_ANTERIORES | Out-Null
    $archivada = Join-Path $LLAVES_ANTERIORES "respaldos_firma_$(Get-Date -Format 'yyyyMMdd-HHmmss').pub"
    Copy-Item $LLAVE_PUBLICA $archivada
    Write-Host "Llave pública anterior archivada en $archivada (los respaldos que firmó siguen verificándose)."
}
$s = Invoke-OpensslFirma @('genpkey', '-algorithm', 'ED25519', '-out', '/k/respaldos_firma.key') -LlavesEscribibles
if ($script:codigoOpenssl -ne 0) { Write-Host "No se pudo generar la llave: $s" -ForegroundColor Red; exit 1 }
$s = Invoke-OpensslFirma @('pkey', '-in', '/k/respaldos_firma.key', '-pubout', '-out', '/k/respaldos_firma.pub') -LlavesEscribibles
if ($script:codigoOpenssl -ne 0) { Write-Host "No se pudo extraer la llave pública: $s" -ForegroundColor Red; exit 1 }

# Solo el usuario actual puede leer la llave privada.
icacls $LLAVE_PRIVADA /inheritance:r /grant:r "${env:USERNAME}:(R,W)" | Out-Null
$huella = (Get-FileHash -Algorithm SHA256 $LLAVE_PUBLICA).Hash.Substring(0, 16).ToLower()
Write-Host "Llave privada: $LLAVE_PRIVADA (solo lectura para $env:USERNAME)" -ForegroundColor Green
Write-Host "Llave pública: $LLAVE_PUBLICA · huella $huella"
Write-Host 'Comparte solo la pública. Guarda una copia de la privada fuera del equipo, separada de los respaldos.'
