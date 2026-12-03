# =====================================================================
# BANKDOIT · copiar_respaldos.ps1  (#100)
# Copia los respaldos firmados a un lugar FUERA del equipo que los generó
# (USB, disco externo, carpeta compartida de otro equipo) y comprueba sus
# firmas ya en el destino.
#   .\copiar_respaldos.ps1 -Destino E:\BANKDOIT
#   .\copiar_respaldos.ps1 -Destino \\otro-equipo\respaldos\BANKDOIT
# Copia logico\, base\, wal\, manifiestos\ y firmas\ (.sha256 y .sig) y las
# llaves PÚBLICAS de firma. Nunca copia llaves privadas ni el .env.
# La copia es acumulativa: lo que la retención borra en el origen se
# conserva en el destino, así quedan respaldos más antiguos recuperables.
# =====================================================================
param([Parameter(Mandatory)][string]$Destino)
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"
$origen = (Resolve-Path .\respaldos).Path
$copia = Join-Path $Destino 'respaldos'
New-Item -ItemType Directory -Force $copia | Out-Null

$copiados = 0
foreach ($carpeta in 'logico', 'base', 'wal', 'manifiestos', 'firmas') {
    if (-not (Test-Path "$origen\$carpeta")) { continue }
    # /E: subcarpetas sin borrar nada en el destino · /XF: nunca llaves privadas
    $s = robocopy "$origen\$carpeta" "$copia\$carpeta" /E /XF *.key .env /NFL /NDL /NJH /NP /R:1 /W:1
    if ($LASTEXITCODE -ge 8) { Write-Host "Error al copiar $carpeta (robocopy $LASTEXITCODE)" -ForegroundColor Red; exit 1 }
    $linea = $s | Where-Object { $_ -match '^\s*(Archivos|Files)\s*:' } | Select-Object -First 1
    if ($linea -match ':\s*(\d+)\s+(\d+)') { $copiados += [int]$Matches[2] }
}

# Llaves públicas para verificar en el destino (la referencia confiable sigue
# siendo la huella publicada por el equipo, no esta copia).
$publicas = Join-Path $Destino 'llaves_publicas'
New-Item -ItemType Directory -Force $publicas | Out-Null
if (Test-Path $LLAVE_PUBLICA) { Copy-Item $LLAVE_PUBLICA $publicas -Force }
if (Test-Path $LLAVES_ANTERIORES) { Copy-Item "$LLAVES_ANTERIORES\*.pub" $publicas -Force }

$listas = @(Get-ChildItem "$copia\firmas" -Filter '*.sha256' -ErrorAction SilentlyContinue)
$nota = @(
    "BANKDOIT · copia de respaldos fuera del equipo de origen (#100)",
    "Copiado: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "Equipo de origen: $env:COMPUTERNAME",
    "Respaldos firmados en la copia: $($listas.Count)",
    "Verificar:  .\verificar_respaldos.ps1 -Respaldos `"$copia`"",
    "Restaurar:  .\restaurar_copia.ps1 -Origen `"$Destino`""
)
[IO.File]::WriteAllLines((Join-Path $Destino 'LEEME_COPIA.txt'), $nota, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Copiados $copiados archivos nuevos o cambiados a $copia ($($listas.Count) respaldos firmados en total)."

# Comprobación en el destino: firma y SHA-256 de cada archivo copiado.
$malos = 0
foreach ($lista in $listas) {
    $r = Test-FirmaRespaldo $copia $lista.Name
    if (-not ($r.Firma -and $r.Problemas.Count -eq 0)) { Write-Host "FALLO $($r.Lista): $($r.Problemas -join '; ')" -ForegroundColor Red; $malos++ }
}
if ($malos) { Write-Host ">>> $malos respaldos de la copia no pasaron la verificación." -ForegroundColor Red; exit 1 }
Write-Host ">>> Copia verificada: los $($listas.Count) respaldos tienen firma válida en el destino." -ForegroundColor Green
"COPIA_DESTINO=$Destino"
