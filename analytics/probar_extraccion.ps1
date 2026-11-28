# =====================================================================
# BANKDOIT · probar_extraccion.ps1  (#62)
# Prueba que MongoDB se alimenta desde PostgreSQL con datos seudonimizados:
#   1. Permisos del rol bankdoit_analitica (solo la extracción).
#   2. Extracción de ambos fragmentos: sin alias, usuario seudonimizado y
#      estable, todas las apuestas confirmadas.
#   3. Corte en MongoDB con origen "postgresql"; repetir sin cambios conserva
#      el corte; una apuesta nueva confirmada aparece en el siguiente corte.
#   4. El CSV sintético descarta los deportes fuera del catálogo.
# Requiere la instalación distribuida levantada y configurada
# (levantar_y_probar.ps1 + configurar_acceso_api.ps1) con
# BANKDOIT_CLAVE_SEUDONIMO y BANKDOIT_ANALITICA_PASSWORD en su .env.
# Usa un MongoDB de ensayo aislado en el puerto 27018.
# Evidencia: ..\database\distribuido\evidencia\evidencia_analitica.md
# =====================================================================
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$dist = Resolve-Path ..\database\distribuido
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$A = "${P}nodo-a-primario-impar"; $B = "${P}nodo-b-primario-par"
$cfg = @{}
Get-Content "$dist\.env" | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$puertoA = if ($env:PUERTO_A_PRIMARIO) { $env:PUERTO_A_PRIMARIO } else { '5441' }
$puertoB = if ($env:PUERTO_B_PRIMARIO) { $env:PUERTO_B_PRIMARIO } else { '5451' }
$MONGO_PUERTO = '27018'; $MONGO_PROYECTO = 'bankdoit-analytics-ensayo'
$py = '.\.venv\Scripts\python.exe'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Q($c, $sql, $usuario = 'bankdoit') {
    $s = docker exec $c psql -U $usuario -d bankdoit -tAqX -v ON_ERROR_STOP=1 -c $sql 2>&1
    $script:codigo = $LASTEXITCODE
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function M($js) { (docker exec $mongo mongosh --quiet bankdoit_analytics --eval $js 2>&1 | Select-Object -Last 1 | Out-String).Trim() }
function Extraer($csv) {
    $s = & $py extraer_postgres.py --guardar-csv $csv 2>&1 | ForEach-Object { "$_" }
    $script:codigoPy = $LASTEXITCODE
    $s
}

if (-not $cfg.BANKDOIT_CLAVE_SEUDONIMO -or -not $cfg.BANKDOIT_ANALITICA_PASSWORD) { Write-Host 'Faltan BANKDOIT_CLAVE_SEUDONIMO o BANKDOIT_ANALITICA_PASSWORD en el .env de database\distribuido.' -ForegroundColor Red; exit 1 }
$ca = (Resolve-Path "$dist\certs\ca.crt").Path -replace '\\', '/'
$env:BANKDOIT_PG_IMPAR_DSN = "host=localhost hostaddr=127.0.0.1 port=$puertoA dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert='$ca'"
$env:BANKDOIT_PG_PAR_DSN   = "host=localhost hostaddr=127.0.0.1 port=$puertoB dbname=bankdoit user=bankdoit_api sslmode=verify-full sslrootcert='$ca'"
$env:BANKDOIT_ANALITICA_PASSWORD = $cfg.BANKDOIT_ANALITICA_PASSWORD
$env:MONGODB_URI = "mongodb://127.0.0.1:$MONGO_PUERTO"

# MongoDB de ensayo limpio.
$env:MONGO_PUERTO = $MONGO_PUERTO
docker compose -p $MONGO_PROYECTO -f compose.yaml down -v 2>&1 | Out-Null
docker compose -p $MONGO_PROYECTO -f compose.yaml up -d 2>&1 | Out-Null
$mongo = (docker compose -p $MONGO_PROYECTO -f compose.yaml ps -q mongo | Select-Object -First 1)
for ($i = 0; $i -lt 60; $i++) { if ("$(docker exec $mongo mongosh --quiet --eval 'db.runCommand({ping:1}).ok' 2>$null)".Trim() -eq '1') { break }; Start-Sleep 2 }

# ------------------------------------------------------- 1. permisos
Titulo 'Rol de solo lectura bankdoit_analitica'
foreach ($c in $A, $B) {
    $r = Q $c 'SELECT count(*) FROM extraer_apuestas_analitica()' 'bankdoit_analitica'
    Verificar ($script:codigo -eq 0) 'Permisos' "Ejecuta la extracción en $c" "$r apuestas"
}
$r = Q $A 'SELECT alias FROM usuario LIMIT 1' 'bankdoit_analitica'
Verificar ($r -match 'permission denied') 'Permisos' 'No puede leer la tabla usuario (alias)' ($r -split "`n")[0]
$r = Q $A 'SELECT * FROM cuenta LIMIT 1' 'bankdoit_analitica'
Verificar ($r -match 'permission denied') 'Permisos' 'No puede leer el directorio de cuentas' ($r -split "`n")[0]
$r = Q $B "SELECT registrar_apuesta(4, 'intruso', 101, 'x', 1, 2)" 'bankdoit_analitica'
Verificar ($r -match 'permission denied') 'Permisos' 'No puede registrar apuestas' ($r -split "`n")[0]
$r = Q $A "SELECT seudonimo('usuario:3')" 'bankdoit_analitica'
Verificar ($r -match 'permission denied') 'Permisos' 'No puede calcular seudónimos por su cuenta' ($r -split "`n")[0]
$hba = Q $A "SELECT string_agg(type || ' ' || coalesce(address, 'all') || ' ' || auth_method, '; ' ORDER BY line_number) FROM pg_hba_file_rules WHERE 'bankdoit_analitica' = ANY (user_name)"
Verificar ($hba -match '^hostssl \S+ scram-sha-256; host all reject$') 'Permisos' 'Solo se conecta con TLS desde su subred' $hba

# ------------------------------------------------ 2. extracción seudonimizada
Titulo 'Extracción seudonimizada de ambos fragmentos'
$csv1 = Join-Path $env:TEMP 'bankdoit_extraccion_1.csv'
$salida = Extraer $csv1
Verificar ($script:codigoPy -eq 0) 'Extracción' 'extraer_postgres.py publica el corte' (($salida | Select-Object -Last 1) -replace '^Resumen guardado en ', '')
$datos = Import-Csv $csv1
$esperadas = [int](Q $A 'SELECT count(*) FROM apuesta') + [int](Q $B 'SELECT count(*) FROM apuesta')
Verificar ($datos.Count -eq $esperadas) 'Extracción' 'Trae todas las apuestas de los dos fragmentos' "$($datos.Count) de $esperadas"
Verificar ((($datos[0].PSObject.Properties.Name) -join ',') -notmatch 'alias|ruta|saldo|foto') 'Extracción' 'Sin columnas de alias, fotos ni saldos' (($datos[0].PSObject.Properties.Name) -join ', ')
$aliases = @((Q $A 'SELECT string_agg(alias, chr(10)) FROM usuario') -split "`n") + @((Q $B 'SELECT string_agg(alias, chr(10)) FROM usuario') -split "`n") | Where-Object { $_ }
$texto = Get-Content $csv1 -Raw
$filtrados = @($aliases | Where-Object { $texto.Contains($_) })
Verificar ($filtrados.Count -eq 0) 'Seudonimización' 'Ningún alias aparece en la extracción' "$($filtrados.Count) de $($aliases.Count) alias encontrados"
Verificar (@($datos | Where-Object { $_.usuario_id -notmatch '^u_[0-9a-f]{20}$' }).Count -eq 0) 'Seudonimización' 'usuario_id reemplazado por un seudónimo' "ejemplo: $($datos[0].usuario_id)"
$u3 = Q $A "SELECT seudonimo('usuario:3')"
$apuestasU3 = [int](Q $A 'SELECT count(*) FROM apuesta WHERE usuario_id = 3')
Verificar (@($datos | Where-Object usuario_id -eq $u3).Count -eq $apuestasU3) 'Seudonimización' 'Seudónimo estable: todas las apuestas del usuario 3 comparten el suyo' "$apuestasU3 apuestas con $u3"
$sinLlave = docker exec $A psql -U bankdoit -d bankdoit -tAqX -c "SET bankdoit.clave_seudonimo = ''; SELECT seudonimo('usuario:3')" 2>&1 | Out-String
Verificar ($sinLlave -match 'llave_de_seudonimo_no_configurada') 'Seudonimización' 'Sin la llave del servidor no se calculan seudónimos' 'llave_de_seudonimo_no_configurada'

# ------------------------------------------------------ 3. cortes en MongoDB
Titulo 'Cortes en MongoDB'
$doc1 = M "const d = db.resumenes.findOne({origen: 'postgresql'}); print(JSON.stringify({id: d._id, corte: d.corte_utc, validas: d.auditoria.validas, fragmentos: d.fragmentos}))" | ConvertFrom-Json
Verificar ($doc1.validas -eq $datos.Count) 'MongoDB' 'Corte con origen postgresql y todas las apuestas válidas' "validas $($doc1.validas), fragmentos impar=$($doc1.fragmentos.impar) par=$($doc1.fragmentos.par)"
Extraer (Join-Path $env:TEMP 'bankdoit_extraccion_rep.csv') | Out-Null
$n = M "print(db.resumenes.countDocuments({origen: 'postgresql'}))"
$doc1b = M "print(JSON.stringify(db.resumenes.findOne({_id: '$($doc1.id)'}).corte_utc))"
Verificar ($n -eq '1' -and $doc1b -match [regex]::Escape(([string]$doc1.corte).Substring(0, 19))) 'MongoDB' 'Repetir sin cambios conserva el mismo corte' "$n corte(s) de PostgreSQL"

$sello = Get-Date -Format HHmmss
$usuarioPar = Q $B 'SELECT min(usuario_id) FROM bankroll WHERE saldo_disponible >= 7'
Q $B "SELECT registrar_apuesta($usuarioPar, 'analitica-$sello', 202, 'Eagles', 7.00, 2.20, 'App B')" | Out-Null
Start-Sleep -Seconds 2
$csv2 = Join-Path $env:TEMP 'bankdoit_extraccion_2.csv'
Extraer $csv2 | Out-Null
$ultimo = M "const d = db.resumenes.find({origen: 'postgresql'}).sort({corte_utc: -1}).limit(1).next(); print(JSON.stringify({id: d._id, validas: d.auditoria.validas, corte: d.corte_utc}))" | ConvertFrom-Json
Verificar ($ultimo.id -ne $doc1.id -and $ultimo.validas -eq $doc1.validas + 1) 'MongoDB' 'La apuesta nueva confirmada aparece en el siguiente corte' "validas $($doc1.validas) -> $($ultimo.validas)"
$global = M "const d = db.resumenes.find({}).sort({corte_utc: -1, _id: -1}).limit(1).next(); print(d.origen)"
Verificar ($global -eq 'postgresql') 'MongoDB' 'El último corte (el que lee /resultados/globales) viene de PostgreSQL' $global
$datos2 = Import-Csv $csv2
$seudonimoPar = Q $B "SELECT seudonimo('usuario:$usuarioPar')"
Verificar (@($datos2 | Where-Object { $_.usuario_id -eq $seudonimoPar -and $_.origen -eq 'App B' }).Count -ge 1) 'Seudonimización' 'El mismo usuario conserva su seudónimo entre cortes' $seudonimoPar

# ---------------------------------------------------- 4. CSV sintético
Titulo 'CSV sintético contra el catálogo'
$r = & $py procesar.py 2>&1 | Out-String
$csvDoc = M "const d = db.resumenes.findOne({origen: 'csv_sintetico'}); print(JSON.stringify({fuera: d.auditoria.deportes_fuera_de_catalogo, deportes: d.por_deporte.map(x => x.deporte), validas: d.auditoria.validas}))" | ConvertFrom-Json
Verificar (($csvDoc.deportes -join ',') -eq 'Fútbol,Fútbol americano' -and $csvDoc.fuera -gt 0) 'CSV' 'Las filas de deportes fuera del catálogo se descartan y se cuentan' "$($csvDoc.fuera) descartadas (Baloncesto); quedan $($csvDoc.validas) válidas de $(($csvDoc.deportes) -join ' y ')"

docker compose -p $MONGO_PROYECTO -f compose.yaml down -v 2>&1 | Out-Null
Remove-Item $csv1, $csv2, (Join-Path $env:TEMP 'bankdoit_extraccion_rep.csv') -ErrorAction SilentlyContinue

# ------------------------------------------------------------ evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: MongoDB alimentado desde PostgreSQL con seudonimización (#62)'); $md.Add('')
$md.Add("Generado por ``analytics/probar_extraccion.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``) y un MongoDB de ensayo. Sin contraseñas ni llaves.")
$md.Add(''); $md.Add('Primeras filas de la extracción (ya seudonimizadas):'); $md.Add('')
$md.Add('| apuesta_id | usuario_id (seudónimo) | partido | deporte | monto | cuota | estado | origen |'); $md.Add('| ---: | --- | ---: | --- | ---: | ---: | --- | --- |')
foreach ($d in ($datos2 | Select-Object -First 6)) { $md.Add("| $($d.apuesta_id) | ``$($d.usuario_id)`` | $($d.partido_id) | $($d.deporte) | $($d.monto) | $($d.cuota) | $($d.estado) | $($d.origen) |") }
$md.Add(''); $md.Add('## Comprobaciones'); $md.Add('')
$md.Add('| Sección | Prueba | Obtenido | |'); $md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md | Out-File -Encoding utf8 "$dist\evidencia\evidencia_analitica.md"

Write-Host ''
Write-Host 'Evidencia guardada en database\distribuido\evidencia\evidencia_analitica.md'
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green; exit 0 }
Write-Host ">>> $($script:fallos) comprobación(es) fallaron" -ForegroundColor Red
exit 1
