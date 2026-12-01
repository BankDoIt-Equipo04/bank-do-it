# =====================================================================
# BANKDOIT · probar_firmas.ps1  (#76)
# Sobre una instalación levantada (levantar_y_probar.ps1):
#   1. Genera las llaves si no existen y respalda ambos fragmentos: cada
#      respaldo queda firmado (lógico y físico).
#   2. verificar_respaldos.ps1 acepta los respaldos intactos.
#   3. Detecta: un byte cambiado en un respaldo, un atacante que también
#      corrige el SHA-256 de la lista, una lista firmada con otra llave,
#      una firma borrada y un archivo faltante.
#   4. La retención limpia las firmas de respaldos ya eliminados.
#   5. La llave privada no está en los respaldos ni en el repositorio.
# Evidencia: evidencia\evidencia_firmas.md
# =====================================================================
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
. "$PSScriptRoot\firmas.ps1"
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Invoke-Verificacion([string[]]$Extra = @()) {
    $s = & powershell -NoProfile -ExecutionPolicy Bypass -File .\verificar_respaldos.ps1 -Fecha $fecha @Extra 2>&1 | ForEach-Object { "$_" }
    $script:codigoV = $LASTEXITCODE
    $s
}
function Resumen($salida) { (($salida | Where-Object { $_ -match '^(OK|FALLO) ' }) -join ' | ') }

# ------------------------------------------------- 1. respaldo firmado
Titulo 'Respaldo firmado'
if (-not (Test-Path $LLAVE_PRIVADA)) { & .\generar_llaves_firma.ps1 | Out-Host }
Verificar ((Test-Path $LLAVE_PRIVADA) -and (Test-Path $LLAVE_PUBLICA)) 'Llaves' 'Par de llaves Ed25519 en firmas\' (Get-Content $LLAVE_PUBLICA | Select-Object -Index 1)
$tipo = Invoke-OpensslFirma @('pkey', '-pubin', '-in', '/k/respaldos_firma.pub', '-noout', '-text')
Verificar ($tipo -match 'ED25519') 'Llaves' 'Algoritmo de la llave' (($tipo -split "`n")[0])

$salida = & .\respaldar.ps1 *>&1 | ForEach-Object { "$_" }
$fecha = "$(($salida | Where-Object { $_ -match '^FECHA_RESPALDO=' } | Select-Object -Last 1) -replace 'FECHA_RESPALDO=', '')".Trim()
if (-not $fecha) { $salida | Write-Host; Write-Host 'respaldar.ps1 falló; no se puede continuar.' -ForegroundColor Red; exit 1 }
$firmasHechas = @($salida | Where-Object { $_ -match '^\s+firma (logico|fisico): firmas/' })
Verificar ($fecha -and $firmasHechas.Count -eq 4) 'Respaldo' 'respaldar.ps1 firma el respaldo lógico y el físico de cada fragmento' (($firmasHechas | ForEach-Object { $_.Trim() -replace '^firma \w+: firmas/', '' }) -join '; ')
$respaldos = (Resolve-Path .\respaldos).Path
$listaDump = Get-Content (Join-Path $respaldos "firmas\impar_${fecha}_logico.sha256")
Verificar ($listaDump.Count -eq 3) 'Respaldo' 'La lista lógica cubre el dump, los roles y el manifiesto' (($listaDump | ForEach-Object { ($_ -split '  ')[1] }) -join ', ')

# --------------------------------------------------- 2. verificación
Titulo 'Verificación de respaldos intactos'
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 0) 'Verificación' 'verificar_respaldos.ps1 acepta los 4 respaldos intactos' (Resumen $v)

# ------------------------------------------------------- 3. ataques
Titulo 'Alteraciones detectadas'
$dump = Join-Path $respaldos "logico\impar\bankdoit_impar_$fecha.dump"
$lista = Join-Path $respaldos "firmas\impar_${fecha}_logico.sha256"
$firma = Join-Path $respaldos "firmas\impar_${fecha}_logico.sig"
$copiaDump = "$dump.original"; $copiaLista = "$lista.original"; $copiaFirma = "$firma.original"
Copy-Item $dump $copiaDump; Copy-Item $lista $copiaLista; Copy-Item $firma $copiaFirma

# a) Un byte cambiado en el respaldo.
$bytes = [IO.File]::ReadAllBytes($dump); $mitad = [int]($bytes.Length / 2); $bytes[$mitad] = $bytes[$mitad] -bxor 0xFF
[IO.File]::WriteAllBytes($dump, $bytes)
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 1 -and ($v -join ' ') -match "modificado: logico/impar/bankdoit_impar_$fecha.dump") 'Ataques' "Un byte cambiado (posición $mitad de $($bytes.Length)) en el dump" ((Resumen $v) -replace '.*(FALLO[^|]*).*', '$1')

# b) El atacante también corrige el SHA-256 en la lista.
$nuevo = (Get-FileHash -Algorithm SHA256 $dump).Hash.ToLower()
$texto = [IO.File]::ReadAllText($lista) -replace '^[0-9a-f]{64}(?=  logico/impar/bankdoit_)', $nuevo
[IO.File]::WriteAllText($lista, $texto, (New-Object System.Text.UTF8Encoding($false)))
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 1 -and ($v -join ' ') -match 'firma inválida') 'Ataques' 'Cambiar el dump y corregir su SHA-256 en la lista' ((Resumen $v) -replace '.*(FALLO[^|]*).*', '$1')

# c) El atacante vuelve a firmar la lista con su propia llave.
$llavesAtacante = Join-Path $env:TEMP "bankdoit_atacante_$(Get-Random)"
New-Item -ItemType Directory -Force $llavesAtacante | Out-Null
Invoke-OpensslFirma @('genpkey', '-algorithm', 'ED25519', '-out', '/k/atacante.key') -Llaves $llavesAtacante -LlavesEscribibles | Out-Null
Invoke-OpensslFirma @('pkey', '-in', '/k/atacante.key', '-pubout', '-out', '/k/atacante.pub') -Llaves $llavesAtacante -LlavesEscribibles | Out-Null
Invoke-OpensslFirma @('pkeyutl', '-sign', '-rawin', '-inkey', '/k/atacante.key', '-in', "/r/firmas/impar_${fecha}_logico.sha256",
                     '-out', "/r/firmas/impar_${fecha}_logico.sig") $respaldos $llavesAtacante | Out-Null
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 1 -and ($v -join ' ') -match 'firma inválida') 'Ataques' 'Lista corregida y firmada con la llave de un atacante' ((Resumen $v) -replace '.*(FALLO[^|]*).*', '$1')
$v = Invoke-Verificacion @('-LlavePublica', (Join-Path $llavesAtacante 'atacante.pub'))
$soloImpar = ($v | Where-Object { $_ -match "impar_${fecha}_logico" }) -join ''
Verificar ($soloImpar -match '^OK') 'Ataques' 'Con la pública del atacante "pasaría": por eso la pública se toma de un lugar confiable, no de junto al respaldo' $soloImpar.Trim()
Remove-Item -Recurse -Force $llavesAtacante

# d) Firma borrada y e) archivo faltante (con todo lo demás original).
Copy-Item -Force $copiaDump $dump; Copy-Item -Force $copiaLista $lista
Remove-Item $firma
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 1 -and ($v -join ' ') -match 'falta la firma') 'Ataques' 'Firma borrada' ((Resumen $v) -replace '.*(FALLO[^|]*).*', '$1')
Copy-Item -Force $copiaFirma $firma
$roles = Join-Path $respaldos "logico\impar\roles_impar_$fecha.sql"
Move-Item $roles "$roles.oculto"
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 1 -and ($v -join ' ') -match "falta logico/impar/roles_impar_$fecha.sql") 'Ataques' 'Archivo del respaldo eliminado' ((Resumen $v) -replace '.*(FALLO[^|]*).*', '$1')
Move-Item "$roles.oculto" $roles
Remove-Item $copiaDump, $copiaLista, $copiaFirma
$v = Invoke-Verificacion
Verificar ($script:codigoV -eq 0) 'Ataques' 'Al restaurar los originales vuelve a verificar' (Resumen $v)

# --------------------------------------------------- 4. retención
Titulo 'Retención'
$falsa = Join-Path $respaldos 'firmas\impar_19990101-000000_logico.sha256'
[IO.File]::WriteAllText($falsa, ('0' * 64) + "  logico/impar/bankdoit_impar_19990101-000000.dump`n")
Set-Content (Join-Path $respaldos 'firmas\impar_19990101-000000_logico.sig') 'x'
$quitadas = Remove-FirmaHuerfana $respaldos
Verificar (-not (Test-Path $falsa) -and $quitadas -ge 1) 'Retención' 'Se eliminan las firmas de respaldos que la retención ya borró' "$quitadas lista(s) huérfana(s) eliminada(s)"

# ------------------------------------------------- 5. llave privada
Titulo 'Resguardo de la llave privada'
$enRespaldos = @(Get-ChildItem -Recurse -File $respaldos -Filter '*.key' -ErrorAction SilentlyContinue)
Verificar ($enRespaldos.Count -eq 0) 'Llave privada' 'No hay llaves privadas dentro de la carpeta de respaldos' "$($enRespaldos.Count) archivos .key"
$ignorada = git check-ignore -q firmas/respaldos_firma.key; $codigoGit = $LASTEXITCODE
Verificar ($codigoGit -eq 0) 'Llave privada' 'Git ignora la carpeta firmas\ (la llave nunca se sube)' 'firmas/respaldos_firma.key ignorada'
$acl = @((Get-Acl $LLAVE_PRIVADA).Access | ForEach-Object { "$($_.IdentityReference)" } | Sort-Object -Unique)
Verificar ($acl.Count -eq 1 -and $acl[0] -match [regex]::Escape($env:USERNAME)) 'Llave privada' 'Solo el usuario que respalda puede leer la llave privada' ($acl -join ', ')

# ------------------------------------------------------- evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: firma digital de los respaldos (#76)')
$md.Add('')
$md.Add("Generado por ``database/distribuido/probar_firmas.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``), respaldo ``$fecha``.")
$md.Add('')
$md.Add('**Esquema:** por cada respaldo se escribe una lista con el SHA-256 de sus archivos y se firma con una llave privada **Ed25519** (OpenSSL 3). `verificar_respaldos.ps1` comprueba la firma con la llave pública y recalcula cada SHA-256. La llave privada vive en `firmas\` (fuera de la carpeta de respaldos y del repositorio, legible solo por el usuario que respalda).')
$md.Add('')
$md.Add('Lista firmada del respaldo lógico del fragmento impar:')
$md.Add('')
$md.Add('```')
foreach ($l in $listaDump) { $md.Add($l) }
$md.Add('```')
$md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |')
$md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'evidencia\evidencia_firmas.md'), $md, $utf8)

Write-Host ''
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green }
else { Write-Host ">>> $script:fallos COMPROBACIONES FALLARON" -ForegroundColor Red; exit 1 }
