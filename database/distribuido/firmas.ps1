# =====================================================================
# BANKDOIT · firmas.ps1  (#76)
# Funciones compartidas para firmar y verificar respaldos con una llave
# Ed25519 (OpenSSL 3). Lo cargan respaldar.ps1, verificar_respaldos.ps1
# y probar_firmas.ps1 con:   . "$PSScriptRoot\firmas.ps1"
#
# Cómo funciona: por cada respaldo se escribe una lista con el SHA-256 de
# cada archivo (formato de sha256sum) y se firma esa lista con la llave
# privada. Verificar = comprobar la firma de la lista con la llave pública
# y después recalcular el SHA-256 de cada archivo. Cambiar un solo byte
# de un respaldo, de la lista o de la firma hace que la verificación falle.
#
# OpenSSL corre en un contenedor desechable con la misma imagen de
# PostgreSQL del proyecto, así que no hay que instalar nada en Windows.
# Llaves en .\firmas (fuera del repositorio y de la carpeta de respaldos).
# =====================================================================
$IMAGEN_FIRMA = 'postgres:16.4'
$CARPETA_LLAVES = Join-Path $PSScriptRoot 'firmas'
$LLAVE_PRIVADA = Join-Path $CARPETA_LLAVES 'respaldos_firma.key'
$LLAVE_PUBLICA = Join-Path $CARPETA_LLAVES 'respaldos_firma.pub'

# Ejecuta openssl con la carpeta de respaldos en /r y la de llaves en /k.
function Invoke-OpensslFirma([string[]]$Argumentos, [string]$Respaldos, [string]$Llaves = $CARPETA_LLAVES, [switch]$LlavesEscribibles) {
    $modo = if ($LlavesEscribibles) { 'rw' } else { 'ro' }
    $montajes = @('-v', "${Llaves}:/k:$modo")
    if ($Respaldos) { $montajes += @('-v', "${Respaldos}:/r") }
    $s = docker run --rm @montajes $IMAGEN_FIRMA openssl @Argumentos 2>&1
    $script:codigoOpenssl = $LASTEXITCODE
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}

# Archivos que cubre cada lista: el respaldo lógico (dump, roles y su
# manifiesto) y el físico (los tar.gz y el backup_manifest de PostgreSQL).
function Get-ArchivosRespaldo([string]$Respaldos, [string]$Fragmento, [string]$Fecha, [string]$Tipo) {
    if ($Tipo -eq 'logico') {
        $rutas = @("logico/$Fragmento/bankdoit_${Fragmento}_$Fecha.dump", "logico/$Fragmento/roles_${Fragmento}_$Fecha.sql",
                   "manifiestos/${Fragmento}_$Fecha.json")
    } else {
        $carpeta = Join-Path $Respaldos "base\$Fragmento\$Fecha"
        $rutas = @(Get-ChildItem -File $carpeta -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { "base/$Fragmento/$Fecha/$($_.Name)" })
    }
    @($rutas | Where-Object { Test-Path (Join-Path $Respaldos $_) })
}

# Escribe la lista firmas/<frag>_<fecha>_<tipo>.sha256 y su firma .sig.
function New-FirmaRespaldo([string]$Respaldos, [string]$Fragmento, [string]$Fecha, [string]$Tipo) {
    $archivos = Get-ArchivosRespaldo $Respaldos $Fragmento $Fecha $Tipo
    if ($archivos.Count -eq 0) { return "sin archivos $Tipo" }
    New-Item -ItemType Directory -Force (Join-Path $Respaldos 'firmas') | Out-Null
    $lineas = foreach ($a in $archivos) {
        "$((Get-FileHash -Algorithm SHA256 (Join-Path $Respaldos $a)).Hash.ToLower())  $a"
    }
    $nombre = "${Fragmento}_${Fecha}_$Tipo"
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $Respaldos "firmas\$nombre.sha256"), (($lineas -join "`n") + "`n"), $utf8)
    $s = Invoke-OpensslFirma @('pkeyutl', '-sign', '-rawin', '-inkey', '/k/respaldos_firma.key',
                               '-in', "/r/firmas/$nombre.sha256", '-out', "/r/firmas/$nombre.sig") $Respaldos
    if ($script:codigoOpenssl -ne 0) { throw "No se pudo firmar ${nombre}: $s" }
    "firmas/$nombre.sig ($($archivos.Count) archivos)"
}

# Llaves públicas retiradas al rotar la llave de firma (#100): se conservan
# para que los respaldos firmados antes de la rotación sigan verificándose.
$LLAVES_ANTERIORES = Join-Path $CARPETA_LLAVES 'anteriores'

# Verifica una lista: firma con la llave pública (o con una llave anterior
# conservada) y SHA-256 de cada archivo.
function Test-FirmaRespaldo([string]$Respaldos, [string]$Lista, [string]$LlavePublica = $LLAVE_PUBLICA,
                            [string]$Anteriores = $LLAVES_ANTERIORES) {
    $nombre = [IO.Path]::GetFileNameWithoutExtension($Lista)
    $temporal = $null
    $r = [ordered]@{ Lista = $nombre; Firma = $false; Llave = ''; Archivos = 0; Problemas = New-Object System.Collections.Generic.List[string] }
    if (-not (Test-Path (Join-Path $Respaldos "firmas\$nombre.sig"))) {
        $r.Problemas.Add('falta la firma (.sig)')
    } else {
        $candidatas = @((Resolve-Path $LlavePublica).Path)
        if ($Anteriores -and (Test-Path $Anteriores)) {
            $candidatas += @(Get-ChildItem $Anteriores -Filter '*.pub' | Sort-Object Name -Descending | ForEach-Object FullName)
        }
        # La lista y su firma se copian a una carpeta temporal del disco local:
        # Docker Desktop no siempre puede montar memorias USB (#100). El
        # SHA-256 de los archivos se calcula abajo directamente en el origen.
        $temporal = Join-Path $env:TEMP "bankdoit_verificar_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        New-Item -ItemType Directory -Force "$temporal\firmas" | Out-Null
        Copy-Item (Join-Path $Respaldos "firmas\$nombre.sha256"), (Join-Path $Respaldos "firmas\$nombre.sig") "$temporal\firmas"
        foreach ($candidata in $candidatas) {
            $s = Invoke-OpensslFirma @('pkeyutl', '-verify', '-pubin', '-inkey', "/k/$(Split-Path -Leaf $candidata)", '-rawin',
                                       '-in', "/r/firmas/$nombre.sha256", '-sigfile', "/r/firmas/$nombre.sig") $temporal (Split-Path -Parent $candidata)
            if ($script:codigoOpenssl -eq 0 -and $s -match 'Signature Verified Successfully') {
                $r.Firma = $true
                $r.Llave = if ($candidata -eq $candidatas[0]) { 'actual' } else { "anterior ($(Split-Path -Leaf $candidata))" }
                break
            }
        }
        if (-not $r.Firma) { $r.Problemas.Add('firma inválida: la lista fue alterada o se firmó con una llave no confiable') }
    }
    # Se usan exactamente los bytes de la lista cuya firma se comprobó.
    $listaLeida = if ($temporal -and (Test-Path "$temporal\firmas\$nombre.sha256")) { "$temporal\firmas\$nombre.sha256" } else { Join-Path $Respaldos "firmas\$nombre.sha256" }
    foreach ($linea in Get-Content $listaLeida) {
        if ($linea -notmatch '^([0-9a-f]{64})  (.+)$') { if ($linea.Trim()) { $r.Problemas.Add("línea inválida: $linea") }; continue }
        $esperado = $Matches[1]; $ruta = $Matches[2]
        $r.Archivos++
        $completa = Join-Path $Respaldos $ruta
        if (-not (Test-Path $completa)) { $r.Problemas.Add("falta $ruta"); continue }
        if ((Get-FileHash -Algorithm SHA256 $completa).Hash.ToLower() -ne $esperado) { $r.Problemas.Add("modificado: $ruta") }
    }
    if ($temporal) { Remove-Item -Recurse -Force $temporal -ErrorAction SilentlyContinue }
    [pscustomobject]$r
}

# Quita las listas de respaldos que la retención ya eliminó por completo.
function Remove-FirmaHuerfana([string]$Respaldos) {
    $quitadas = 0
    foreach ($lista in Get-ChildItem (Join-Path $Respaldos 'firmas') -Filter '*.sha256' -ErrorAction SilentlyContinue) {
        $rutas = Get-Content $lista.FullName | Where-Object { $_ -match '^[0-9a-f]{64}  (logico|base)/' } | ForEach-Object { ($_ -split '  ', 2)[1] }
        if ($rutas -and -not ($rutas | Where-Object { Test-Path (Join-Path $Respaldos $_) })) {
            Remove-Item $lista.FullName, ($lista.FullName -replace '\.sha256$', '.sig') -ErrorAction SilentlyContinue
            $quitadas++
        }
    }
    $quitadas
}
