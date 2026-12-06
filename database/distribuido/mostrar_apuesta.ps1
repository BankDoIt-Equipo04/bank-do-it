# =====================================================================
# BANKDOIT · mostrar_apuesta.ps1
# Muestra en los equipos reales dónde quedó una apuesta y cómo se
# confirmó, para la demostración en video y la defensa:
#   1. Qué rol tiene cada instancia (primario o réplica) y su fragmento.
#   2. La cuenta en el directorio -> su usuario_id -> su fragmento.
#   3. La apuesta, sus movimientos y el saldo en el PRIMARIO del fragmento.
#   4. La misma apuesta en la RÉPLICA del otro equipo y el estado de la
#      replicación síncrona (por qué el COMMIT ya estaba replicado).
# Uso (desde database\distribuido):
#   .\mostrar_apuesta.ps1 -Alias cuenta-de-prueba
#   .\mostrar_apuesta.ps1 -Ultima          la apuesta más reciente
# Se conecta por Tailscale con TLS verify-full, con el .env y el ca.crt
# de los nodos guardados fuera del repositorio. Solo hace consultas.
# =====================================================================
param([string]$Alias, [switch]$Ultima,
      [string]$Env = (Join-Path $env:USERPROFILE 'BANKDOIT_nodos\.env'),
      [string]$Ca = (Join-Path $env:USERPROFILE 'BANKDOIT_nodos\ca.crt'))
$ErrorActionPreference = 'Continue'
if (-not $Alias -and -not $Ultima) { Write-Host 'Indica -Alias <alias> o -Ultima.' -ForegroundColor Yellow; exit 1 }
$cfg = @{}
Get-Content $Env | Where-Object { $_ -match '^\s*([A-Z_]+)=(.*)$' } | ForEach-Object { $cfg[$Matches[1]] = $Matches[2].Trim() }
$carpetaCa = Split-Path -Parent (Resolve-Path $Ca).Path
$archivoCa = Split-Path -Leaf $Ca
$instancias = @(
    @{ Equipo = 'Nodo A (PC de Luis)'; Nombre = 'nodo-a.bankdoit'; Ip = '100.99.43.35'; Puerto = 5441 },
    @{ Equipo = 'Nodo A (PC de Luis)'; Nombre = 'nodo-a.bankdoit'; Ip = '100.99.43.35'; Puerto = 5442 },
    @{ Equipo = 'Nodo B (laptop de Luis)'; Nombre = 'nodo-b.bankdoit'; Ip = '100.108.222.106'; Puerto = 5451 },
    @{ Equipo = 'Nodo B (laptop de Luis)'; Nombre = 'nodo-b.bankdoit'; Ip = '100.108.222.106'; Puerto = 5452 }
)

# psql en un contenedor desechable; la consulta va por la entrada estándar.
function Invoke-Psql($inst, [string]$sql, [switch]$Tabla) {
    $conexion = "host=$($inst.Nombre) hostaddr=$($inst.Ip) port=$($inst.Puerto) dbname=$($cfg.POSTGRES_DB) user=$($cfg.POSTGRES_USER) sslmode=verify-full sslrootcert=/ca/$archivoCa connect_timeout=10"
    if ($Tabla) { [string[]]$formato = '-P', 'pager=off', '-P', 'footer=off' } else { [string[]]$formato = '-t', '-A' }
    $env:PGPASSWORD = $cfg.POSTGRES_PASSWORD
    $s = $sql | docker run --rm -i -e PGPASSWORD -v "${carpetaCa}:/ca:ro" postgres:16.4 psql $conexion -X -q @formato -f - 2>&1 | ForEach-Object { "$_" }
    Remove-Item Env:PGPASSWORD
    $s
}
function Titulo($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }

# ------------------------------------------------ 1. topología
Titulo 'Topología actual: rol y fragmento de cada instancia'
foreach ($i in $instancias) {
    $r = "$(Invoke-Psql $i "SELECT (SELECT nombre FROM fragmento_local) || '|' || CASE WHEN pg_is_in_recovery() THEN 'réplica' ELSE 'primario' END")".Trim()
    $i.Fragmento, $i.Rol = $r -split '\|'
    Write-Host ("{0,-24} {1}:{2}  ->  {3} del fragmento {4}" -f $i.Equipo, $i.Ip, $i.Puerto, $i.Rol, $i.Fragmento)
}
$primarioImpar = $instancias | Where-Object { $_.Fragmento -eq 'impar' -and $_.Rol -eq 'primario' } | Select-Object -First 1

# ------------------------------------------------ 2. cuenta
if ($Ultima) {
    $candidatas = foreach ($p in $instancias | Where-Object Rol -eq 'primario') {
        $r = "$(Invoke-Psql $p "SELECT usuario_id || '|' || to_char(registrada_en, 'YYYY-MM-DD HH24:MI:SS.US') FROM apuesta ORDER BY registrada_en DESC LIMIT 1")".Trim()
        if ($r) { [pscustomobject]@{ Uid = [int64]($r -split '\|')[0]; Fecha = ($r -split '\|')[1] } }
    }
    $uid = ($candidatas | Sort-Object Fecha -Descending | Select-Object -First 1).Uid
    $Alias = "$(Invoke-Psql $primarioImpar "SELECT alias FROM cuenta WHERE usuario_id = $uid")".Trim()
} else {
    $seguro = $Alias -replace "'", "''"
    $uid = "$(Invoke-Psql $primarioImpar "SELECT usuario_id FROM cuenta WHERE alias = '$seguro'")".Trim()
}
if (-not $uid) { Write-Host "No existe la cuenta '$Alias' en el directorio." -ForegroundColor Red; exit 1 }
$fragmento = if ([int64]$uid % 2) { 'impar' } else { 'par' }
Titulo "Cuenta '$Alias'"
Write-Host "Directorio de cuentas (primario impar): usuario_id = $uid"
Write-Host "Regla de fragmentación: $uid es $(if ($fragmento -eq 'impar') { 'impar' } else { 'par' }) -> fragmento $fragmento"
$primario = $instancias | Where-Object { $_.Fragmento -eq $fragmento -and $_.Rol -eq 'primario' } | Select-Object -First 1
$replica = $instancias | Where-Object { $_.Fragmento -eq $fragmento -and $_.Rol -eq 'réplica' } | Select-Object -First 1
Write-Host "Primario del fragmento: $($primario.Equipo) $($primario.Ip):$($primario.Puerto)"
Write-Host "Réplica del fragmento:  $($replica.Equipo) $($replica.Ip):$($replica.Puerto)"

# ------------------------------------------------ 3. primario
Titulo "Apuesta más reciente de la cuenta, en el PRIMARIO ($($primario.Equipo))"
$apuesta = "$(Invoke-Psql $primario "SELECT apuesta_id FROM apuesta WHERE usuario_id = $uid ORDER BY registrada_en DESC LIMIT 1")".Trim()
if (-not $apuesta) { Write-Host 'La cuenta todavía no tiene apuestas.' -ForegroundColor Yellow; exit 1 }
Invoke-Psql $primario @"
SELECT a.apuesta_id, l.nombre || ' vs ' || v.nombre AS partido, a.seleccion, a.monto, a.cuota, a.estado,
       a.clave_operacion, to_char(a.registrada_en, 'YYYY-MM-DD HH24:MI:SS') AS registrada
  FROM apuesta a JOIN partido p USING (partido_id)
  JOIN equipo l ON l.equipo_id = p.equipo_local_id JOIN equipo v ON v.equipo_id = p.equipo_visitante_id
 WHERE a.apuesta_id = $apuesta;
"@ -Tabla | Write-Host
Write-Host 'Movimientos de esa apuesta (se crean en la misma transacción):' -ForegroundColor Gray
Invoke-Psql $primario "SELECT movimiento_id, tipo, cambio_disponible, cambio_en_juego, to_char(creado_en, 'HH24:MI:SS') AS hora FROM movimiento WHERE apuesta_id = $apuesta ORDER BY movimiento_id;" -Tabla | Write-Host
Write-Host 'Saldo de la cuenta (lo actualiza el trigger de movimientos):' -ForegroundColor Gray
Invoke-Psql $primario "SELECT saldo_disponible, monto_en_juego, to_char(actualizado_en, 'YYYY-MM-DD HH24:MI:SS') AS actualizado FROM bankroll WHERE usuario_id = $uid;" -Tabla | Write-Host

# ------------------------------------------------ 4. réplica
Titulo "Cómo se confirmó: replicación síncrona hacia $($replica.Equipo)"
Invoke-Psql $primario "SELECT current_setting('synchronous_commit') AS synchronous_commit, current_setting('synchronous_standby_names') AS replica_obligatoria;" -Tabla | Write-Host
Invoke-Psql $primario "SELECT application_name AS replica, state AS estado, sync_state AS sincronia, coalesce(replay_lag::text, '0') AS retraso FROM pg_stat_replication;" -Tabla | Write-Host
Write-Host "La misma apuesta leída en la RÉPLICA ($($replica.Ip):$($replica.Puerto)):" -ForegroundColor Gray
Invoke-Psql $replica "SELECT apuesta_id, seleccion, monto, estado, pg_is_in_recovery() AS es_replica FROM apuesta WHERE apuesta_id = $apuesta;" -Tabla | Write-Host
