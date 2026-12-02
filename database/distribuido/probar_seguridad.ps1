# =====================================================================
# BANKDOIT · probar_seguridad.ps1  (#63)
# Comprueba los controles de seguridad de la base distribuida:
#   1. Cifrado en reposo de la clave derivada (pgcrypto, llave fuera de la base).
#   2. Rotación de contraseñas sin detener el servicio (bankdoit_api y replicador).
#   3. pg_hba.conf: sin reglas abiertas, la API solo con TLS y desde orígenes permitidos.
#   4. Roles y parámetros: un solo superusuario, SCRAM, TLS 1.2+.
#   5. Ningún secreto del .env dentro del repositorio.
# Requiere: levantar_y_probar.ps1 + configurar_acceso_api.ps1, y la llave
# BANKDOIT_CLAVE_CIFRADO en .env antes de crear los contenedores.
# Evidencia: evidencia\evidencia_seguridad.md
# =====================================================================
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$PROYECTO = if ($env:BANKDOIT_PROYECTO) { $env:BANKDOIT_PROYECTO } else { 'bankdoit-distribuido' }
$P = if ($env:BANKDOIT_PREFIJO) { $env:BANKDOIT_PREFIJO } else { '' }
$A_PRIM = "${P}nodo-a-primario-impar"; $A_REPL = "${P}nodo-a-replica-par"
$B_PRIM = "${P}nodo-b-primario-par";   $B_REPL = "${P}nodo-b-replica-impar"
$todos = @($A_PRIM, $B_PRIM, $B_REPL, $A_REPL)
function LeerEnv { $h = @{}; Get-Content .env | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $h[$Matches[1]] = $Matches[2].Trim() }; $h }
$cfg = LeerEnv
$usuarioBD = if ($cfg.POSTGRES_USER) { $cfg.POSTGRES_USER } else { 'bankdoit' }
$baseBD    = if ($cfg.POSTGRES_DB)   { $cfg.POSTGRES_DB }   else { 'bankdoit' }
$puertoA   = if ($env:PUERTO_A_PRIMARIO) { $env:PUERTO_A_PRIMARIO } else { '5441' }
$python    = '.\cliente\.venv\Scripts\python.exe'
$ca        = (Resolve-Path .\certs\ca.crt).Path -replace '\\', '/'
$script:fallos = 0
$filas = New-Object System.Collections.Generic.List[object]

function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Q($c, $sql) {
    $s = docker exec $c psql -U $usuarioBD -d $baseBD -tAqX -v ON_ERROR_STOP=1 -c $sql 2>&1
    $script:codigo = $LASTEXITCODE
    (($s | ForEach-Object { "$_" }) -join "`n").Trim()
}
function Verificar($ok, $seccion, $prueba, $obtenido) {
    $filas.Add([pscustomobject]@{ Seccion = $seccion; Prueba = $prueba; Obtenido = "$obtenido"; Ok = [bool]$ok })
    if ($ok) { Write-Host "OK    $prueba -> $obtenido" -ForegroundColor Green }
    else { Write-Host "FALLO $prueba ($obtenido)" -ForegroundColor Red; $script:fallos++ }
}
function Esperar([scriptblock]$c, $s = 90) { $l = (Get-Date).AddSeconds($s); while ((Get-Date) -lt $l) { if (& $c) { return $true }; Start-Sleep 2 }; $false }

if (-not $cfg.BANKDOIT_CLAVE_CIFRADO) { Write-Host 'Falta BANKDOIT_CLAVE_CIFRADO en .env.' -ForegroundColor Red; exit 1 }
foreach ($c in $todos) { docker exec $c bash /scripts/20_acceso_api.sh 2>&1 | Out-Null }

# ------------------------------------------------- 1. cifrado en reposo
Titulo 'Cifrado en reposo de la clave derivada'
Verificar ((Q $A_PRIM "SELECT count(*) FROM pg_extension WHERE extname = 'pgcrypto'") -eq '1') 'Cifrado' 'pgcrypto instalado en el primario impar' 'pgcrypto'
Verificar ((Q $A_PRIM "SELECT llave_cifrado() IS NOT NULL") -eq 't') 'Cifrado' 'El servidor recibió la llave (parámetro, no tabla)' 'bankdoit.clave_cifrado configurada'
$total = Q $A_PRIM 'SELECT count(*) FROM cuenta'
$cifradas = Q $A_PRIM 'SELECT count(*) FROM cuenta WHERE clave_cifrada'
Verificar ($total -eq $cifradas -and [int]$total -gt 0) 'Cifrado' 'Cuentas existentes cifradas al aplicar la configuración' "$cifradas de $total"
$alias = "seguridad_$(Get-Date -Format HHmmss)"
$hex = Q $A_PRIM "SELECT encode(sha256('clave-de-prueba'::bytea), 'hex')"
Q $A_PRIM "SELECT registrar_cuenta('$alias', sha256('sal'::bytea), sha256('clave-de-prueba'::bytea))" | Out-Null
$guardado = Q $A_PRIM "SELECT encode(clave_derivada, 'hex') FROM cuenta WHERE alias = '$alias'"
Verificar ($guardado -ne $hex -and $guardado.Length -gt $hex.Length) 'Cifrado' 'La tabla guarda la clave cifrada, no la original' "original $($hex.Substring(0, 16))… / guardada $($guardado.Substring(0, 16))… ($($guardado.Length / 2) bytes)"
$devuelto = Q $A_PRIM "SELECT encode(clave_derivada, 'hex') FROM buscar_cuenta('$alias')"
Verificar ($devuelto -eq $hex) 'Cifrado' 'buscar_cuenta devuelve la clave original a la API' "$($devuelto.Substring(0, 16))… (igual)"
$volcado = docker exec $A_PRIM pg_dump -U $usuarioBD -d $baseBD --data-only -t cuenta 2>&1 | Out-String
Verificar (-not $volcado.Contains($hex) -and -not $volcado.Contains($cfg.BANKDOIT_CLAVE_CIFRADO)) 'Cifrado' 'pg_dump no contiene ni la clave derivada ni la llave' 'no aparecen'
$sinLlave = docker exec $A_PRIM psql -U $usuarioBD -d $baseBD -tAqX -c "SET bankdoit.clave_cifrado = ''; SELECT * FROM buscar_cuenta('$alias')" 2>&1 | Out-String
Verificar ($sinLlave -match 'llave_de_cifrado_no_configurada') 'Cifrado' 'Sin la llave (p. ej. un respaldo restaurado en otro servidor) no se descifra' 'llave_de_cifrado_no_configurada'
Verificar ((Q $B_REPL "SELECT count(*) FROM cuenta WHERE alias = '$alias' AND clave_cifrada") -eq '1') 'Cifrado' 'La réplica guarda la cuenta igual de cifrada' 'cifrada en nodo-b-replica-impar'

# --------------------------------------------- 2. rotación de contraseñas
Titulo 'Rotación de la contraseña de bankdoit_api sin detener el servicio'
$vieja = $cfg.BANKDOIT_API_PASSWORD
$nueva = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 32 | ForEach-Object { [char]$_ })
$salida = Join-Path $env:TEMP 'bankdoit_rotacion.json'
Remove-Item $salida -ErrorAction SilentlyContinue
$codigoPy = @'
import json, os, sys, time, psycopg
dsn, vieja, nueva, salida = sys.argv[1:5]
r = {}
abierta = psycopg.connect(dsn, password=vieja, autocommit=True)
r["antes"] = abierta.execute("SELECT current_user").fetchone()[0]
time.sleep(12)                                   # aquí se rota la contraseña
r["misma_conexion_despues"] = abierta.execute("SELECT count(*) FROM partido").fetchone()[0]
try:
    psycopg.connect(dsn, password=vieja).close(); r["nueva_conexion_con_vieja"] = "aceptada"
except psycopg.OperationalError as e:
    r["nueva_conexion_con_vieja"] = "rechazada: " + ("password authentication failed" if "password authentication failed" in str(e) else str(e)[:80])
with psycopg.connect(dsn, password=nueva) as c:
    r["nueva_conexion_con_nueva"] = c.execute("SELECT current_user").fetchone()[0]
json.dump(r, open(salida, "w"))
'@
$archivoPy = Join-Path $env:TEMP 'bankdoit_rotacion.py'
Set-Content $archivoPy $codigoPy -Encoding UTF8
$dsn = "host=localhost hostaddr=127.0.0.1 port=$puertoA dbname=$baseBD user=bankdoit_api sslmode=verify-full sslrootcert=$ca"
$proceso = Start-Process -FilePath $python -ArgumentList @($archivoPy, "`"$dsn`"", $vieja, $nueva, $salida) -PassThru -WindowStyle Hidden
Start-Sleep -Seconds 4
$rot = & .\rotar_contrasenas.ps1 -Rol api -NuevaClave $nueva *>&1 | ForEach-Object { "$_" }
$rot | Where-Object { $_ -match 'cambiada|actualizado|rotada' } | ForEach-Object { Write-Host "  $_" }
$proceso.WaitForExit(60000) | Out-Null
$r = if (Test-Path $salida) { Get-Content $salida -Raw | ConvertFrom-Json } else { $null }
Verificar ($r -and $r.misma_conexion_despues -ge 1) 'Rotación' 'La conexión abierta antes de rotar sigue funcionando' $(if ($r) { "consulta ok ($($r.misma_conexion_despues) partidos)" } else { 'sin resultado' })
Verificar ($r -and $r.nueva_conexion_con_vieja -like 'rechazada*') 'Rotación' 'Una conexión nueva con la contraseña vieja se rechaza' $(if ($r) { $r.nueva_conexion_con_vieja } else { '' })
Verificar ($r -and $r.nueva_conexion_con_nueva -eq 'bankdoit_api') 'Rotación' 'Una conexión nueva con la contraseña nueva entra' $(if ($r) { $r.nueva_conexion_con_nueva } else { '' })
Verificar ((LeerEnv).BANKDOIT_API_PASSWORD -eq $nueva) 'Rotación' '.env actualizado con la nueva contraseña' 'BANKDOIT_API_PASSWORD'
Remove-Item $archivoPy, $salida -ErrorAction SilentlyContinue

Titulo 'Rotación de la contraseña de replicador sin detener el servicio'
& .\rotar_contrasenas.ps1 -Rol replicador *>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match 'cambiada|actualizad|rotada' } | ForEach-Object { Write-Host "  $_" }
docker restart $A_REPL $B_REPL 2>&1 | Out-Null    # obliga a reconectar desde cero con la nueva contraseña
$ok = Esperar { (Q $A_PRIM "SELECT sync_state FROM pg_stat_replication WHERE application_name = 'replica_impar'") -eq 'sync' -and (Q $B_PRIM "SELECT sync_state FROM pg_stat_replication WHERE application_name = 'replica_par'") -eq 'sync' } 120
Verificar $ok 'Rotación' 'Las réplicas reconectan con la nueva contraseña (incluso tras reiniciarlas)' $(if ($ok) { 'replica_impar y replica_par en sync' } else { 'no reconectaron' })
$u = Q $A_PRIM 'SELECT min(usuario_id) FROM bankroll WHERE saldo_disponible >= 1'
$ap = Q $A_PRIM "SELECT apuesta_id FROM registrar_apuesta($u, 'seguridad-$(Get-Date -Format HHmmss)', 101, 'América', 1.00, 2.00)"
Verificar ($script:codigo -eq 0 -and (Q $B_REPL "SELECT count(*) FROM apuesta WHERE apuesta_id = $ap") -eq '1') 'Rotación' 'Una escritura se confirma y se replica después de rotar' "apuesta $ap en la réplica"
Q $A_PRIM "INSERT INTO partido (deporte_id, equipo_local_id, equipo_visitante_id, fecha_hora) VALUES (1, 2, 1, now() + interval '40 days')" | Out-Null
$n = Q $A_PRIM 'SELECT count(*) FROM partido'
$ok = Esperar { (Q $B_PRIM 'SELECT count(*) FROM partido') -eq $n } 60
Verificar $ok 'Rotación' 'La suscripción del catálogo sigue copiando con la nueva contraseña' "$n partidos en ambos primarios"

# ------------------------------------------------------------- 3. pg_hba
Titulo 'Reglas de acceso (pg_hba.conf)'
foreach ($c in $todos) {
    $abiertas = Q $c "SELECT count(*) FROM pg_hba_file_rules WHERE type <> 'local' AND auth_method NOT IN ('reject') AND (address IS NULL OR address IN ('0.0.0.0', '::', 'all') OR netmask IN ('0.0.0.0', '::'))"
    Verificar ($abiertas -eq '0') 'pg_hba' "$c sin reglas abiertas a cualquier dirección" "$abiertas reglas abiertas"
}
$api = Q $A_PRIM "SELECT string_agg(type || ' ' || coalesce(address, 'all') || ' ' || auth_method, '; ' ORDER BY line_number) FROM pg_hba_file_rules WHERE 'bankdoit_api' = ANY (user_name)"
Verificar ($api -match '^hostssl \S+ scram-sha-256; host all reject$') 'pg_hba' 'bankdoit_api solo entra con TLS desde su subred; lo demás se rechaza' $api
$trust = Q $A_PRIM "SELECT count(*) FROM pg_hba_file_rules WHERE auth_method = 'trust' AND type <> 'local'"
Verificar ($trust -eq '0') 'pg_hba' 'trust solo por el socket local del contenedor' "$trust reglas trust por red"

# ------------------------------------------------- 4. roles y parámetros
Titulo 'Roles y parámetros'
$supers = Q $A_PRIM "SELECT string_agg(rolname, ', ') FROM pg_roles WHERE rolsuper"
Verificar ($supers -eq $usuarioBD) 'Roles' 'Un solo superusuario (administración)' $supers
$roles = Q $A_PRIM "SELECT string_agg(rolname || '=' || CASE WHEN rolreplication THEN 'replicación' ELSE 'sin replicación' END, ', ' ORDER BY rolname) FROM pg_roles WHERE rolname IN ('bankdoit_api', 'bankdoit_monitor', 'replicador')"
Verificar ($roles -eq 'bankdoit_api=sin replicación, bankdoit_monitor=sin replicación, replicador=replicación') 'Roles' 'Roles separados: API, monitor y replicación' $roles
foreach ($c in $todos) {
    $p = Q $c "SELECT current_setting('ssl') || ' / ' || current_setting('ssl_min_protocol_version') || ' / ' || current_setting('password_encryption')"
    Verificar ($p -eq 'on / TLSv1.3 / scram-sha-256') 'Parámetros' "$c TLS y SCRAM" $p
}

# ------------------------------------------------ 5. secretos fuera del repo
Titulo 'Secretos fuera del repositorio'
$raiz = (Resolve-Path ..\..).Path
$secretos = (LeerEnv).GetEnumerator() | Where-Object { $_.Key -match 'PASSWORD|CLAVE' -and $_.Value.Length -ge 12 } | ForEach-Object Value
$hallados = 0
foreach ($s in $secretos) { git -C $raiz grep -q -F -e $s 2>$null; if ($LASTEXITCODE -eq 0) { $hallados++ } }
Verificar ($hallados -eq 0) 'Secretos' 'Ninguna contraseña ni llave del .env en archivos versionados' "$hallados encontradas en $($secretos.Count) revisadas"
$ignorados = @('database/distribuido/.env', 'database/distribuido/certs/nodo-a.key', 'database/distribuido/certs/ca.key', 'database/distribuido/respaldos/x') | Where-Object { git -C $raiz check-ignore -q $_; $LASTEXITCODE -eq 0 }
Verificar ($ignorados.Count -eq 4) 'Secretos' '.env, llaves y respaldos ignorados por Git' "$($ignorados.Count) de 4"

# ------------------------------------------------------------ evidencia
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Evidencia: seguridad de la base de datos (#63)'); $md.Add('')
$md.Add("Generado por ``database/distribuido/probar_seguridad.ps1`` el $(Get-Date -Format 'yyyy-MM-dd HH:mm') sobre la simulación de dos nodos (proyecto ``$PROYECTO``). No incluye contraseñas ni llaves.")
$md.Add(''); $md.Add('| Sección | Prueba | Obtenido | |'); $md.Add('| --- | --- | --- | --- |')
foreach ($f in $filas) { $md.Add("| $($f.Seccion) | $($f.Prueba) | $($f.Obtenido -replace '\|', '/') | $(if ($f.Ok) { '✔' } else { '✘' }) |") }
$md.Add(''); $md.Add('`pg_hba.conf` del primario impar:'); $md.Add(''); $md.Add('```')
(Q $A_PRIM "SELECT rpad(type, 8) || rpad(array_to_string(database, ','), 13) || rpad(array_to_string(user_name, ','), 17) || rpad(coalesce(address, ''), 16) || auth_method FROM pg_hba_file_rules ORDER BY line_number") -split "`n" | ForEach-Object { $md.Add($_) }
$md.Add('```')
New-Item -ItemType Directory -Force evidencia | Out-Null
$md | Out-File -Encoding utf8 evidencia\evidencia_seguridad.md

Write-Host ''
Write-Host 'Evidencia guardada en evidencia\evidencia_seguridad.md'
if ($script:fallos -eq 0) { Write-Host '>>> TODAS LAS COMPROBACIONES PASARON' -ForegroundColor Green; exit 0 }
Write-Host ">>> $($script:fallos) comprobación(es) fallaron" -ForegroundColor Red
exit 1
